import 'package:flutter/services.dart';

import 'storage.dart';

/// Uses a per-vault AES key held in the current macOS user's Keychain.
class MacosSecretVault extends SecretVault {
  MacosSecretVault(super.file, this.account);

  final String account;
  static const _channel = MethodChannel('app.auralis/macos-vault');

  @override
  Future<Uint8List?> readNativeTelegramVault() async {
    if (account != 'credentials' && account != 'telegram-proxy') return null;
    try {
      final result = await _channel.invokeMethod<Uint8List>('readTelegramVault', {
        'account': account,
        'directory': file.absolute.parent.path,
      });
      return result == null ? null : Uint8List.fromList(result);
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<bool> retireNativeTelegramVault(String account, String scope) async {
    if (!(this.account == 'credentials')) return false;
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
      _channel.invokeMethod<void>('reset', {'account': account});

  @override
  Future<Uint8List> transform(List<int> bytes, {required bool encrypt}) async {
    final result = await _channel.invokeMethod<Uint8List>(
      encrypt ? 'encrypt' : 'decrypt',
      {'account': account, 'bytes': Uint8List.fromList(bytes)},
    );
    if (result == null) {
      throw StateError('macOS did not return the credential vault data.');
    }
    return Uint8List.fromList(result);
  }
}
