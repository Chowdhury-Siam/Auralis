import 'package:flutter/services.dart';

import 'storage.dart';

/// Uses a per-vault AES key held in the current macOS user's Keychain.
class MacosSecretVault extends SecretVault {
  MacosSecretVault(super.file, this.account);

  final String account;
  static const _channel = MethodChannel('app.auralis/macos-vault');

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
