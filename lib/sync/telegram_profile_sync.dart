import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import '../library_content.dart';
import '../storage.dart';
import '../telegram/synced_profile.dart';

class TelegramProfileSync {
  TelegramProfileSync(AppSettings settings, this.account, List<int> key)
    : content = PortableContent(settings),
      _secret = SecretKey(key);

  static final _cipher = AesGcm.with256bits();
  static final id = PortableContent.key('telegramProfile', 'primary');
  final PortableContent content;
  final String account;
  final SecretKey _secret;
  List<int> get _associatedData =>
      utf8.encode('auralis/telegram/profile/v1/$account');

  Future<SyncedTelegramProfile?> read() async {
    final bytes = content.readSmall(id);
    if (bytes == null) return null;
    try {
      final box = SecretBox.fromConcatenation(
        bytes,
        nonceLength: 12,
        macLength: 16,
      );
      final plain = await _cipher.decrypt(
        box,
        secretKey: _secret,
        aad: _associatedData,
      );
      return SyncedTelegramProfile.fromJson(
        jsonDecode(utf8.decode(plain)) as Map<String, dynamic>,
      );
    } catch (_) {
      throw const FormatException(
        'The encrypted Telegram profile could not be opened with this sync passphrase.',
      );
    }
  }

  Future<void> save(
    SyncedTelegramProfile value, {
    required bool Function() active,
  }) async {
    final previous = await read();
    if (!active() ||
        jsonEncode(previous?.toJson()) == jsonEncode(value.toJson())) {
      return;
    }
    final box = await _cipher.encrypt(
      utf8.encode(jsonEncode(value.toJson())),
      secretKey: _secret,
      aad: _associatedData,
    );
    if (!active()) return;
    content.stageSmall(id, box.concatenation());
  }
}
