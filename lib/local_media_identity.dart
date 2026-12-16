import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

/// Native and Flutter playback use the same versioned content fingerprint.
Future<String?> localMediaIdentity(Uri uri) async {
  try {
    if (uri.scheme == 'content' && Platform.isAndroid) {
      return await const MethodChannel('app.auralis/platform')
          .invokeMethod<String>('localMediaIdentity', uri.toString());
    }
    if (uri.scheme != 'file') return null;
    final file = await File.fromUri(uri).open();
    try {
      final length = await file.length();
      if (length <= 0) return null;
      final count = length.clamp(1, 128 * 1024).toInt();
      final last = length - count;
      final size = ByteData(8)..setUint64(0, length);
      final data = BytesBuilder(copy: false)
        ..add(utf8.encode('auralis-local-media-v1'))
        ..add(size.buffer.asUint8List());
      for (final offset in [0, last ~/ 2, last]) {
        await file.setPosition(offset);
        final sample = await file.read(count);
        if (sample.length != count) return null;
        data.add(sample);
      }
      return sha256.convert(data.takeBytes()).toString();
    } finally {
      await file.close();
    }
  } on FileSystemException {
    return null;
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  } on ArgumentError {
    return null;
  }
}
