import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import '../channel_metadata.dart';
import '../library_content.dart';
import '../storage.dart';

class TmdbCredentialSync {
  TmdbCredentialSync(
    AppSettings settings,
    String account,
    List<int> key,
    this.repository,
  ) : _content = PortableContent(settings),
      _secret = SecretKey(key),
      _associatedData = utf8.encode('auralis/tmdb/credential/v1/$account');

  static final _cipher = AesGcm.with256bits();
  static final _id = PortableContent.key('tmdbCredential', 'primary');
  final PortableContent _content;
  final SecretKey _secret;
  final List<int> _associatedData;
  final ChannelMetadataRepository repository;

  Future<TmdbCredential?> _read() async {
    if (_content.revision(_id) == null) return null;
    try {
      final encrypted = _content.readSmall(_id);
      if (encrypted == null) {
        throw const FormatException('Missing encrypted token data.');
      }
      final box = SecretBox.fromConcatenation(
        encrypted,
        nonceLength: 12,
        macLength: 16,
      );
      final plain = await _cipher.decrypt(
        box,
        secretKey: _secret,
        aad: _associatedData,
      );
      final payload = jsonDecode(utf8.decode(plain));
      if (payload case [final int updatedAt, final String? token]
          when updatedAt >= 0 &&
              updatedAt <= 8640000000000000 &&
              (token == null ? updatedAt > 0 : isTmdbToken(token))) {
        return (token: token, updatedAt: updatedAt);
      }
      throw const FormatException('Invalid token data.');
    } catch (_) {
      throw const FormatException(
        'The encrypted TMDB token could not be opened with this sync passphrase.',
      );
    }
  }

  Future<bool> reconcile(bool Function() active) async {
    final local = repository.tmdbCredential;
    final remote = await _read();
    bool unchanged() => active() && repository.tmdbCredential == local;
    if (!unchanged() || local == remote) return false;
    if (remote != null && remote.updatedAt >= local.updatedAt) {
      await repository.applyTmdbCredential(
        remote,
        ifUnchanged: local,
        active: active,
      );
      return false;
    }
    // No token on a new device is different from intentionally removing one.
    if (local.token == null && local.updatedAt == 0) return false;
    final box = await _cipher.encrypt(
      utf8.encode(jsonEncode([local.updatedAt, local.token])),
      secretKey: _secret,
      aad: _associatedData,
    );
    if (!unchanged()) return false;
    _content.stageSmall(_id, box.concatenation());
    return true;
  }
}
