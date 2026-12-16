import 'native/core.dart' show ApplicationJobs, ApplicationJobKind;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'models.dart';
import 'storage.dart';
import 'translation_usage.dart';

class DeepLApiFailure implements Exception {
  const DeepLApiFailure(this.message);
  final String message;
}

typedef DeepLQuota = ({int used, int limit});
typedef DeepLKeyUsage = ({
  String id,
  String label,
  int deviceCharacters,
  TranslationCounts counts,
  DeepLQuota? quota,
  bool includesSyncedUsage,
  String? refreshError,
});

typedef _Credential = ({
  String id,
  String label,
  String secret,
  int deviceCharacters,
  TranslationCounts counts,
});

/// DeepL secrets and device usage are stored in the OS-protected vault.
class DeepLApi extends ChangeNotifier {
  DeepLApi(this._vault, {HttpClient Function()? createClient, this.jobs})
    : _createClient = createClient ?? HttpClient.new;

  static const maxKeys = 10;
  static const maxTexts = 50;
  static final _freeKey = RegExp(r'^[A-Za-z0-9-]{12,128}:fx$');
  final SecretVault _vault;
  final ApplicationJobs? jobs;
  final HttpClient Function() _createClient;
  final _clients = <HttpClient>{};
  final _quota = <String, DeepLQuota>{};
  Map<String, Map<String, int>> _sharedUsage = {};

  Map<String, Map<String, int>> get syncUsage => {
    for (final key in _credentials)
      key.secret: {
        'billed': key.deviceCharacters,
        ...translationCountsToJson(key.counts),
      },
  };

  void applySharedUsage(Map<String, Map<String, int>> values) {
    if (jsonEncode(_sharedUsage) == jsonEncode(values)) return;
    _sharedUsage = values;
    if (!_closed) notifyListeners();
  }

  int _total(_Credential key, String field, int local) =>
      local + (_sharedUsage[key.secret]?[field] ?? 0);
  final _refreshErrors = <String, String>{};
  List<_Credential> _credentials = [];
  Future<void>? _loading;
  Future<void> _writes = Future.value();
  Future<void> _translations = Future.value();
  final _rateLimited = <String, DateTime>{};
  String? _selectedId;
  String? _syncScope;
  Map<String, dynamic> _inactiveProfiles = {};
  String? get boundScope => _syncScope;

  List<Map<String, dynamic>> get syncConfiguration => [
    for (final key in _credentials)
      {
        'label': key.label,
        'secret': key.secret,
        'selected': key.id == _selectedId,
      },
  ];

  Future<void> useSyncScope(String scope) => _queueRequest(() async {
    await load();
    if (_syncScope == scope) return;
    await _write(() async {
      final previousScope = _syncScope;
      final inactive = Map<String, dynamic>.of(_inactiveProfiles);
      final current = _encodeProfile(_credentials, _selectedId);
      // Only keys that have never been bound can follow the first sign-in.
      final next = previousScope == null
          ? current
          : (inactive.remove(scope) as Map<String, dynamic>? ?? {});
      final (keys, selected) = _decodeProfile(next);
      if (previousScope != null) inactive[previousScope] = current;
      await _writeVault(next, scope, inactive);
      _credentials = keys;
      _selectedId = selected;
      _syncScope = scope;
      _inactiveProfiles = inactive;
      if (previousScope != null) {
        _quota.clear();
        _refreshErrors.clear();
        _rateLimited.clear();
        _sharedUsage = {};
      }
    });
  });

  Future<bool> applySyncConfiguration(
    Iterable<Map<String, dynamic>> entries, {
    required String? selected,
    required String ifUnchanged,
    Set<String> removed = const {},
  }) async {
    bool applied = false;
    await _write(() async {
      if (jsonEncode(syncConfiguration) != ifUnchanged) return;
      final old = {for (final key in _credentials) key.secret: key};
      final merged = Map<String, _Credential>.of(old)
        ..removeWhere((secret, _) => removed.contains(secret));
      final received = <String>{};
      for (final entry in entries) {
        final secret = entry['secret'],
            label = entry['label'],
            id = entry['id'];
        if (secret is! String ||
            !_freeKey.hasMatch(secret) ||
            label is! String ||
            label.isEmpty ||
            label.length > 60 ||
            id is! String ||
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(id) ||
            !received.add(secret)) {
          throw const DeepLApiFailure('Invalid encrypted DeepL configuration.');
        }
        merged[secret] = (
          id: old[secret]?.id ?? id,
          label: label,
          secret: secret,
          deviceCharacters: old[secret]?.deviceCharacters ?? 0,
          counts: old[secret]?.counts ?? emptyTranslationCounts,
        );
      }
      if (merged.length > 1000) {
        throw const DeepLApiFailure(
          'The merged API key vault exceeds its capacity.',
        );
      }
      final keys = merged.values.toList();
      final choice =
          merged[selected]?.id ??
          keys.where((key) => key.id == _selectedId).firstOrNull?.id ??
          keys.firstOrNull?.id;
      final next = [
        for (final key in keys)
          {
            'label': key.label,
            'secret': key.secret,
            'selected': key.id == choice,
          },
      ];
      if (jsonEncode(next) != ifUnchanged) await _save(keys, choice);
      applied = true;
    });
    return applied;
  }

  bool _loaded = false, _closed = false;

  String? get selectedId => _selectedId;
  List<DeepLKeyUsage> get keys => [
    for (final key in _credentials)
      (
        id: key.id,
        label: key.label,
        deviceCharacters: _total(key, 'billed', key.deviceCharacters),
        counts: (
          submittedCharacters: _total(
            key,
            'submittedCharacters',
            key.counts.submittedCharacters,
          ),
          requests: _total(key, 'requests', key.counts.requests),
          translatedSegments: _total(
            key,
            'translatedSegments',
            key.counts.translatedSegments,
          ),
        ),
        includesSyncedUsage: _sharedUsage.containsKey(key.secret),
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
      final (keys, selected) = _decodeProfile(data);
      final inactive = data['inactiveProfiles'] as Map<String, dynamic>?;
      _syncScope = data['syncScope'] as String?;
      _inactiveProfiles = inactive ?? {};
      _selectedId = selected;
      _credentials = keys;
      _loaded = true;
      if (!_closed) notifyListeners();
    } catch (_) {
      throw const DeepLApiFailure('Could not open the saved DeepL keys.');
    }
  }

  (List<_Credential>, String?) _decodeProfile(Map<String, dynamic> data) {
    final entries = data['keys'] as List? ?? const [];
    if (entries.length > 1000) throw const FormatException();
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
        counts: translationCountsFromJson(entry['counts']),
      ));
    }
    final selected = data['selected'] as String?;
    return (
      keys,
      keys.any((key) => key.id == selected) ? selected : keys.firstOrNull?.id,
    );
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

    final scope = _syncScope;
    checkSlot();
    final usage = await _getQuota(secret);
    await _write(() async {
      if (_syncScope != scope) {
        throw const DeepLApiFailure(
          'The Auralis account changed. Add the key again.',
        );
      }
      checkSlot();
      final key = (
        id: SecretVault.newDatabaseKey(),
        label: label,
        secret: secret,
        deviceCharacters: 0,
        counts: emptyTranslationCounts,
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
    _rateLimited.remove(id);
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

  Map<String, dynamic> _encodeProfile(
    List<_Credential> keys,
    String? selected,
  ) => {
    'selected': selected,
    'keys': [
      for (final key in keys)
        {
          'id': key.id,
          'label': key.label,
          'secret': key.secret,
          'deviceCharacters': key.deviceCharacters,
          'counts': translationCountsToJson(key.counts),
        },
    ],
  };

  Future<void> _writeVault(
    Map<String, dynamic> profile,
    String? scope,
    Map<String, dynamic> inactive,
  ) async {
    try {
      await _vault.write({
        ...profile,
        'syncScope': ?scope,
        if (inactive.isNotEmpty) 'inactiveProfiles': inactive,
      });
    } catch (_) {
      throw const DeepLApiFailure(
        'Could not save the DeepL keys or usage on this device.',
      );
    }
  }

  Future<void> _save(List<_Credential> keys, String? selected) async {
    await _writeVault(
      _encodeProfile(keys, selected),
      _syncScope,
      _inactiveProfiles,
    );
    _credentials = keys;
    _selectedId = selected;
  }

  Future<void> refreshUsage() => _queueRequest(_refreshUsage);

  Future<void> _refreshUsage() async {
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
    String? context,
    String? keyId,
  }) => _queueRequest(
    () => _translate(
      lines,
      direction,
      active: active,
      context: context,
      keyId: keyId,
    ),
  );

  Future<T> _queueRequest<T>(Future<T> Function() work) {
    final pending = _translations.then((_) => work());
    _translations = pending.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return pending;
  }

  Future<List<String>> _translate(
    List<String> lines,
    TranslationDirection direction, {
    required bool Function() active,
    String? context,
    String? keyId,
  }) async {
    if (lines.isEmpty || lines.length > maxTexts) {
      throw const DeepLApiFailure(
        'DeepL accepts up to 50 lyric segments per request.',
      );
    }
    await load();
    if (_closed || !active()) {
      throw const DeepLApiFailure('Translation cancelled.');
    }
    final id = keyId ?? _selectedId;
    final key = _credentials.where((key) => key.id == id).firstOrNull;
    if (key == null) {
      throw const DeepLApiFailure(
        'Select a DeepL API Free key in Lyrics & translation settings.',
      );
    }
    if (_rateLimited[key.id]?.isAfter(DateTime.now()) == true) {
      throw const DeepLApiFailure(
        'DeepL is receiving too many requests. Try again shortly.',
      );
    }
    final textCharacters = lines.fold<int>(
      0,
      (total, line) => total + line.runes.length,
    );
    final quota = _quota[key.id];
    if (quota != null && textCharacters > quota.limit - quota.used) {
      throw const DeepLApiFailure(
        'This DeepL request exceeds the remaining account quota.',
      );
    }
    final body = utf8.encode(
      jsonEncode({
        'text': lines,
        'target_lang': direction.to.deepLTarget,
        if (!direction.isAutomatic) 'source_lang': direction.from.deepLSource,
        if (context != null && context.isNotEmpty) 'context': context,
        'show_billed_characters': true,
      }),
    );
    if (body.length > 128 * 1024) {
      throw const DeepLApiFailure(
        'These lyrics exceed the DeepL request size limit.',
      );
    }

    final translations = <String>[];
    var submitted = false, billedCharacters = 0, successful = false;
    try {
      final result = await _request(
        '/v2/translate',
        key.secret,
        body: body,
        onSubmit: () => submitted = true,
        onStatus: (status) {
          if (status == 429) {
            _rateLimited[key.id] = DateTime.now().add(
              const Duration(seconds: 30),
            );
          } else if (status == 456) {
            if (_quota[key.id] case final previous?) {
              _quota[key.id] = (used: previous.limit, limit: previous.limit);
            }
          }
        },
      );
      final entries = result['translations'];
      if (entries is! List || entries.length != lines.length) {
        throw const DeepLApiFailure(
          'DeepL returned an incomplete translation.',
        );
      }
      for (var i = 0; i < entries.length; i++) {
        final entry = entries[i];
        final text = entry is Map ? entry['text'] : null;
        if (text is! String || text.trim().isEmpty || text.length > 16000) {
          throw const DeepLApiFailure('DeepL returned an invalid lyric line.');
        }
        translations.add(text.trim().replaceAll(RegExp(r'[\r\n]+'), ' '));
        final billed = (entry as Map)['billed_characters'];
        billedCharacters += billed is int && billed >= 0
            ? billed
            : lines[i].runes.length;
      }
      successful = true;
      return translations;
    } finally {
      if (submitted && !_closed) {
        try {
          await _write(() async {
            final current = _credentials
                .where((current) => current.id == key.id)
                .firstOrNull;
            if (current == null) return;
            if (successful) {
              if (_quota[key.id] case final previous?) {
                _quota[key.id] = (
                  used: previous.used + billedCharacters,
                  limit: previous.limit,
                );
              }
            }
            await _save([
              for (final entry in _credentials)
                if (entry.id == key.id)
                  (
                    id: entry.id,
                    label: entry.label,
                    secret: entry.secret,
                    deviceCharacters:
                        entry.deviceCharacters +
                        (successful ? billedCharacters : 0),
                    counts: (
                      submittedCharacters:
                          entry.counts.submittedCharacters +
                          textCharacters +
                          (context?.runes.length ?? 0),
                      requests: entry.counts.requests + 1,
                      translatedSegments:
                          entry.counts.translatedSegments +
                          (successful ? translations.length : 0),
                    ),
                  )
                else
                  entry,
            ], _selectedId);
          });
        } on DeepLApiFailure {
          // A vault failure should not resend lyrics to a fallback service.
          if (!_closed && _credentials.any((current) => current.id == key.id)) {
            _refreshErrors[key.id] = 'Could not save the local usage count.';
            notifyListeners();
          }
        }
      }
    }
  }

  Future<Map<String, dynamic>> _request(
    String path,
    String secret, {
    List<int>? body,
    void Function()? onSubmit,
    void Function(int)? onStatus,
  }) async {
    Future<Map<String, dynamic>> fetch() => _fetch(
      path, secret, body: body, onSubmit: onSubmit, onStatus: onStatus,
    );
    return jobs?.run(
      ApplicationJobKind.translation, fetch, active: () => !_closed,
    ) ?? fetch();
  }

  Future<Map<String, dynamic>> _fetch(
    String path,
    String secret, {
    List<int>? body,
    void Function()? onSubmit,
    void Function(int)? onStatus,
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
          request.headers.contentType = ContentType.json;
          request.contentLength = body.length;
          request.add(body);
        }
        onSubmit?.call();
        final response = await request.close();
        onStatus?.call(response.statusCode);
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
