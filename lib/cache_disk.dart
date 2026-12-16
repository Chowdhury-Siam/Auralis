import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:path/path.dart' as p;

import 'native/core.dart';

enum CacheDiskKind { artwork, metadata, telegramArtwork }

/// Schedules low-priority maintenance. Reads keep the established file paths
/// so Flutter's decoder and Android artwork sharing do not make extra copies.
class CacheDisk {
  CacheDisk(this.directory, this.kind, this.budget);

  final Directory directory;
  final CacheDiskKind kind;
  final int budget;
  final _touched = <String>{};
  bool _pending = false, _indexed = false;
  int _writes = 0, _bytes = 0;

  void hit(File file) {
    if (_touched.length >= 512) _touched.remove(_touched.first);
    _touched.add(p.basename(file.path));
  }

  void stored(File file, int size) {
    hit(file);
    _writes++;
    _bytes += size;
    if (budget <= 0 || _pending || NativeCore.instance == null) return;
    if (_indexed && _writes < 32 && _bytes < budget ~/ 8) return;
    _indexed = true;
    _writes = 0;
    _bytes = 0;
    _pending = true;
    final names = _touched.toList();
    _touched.clear();
    unawaited(
      compute(_trim, (
        directory.path,
        kind.index,
        budget,
        names,
      )).catchError((Object _) {}).whenComplete(() => _pending = false),
    );
  }

  static void _trim((String, int, int, List<String>) job) {
    final (path, kind, total, touched) = job;
    NativeCore.instance?.trimCache(path, kind, total, touched);
  }

  static Future<bool> writeNative(File file, Uint8List content) {
    if (NativeCore.instance == null) return Future.value(false);
    return compute(_write, (
      file.path,
      content,
    )).catchError((Object _) => false);
  }

  static bool _write((String, Uint8List) job) =>
      NativeCore.instance?.writeCacheFile(job.$1, job.$2) ?? false;
}
