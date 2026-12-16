import 'package:flutter/services.dart';

import 'storage.dart';

/// Android's non-exportable AES key lives in Android Keystore, outside backups.
class AndroidSecretVault extends SecretVault {
  AndroidSecretVault(super.file) : _suffix = '';
  AndroidSecretVault.deepL(super.file) : _suffix = 'DeepL';
  AndroidSecretVault.roomBot(super.file) : _suffix = 'RoomBot';
  AndroidSecretVault.tmdb(super.file) : _suffix = 'Tmdb';
  AndroidSecretVault.telegramProxy(super.file) : _suffix = 'TelegramProxy';
  final String _suffix;
  static const _channel = MethodChannel('app.auralis/platform');
  @override
  Future<Uint8List?> readNativeTelegramVault() async {
    if (_suffix.isNotEmpty && _suffix != 'TelegramProxy') return null;
    try {
      final result = await _channel.invokeMethod<Uint8List>('readTelegramVault', {
        'directory': file.absolute.parent.path,
        'proxy': _suffix == 'TelegramProxy',
      });
      return result == null ? null : Uint8List.fromList(result);
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<bool> retireNativeTelegramVault(String account, String scope) async {
    if (_suffix.isNotEmpty) return false;
    try {
      return await _channel.invokeMethod<bool>('retireTelegramVault', {
        'directory': file.absolute.parent.path,
        'account': account,
        'scope': scope,
      }) == true;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> resetProtection() =>
      _channel.invokeMethod<void>('reset${_suffix}CredentialKey');

  @override
  Future<Uint8List> transform(List<int> bytes, {required bool encrypt}) async {
    final result = await _channel.invokeMethod<Uint8List>(
      encrypt ? 'encrypt$_suffix' : 'decrypt$_suffix',
      Uint8List.fromList(bytes),
    );
    if (result == null) {
      throw StateError('Android credential encryption failed.');
    }
    if (encrypt) {
      // Never persist ciphertext that the current device key cannot read back.
      final readback = await _channel.invokeMethod<Uint8List>(
        'decrypt$_suffix',
        result,
      );
      // Platform replies may be backed by read-only message buffers. Only
      // wipe an owned mutable copy, otherwise cleanup throws UnsupportedError.
      final plain = readback == null ? null : Uint8List.fromList(readback);
      try {
        if (plain == null || plain.length != bytes.length) {
          throw StateError('Android could not verify the saved credentials.');
        }
        var difference = 0;
        for (var i = 0; i < bytes.length; i++) {
          difference |= plain[i] ^ bytes[i];
        }
        if (difference != 0) {
          throw StateError('Android could not verify the saved credentials.');
        }
      } finally {
        if (plain != null) plain.fillRange(0, plain.length, 0);
      }
    }
    // SecretVault.read wipes decrypted bytes after decoding them, too.
    return Uint8List.fromList(result);
  }
}
