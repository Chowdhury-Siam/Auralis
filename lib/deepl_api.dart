import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'models.dart';
import 'storage.dart';

class DeepLApiFailure implements Exception {
  const DeepLApiFailure(this.message);
  final String message;
}

typedef DeepLQuota = ({int used, int limit});
typedef DeepLKeyUsage = ({
  String id,
  String label,
  int deviceCharacters,
  DeepLQuota? quota,
  String? refreshError,
});

typedef _Credential = ({
  String id,
  String label,
  String secret,
  int deviceCharacters,
});

/// DeepL API Free credentials and usage are kept outside synced settings.
class DeepLApi extends ChangeNotifier {
  DeepLApi(this._vault, {HttpClient Function()? createClient})
    : _createClient = createClient ?? HttpClient.new;

  static const maxKeys = 10;
  static const maxTexts = 50;
  static final _freeKey = RegExp(r'^[A-Za-z0-9-]{12,128}:fx$');
  final SecretVault _vault;
  final HttpClient Function() _createClient;
  final _clients = <HttpClient>{};
  final _quota = <String, DeepLQuota>{};
  final _refreshErrors = <String, String>{};
  List<_Credential> _credentials = [];
  Future<void>? _loading;
  Future<void> _writes = Future.value();
  String? _selectedId;
  bool _loaded = false, _closed = false;

  String? get selectedId => _selectedId;
  List<DeepLKeyUsage> get keys => [
    for (final key in _credentials)
      (
        id: key.id,
        label: key.label,
        deviceCharacters: key.deviceCharacters,
        quota: _quota[key.id],
        refreshError: _refreshErrors[key.id],
      ),
  ];

  Future<void> load() => _loaded
      ? Future.value()
      : _loading ??= _read().whenComplete(() => _loading = null);

  Future<void> _read() async {
    try {
      final data = await _vault.read();
      final entries = data['keys'] as List? ?? const [];
      if (entries.length > maxKeys) throw const FormatException();
      final keys = <_Credential>[];
      for (final entry in entries) {
        final id = entry['id'] as String;
        final label = entry['label'] as String;
        final secret = entry['secret'] as String;
        final count = entry['deviceCharacters'] as int;
        if (id.isEmpty ||
            label.isEmpty ||
            label.length > 60 ||
            count < 0 ||
            !_freeKey.hasMatch(secret) ||
            keys.any((key) => key.id == id || key.secret == secret)) {
          throw const FormatException();
        }
        keys.add((
          id: id,
          label: label,
          secret: secret,
          deviceCharacters: count,
        ));
      }
      final selected = data['selected'] as String?;
      _selectedId = keys.any((key) => key.id == selected)
          ? selected
          : keys.firstOrNull?.id;
      _credentials = keys;
      _loaded = true;
      if (!_closed) notifyListeners();
    } catch (_) {
      throw const DeepLApiFailure('Could not open the saved DeepL keys.');
    }
  }

  Future<void> add(String label, String secret) async {
    await load();
    label = label.trim();
    secret = secret.trim();
    if (label.isEmpty || label.length > 60) {
      throw const DeepLApiFailure(
        'Enter an account label of up to 60 characters.',
      );
    }
    if (!_freeKey.hasMatch(secret)) {
      throw const DeepLApiFailure('Enter a DeepL API Free key ending in :fx.');
    }
    void checkSlot() {
      if (_credentials.length >= maxKeys) {
        throw const DeepLApiFailure('You can save up to 10 DeepL keys.');
      }
      if (_credentials.any((key) => key.secret == secret)) {
        throw const DeepLApiFailure('This DeepL key is already saved.');
      }
    }

    checkSlot();
    final usage = await _getQuota(secret);
    await _write(() async {
      checkSlot();
      final key = (
        id: SecretVault.newDatabaseKey(),
        label: label,
        secret: secret,
        deviceCharacters: 0,
      );
      await _save([..._credentials, key], _selectedId ?? key.id);
      _quota[key.id] = usage;
    });
  }

  Future<void> select(String id) => _write(() async {
    if (_selectedId == id || !_credentials.any((key) => key.id == id)) return;
    await _save(_credentials, id);
  });

  Future<void> remove(String id) => _write(() async {
    final remaining = _credentials.where((key) => key.id != id).toList();
    if (remaining.length == _credentials.length) return;
    await _save(
      remaining,
      _selectedId == id ? remaining.firstOrNull?.id : _selectedId,
    );
    _quota.remove(id);
    _refreshErrors.remove(id);
  });

  Future<void> _write(Future<void> Function() operation) {
    final pending = _writes.then((_) async {
      if (_closed) {
        throw const DeepLApiFailure('Auralis is closing.');
      }
      await operation();
      if (!_closed) notifyListeners();
    });
    _writes = pending.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return pending;
  }

  Future<void> _save(List<_Credential> keys, String? selected) async {
    try {
      await _vault.write({
        'selected': selected,
        'keys': [
          for (final key in keys)
            {
              'id': key.id,
              'label': key.label,
              'secret': key.secret,
              'deviceCharacters': key.deviceCharacters,
            },
        ],
      });
    } catch (_) {
      throw const DeepLApiFailure(
        'Could not save the DeepL keys or usage on this device.',
      );
    }
    _credentials = keys;
    _selectedId = selected;
  }

  Future<void> refreshUsage() async {
    await load();
    await Future.wait(
      _credentials.map((key) async {
        try {
          final usage = await _getQuota(key.secret);
          if (_closed || !_credentials.any((current) => current.id == key.id)) {
            return;
          }
          _quota[key.id] = usage;
          _refreshErrors.remove(key.id);
        } on DeepLApiFailure catch (error) {
          if (_closed || !_credentials.any((current) => current.id == key.id)) {
            return;
          }
          _refreshErrors[key.id] = error.message;
        }
        if (!_closed) notifyListeners();
      }),
    );
  }

  Future<DeepLQuota> _getQuota(String secret) async {
    final result = await _request('/v2/usage', secret);
    final used = result['character_count'], limit = result['character_limit'];
    if (used is! int || limit is! int || used < 0 || limit < 0) {
      throw const DeepLApiFailure('DeepL returned an invalid account quota.');
    }
    return (used: used, limit: limit);
  }

  Future<List<String>> translate(
    List<String> lines,
    TranslationDirection direction, {
    required bool Function() active,
  }) async {
    if (lines.isEmpty || lines.length > maxTexts) {
      throw const DeepLApiFailure(
        'DeepL accepts up to 50 lyric lines per request.',
      );
    }
    await load();
    if (_closed || !active()) {
      throw const DeepLApiFailure('Translation cancelled.');
    }
    final key = _credentials.where((key) => key.id == _selectedId).firstOrNull;
    if (key == null) {
      throw const DeepLApiFailure(
        'Add a DeepL API Free key in Lyrics & translation settings.',
      );
    }
    final result = await _request(
      '/v2/translate',
      key.secret,
      body: {
        'text': lines,
        'target_lang': direction.target == 'en' ? 'EN-US' : 'JA',
        if (direction.source != 'auto')
          'source_lang': direction.source.toUpperCase(),
        'show_billed_characters': true,
      },
    );
    final entries = result['translations'];
    if (entries is! List || entries.length != lines.length) {
      throw const DeepLApiFailure('DeepL returned an incomplete translation.');
    }
    final translations = <String>[];
    var characters = 0;
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      final text = entry is Map ? entry['text'] : null;
      if (text is! String || text.trim().isEmpty || text.length > 16000) {
        throw const DeepLApiFailure('DeepL returned an invalid lyric line.');
      }
      translations.add(text.trim().replaceAll(RegExp(r'[\r\n]+'), ' '));
      final billed = (entry as Map)['billed_characters'];
      characters += billed is int && billed >= 0
          ? billed
          : lines[i].runes.length;
    }
    if (!_closed) {
      try {
        await _write(() async {
          if (!_credentials.any((current) => current.id == key.id)) return;
          await _save([
            for (final current in _credentials)
              if (current.id == key.id)
                (
                  id: current.id,
                  label: current.label,
                  secret: current.secret,
                  deviceCharacters: current.deviceCharacters + characters,
                )
              else
                current,
          ], _selectedId);
        });
      } on DeepLApiFailure {
        // An unavailable vault must not send the same lyrics to another service.
        if (!_closed && _credentials.any((current) => current.id == key.id)) {
          _refreshErrors[key.id] = 'Could not save the local usage count.';
          notifyListeners();
        }
      }
    }
    return translations;
  }

  Future<Map<String, dynamic>> _request(
    String path,
    String secret, {
    Map<String, Object>? body,
  }) async {
    HttpClient? client;
    try {
      if (_closed) throw const DeepLApiFailure('Auralis is closing.');
      final connection = client = _createClient();
      _clients.add(connection);
      connection.connectionTimeout = const Duration(seconds: 8);
      return await (() async {
        final uri = Uri.https('api-free.deepl.com', path);
        final request = await (body == null
            ? connection.getUrl(uri)
            : connection.postUrl(uri));
        request.followRedirects = false;
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'DeepL-Auth-Key $secret',
        );
        request.headers.set(HttpHeaders.acceptHeader, 'application/json');
        if (body != null) {
          final bytes = utf8.encode(jsonEncode(body));
          request.headers.contentType = ContentType.json;
          request.contentLength = bytes.length;
          request.add(bytes);
        }
        final response = await request.close();
        if (response.statusCode != 200) {
          throw DeepLApiFailure(switch (response.statusCode) {
            401 || 403 => 'DeepL rejected this API Free key.',
            429 => 'DeepL is receiving too many requests. Try again shortly.',
            456 => 'This DeepL account has used its available quota.',
            _ =>
              'DeepL could not complete the request (HTTP ${response.statusCode}).',
          });
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response) {
          if (bytes.length + chunk.length > 256 * 1024) {
            throw const DeepLApiFailure('The DeepL response is too large.');
          }
          bytes.add(chunk);
        }
        final result = jsonDecode(utf8.decode(bytes.takeBytes()));
        if (result is! Map<String, dynamic>) {
          throw const DeepLApiFailure('DeepL returned an unexpected response.');
        }
        return result;
      })().timeout(const Duration(seconds: 15));
    } on DeepLApiFailure {
      rethrow;
    } catch (_) {
      throw const DeepLApiFailure(
        'Could not reach DeepL. Check your connection and try again.',
      );
    } finally {
      _clients.remove(client);
      client?.close(force: true);
    }
  }

  @override
  void dispose() {
    _closed = true;
    for (final client in _clients) {
      client.close(force: true);
    }
    _clients.clear();
    super.dispose();
  }
}
