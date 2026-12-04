import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

/// Match identical copies without sending paths, filenames, or file bytes.
Future<String?> portableMediaFingerprint(Uri uri) async {
  try {
    if (uri.scheme == 'content' && Platform.isAndroid) {
      const bridge = MethodChannel('app.auralis/platform');
      return await bridge.invokeMethod<String>(
        'portableMediaFingerprint',
        uri.toString(),
      );
    }
    if (uri.scheme != 'file') return null;
    final handle = await File.fromUri(uri).open();
    try {
      final length = await handle.length();
      if (length <= 0) return null;
      final size = length < 16384 ? length : 16384;
      final digest = _MediaDigest();
      final hash = sha256.startChunkedConversion(digest);
      hash.add(utf8.encode('auralis-media-v1:$length:'));
      for (final position in [0, (length - size) ~/ 2, length - size]) {
        await handle.setPosition(position);
        final bytes = await handle.read(size);
        if (bytes.length != size) return null;
        hash.add(bytes);
      }
      hash.close();
      return digest.value.toString();
    } finally {
      await handle.close();
    }
  } on FileSystemException {
    return null;
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

class _MediaDigest implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}
