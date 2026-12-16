import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'models.dart';
import 'storage.dart';

/// Small user-created payloads are split into bounded records. A revision is
/// readable only after all of its parts arrive and the full digest matches.
class PortableContent {
  PortableContent(this.settings);

  final AppSettings settings;
  static const maxBytes = 2 * 1024 * 1024;
  static const _partSize = 10000;
  static String key(String kind, String id) =>
      '$kind:${sha256.convert(utf8.encode(id))}';

  final _nativeRecords = <String, (String, Object?)>{};

  /// Native extensions are keyed by content identity and checked by the same
  /// bounded portable reader as Flutter-created records.
  Object? nativeRecord(String kind, String identity, {int limit = 16 * 1024}) {
    final id = key(kind, identity);
    final version = revision(id, complete: true);
    if (version == null) return null;
    final cached = _nativeRecords[id];
    if (cached?.$1 == version) return cached?.$2;
    final bytes = readBounded(id, limit);
    Object? value;
    if (bytes != null) {
      try { value = jsonDecode(utf8.decode(bytes)); } on FormatException { /* invalid optional record */ }
    }
    if (_nativeRecords.length >= 64) _nativeRecords.remove(_nativeRecords.keys.first);
    _nativeRecords[id] = (version, value);
    return value;
  }

  ({String? title, String? artist, String? album}) localMetadata(String? fingerprint, {required bool video}) {
    final value = fingerprint == null ? null : nativeRecord('nativeLocalMetadata', '$video:$fingerprint');
    String? text(String key) {
      final text = value is Map ? value[key] : null;
      return text is String && text.trim().isNotEmpty && text.length <= 512 ? text : null;
    }
    return (title: text('title'), artist: text('artist'), album: text('album'));
  }

  String? trackKey(String kind, Track track, {String? variant}) {
    final fingerprint = settings.localMediaLinks[track.id];
    final identity = track.localUri == null
        ? track.id
        : fingerprint == null
        ? null
        : 'media:$fingerprint';
    if (identity == null) return null;
    return key(kind, variant == null ? identity : '$identity:$variant');
  }

  String? revision(String id, {bool complete = false}) {
    final header = settings.portableMedia['content']?[id];
    if (header is! Map || header['digest'] is! String) return null;
    final digest = header['digest'] as String;
    if (!complete) return digest;
    final count = header['parts'];
    if (count is! int || count < 1 || count > maxBytes * 2 ~/ _partSize) {
      return null;
    }
    final parts = settings.portableMedia['contentPart'];
    for (var index = 0; index < count; index++) {
      if (parts?['$digest:$index'] is! String) return null;
    }
    return digest;
  }

  static bool validRevision(
    Map<String, dynamic> header,
    Map<String, dynamic> chunks,
  ) {
    final digest = header['digest'];
    final count = header['parts'];
    if (digest is! String ||
        count is! int ||
        count < 1 ||
        count > maxBytes * 2 ~/ _partSize) {
      return false;
    }
    final parts = <String>[];
    for (var index = 0; index < count; index++) {
      final part = chunks['$digest:$index'];
      if (part is! String || part.isEmpty || part.length > _partSize) {
        return false;
      }
      parts.add(part);
    }
    return _decode(parts, digest) != null;
  }

  Future<Uint8List?> read(String id) async {
    final header = settings.portableMedia['content']?[id];
    if (header is! Map ||
        header['parts'] is! int ||
        header['digest'] is! String) {
      return null;
    }
    final count = header['parts'] as int;
    final digest = header['digest'] as String;
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) return null;
    if (count < 1 || count > (maxBytes * 2 ~/ _partSize)) return null;
    final parts = <String>[];
    for (var i = 0; i < count; i++) {
      final part = settings.portableMedia['contentPart']?['$digest:$i'];
      if (part is! String || part.isEmpty || part.length > _partSize) {
        return null;
      }
      parts.add(part);
    }
    if (parts.length < 5) return _decode(parts, digest);
    return Isolate.run(() => _decode(parts, digest));
  }

  static Uint8List? _decode(
    List<String> parts,
    String digest, {
    int limit = maxBytes,
  }) {
    try {
      final encoded = base64Decode(parts.join());
      if (sha256.convert(encoded).toString() != digest) return null;
      // Chunk limits also apply to compressed input. Bound inflated output
      // before materializing it.
      final collector = _BoundedContent(limit);
      final sink = gzip.decoder.startChunkedConversion(collector);
      sink.add(encoded);
      sink.close();
      return collector.bytes.takeBytes();
    } on Exception {
      return null;
    }
  }

  Future<void> write(String id, List<int>? data) async {
    final scope = settings.syncState['scope'];
    if (data != null && data.length > maxBytes) return;
    final encoded = data == null
        ? null
        : data.length < 20000
        ? gzip.encode(data)
        : await _compress(data);
    if (scope != settings.syncState['scope']) return;
    if (_stage(id, encoded)) await settings.save();
  }

  Uint8List? readSmall(String id) => decodeSmall(
    settings.portableMedia['content']?[id],
    settings.portableMedia['contentPart'],
  );

  static Uint8List? decodeSmall(Object? header, Map<String, dynamic>? chunks) {
    if (header is! Map || header['parts'] != 1 || header['digest'] is! String) {
      return null;
    }
    final digest = header['digest'] as String;
    final part = chunks?['$digest:0'];
    if (part is! String || part.length > _partSize) return null;
    final data = _decode([part], digest);
    return data != null && data.length <= 6000 ? data : null;
  }

  void stageSmall(String id, List<int>? data) => stageBounded(id, data, 6000);

  Uint8List? readBounded(String id, int limit) {
    final header = settings.portableMedia['content']?[id];
    if (header case {'digest': final String digest, 'parts': final int count}
        when count > 0 && count <= (limit * 2 + _partSize - 1) ~/ _partSize) {
      final parts = <String>[];
      for (var i = 0; i < count; i++) {
        final part = settings.portableMedia['contentPart']?['$digest:$i'];
        if (part is! String || part.isEmpty || part.length > _partSize) {
          return null;
        }
        parts.add(part);
      }
      return _decode(parts, digest, limit: limit);
    }
    return null;
  }

  void stageBounded(String id, List<int>? data, int limit) {
    if (data != null && data.length > limit) {
      throw const FormatException('Portable settings record is too large.');
    }
    _stage(id, data == null ? null : gzip.encode(data));
  }

  bool _stage(String id, List<int>? encoded) {
    final headers = settings.portableMedia.putIfAbsent('content', () => {});
    final chunks = settings.portableMedia.putIfAbsent('contentPart', () => {});
    final previous = headers[id];
    final digest = encoded == null ? null : sha256.convert(encoded).toString();
    if (previous is Map && previous['digest'] == digest) return false;
    if (encoded == null && previous == null) return false;
    final base64 = encoded == null ? '' : base64Encode(encoded);
    final count = (base64.length / _partSize).ceil();
    for (var index = 0; index < count; index++) {
      final offset = index * _partSize;
      chunks['$digest:$index'] = base64.substring(
        offset,
        (offset + _partSize).clamp(0, base64.length),
      );
    }
    if (encoded == null) {
      headers.remove(id);
    } else {
      headers[id] = {'digest': digest, 'parts': count};
    }
    return true;
  }

  static Future<List<int>> _compress(List<int> data) =>
      Isolate.run(() => gzip.encode(data));
}

class _BoundedContent extends ByteConversionSink {
  _BoundedContent(this.limit);
  final int limit;
  final bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    if (bytes.length + chunk.length > limit) {
      throw const FormatException('Portable content exceeds its limit.');
    }
    bytes.add(chunk);
  }

  @override
  void close() {}
}
