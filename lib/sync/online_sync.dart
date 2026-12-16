import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../channel_metadata.dart';
import '../deepl_api.dart';
import '../playlist_photos.dart';
import 'playlist_artwork_sync.dart';
import '../telegram/telegram_service.dart';
import 'telegram_profile_sync.dart';
import 'tmdb_credential_sync.dart';
import '../storage.dart';
import '../video_playback_data.dart';
import 'merge_credentials.dart';
import 'merge_projection.dart';
import 'merge_replica.dart';
import 'worker_deployment.dart';
import 'worker_updates.dart';

class OnlineSync extends ChangeNotifier {
  OnlineSync(
    this.settings,
    this.vault, {
    this.deepL,
    this.telegram,
    this.channelMetadata,
    PlaylistPhotoStore? playlistPhotoStore,
    this.workerUpdates,
    this.onApplied,
    WorkerDeploymentService? transport,
  }) : _transport = transport ?? WorkerDeploymentService(),
       _projection = MergeProjection(settings),
       _artwork = playlistPhotoStore == null ? null : PlaylistArtworkSync(settings, playlistPhotoStore) {
    try {
      final data = settings.syncState[_journal];
      if (data != null) _replica = MergeReplica.parse(data as Json);
    } catch (_) {
      _journalDamaged = true;
      message = 'The saved sync journal could not be read. Your local library is still available.';
    }
    _projection.coverage.retireOfflineDownloads(_replica);
    settings.captureSync = _capture;
    settings.prepareSyncCheckpoint = _prepareCheckpoint;
    settings.renameSyncPlaylist = _renamePlaylist;
    settings.videoPlayback.onRemoveSyncHistory = _removeVideoHistory;
    _telegramWasReady = telegramConnected;
    telegram?.addListener(_telegramChanged);
    channelMetadata?.tmdbChanges.addListener(_tmdbChanged);
  }

  static const _journal = 'mergeJournalV1';
  final AppSettings settings;
  final SecretVault vault;
  final DeepLApi? deepL;
  final TelegramService? telegram;
  final ChannelMetadataRepository? channelMetadata;
  final WorkerUpdates? workerUpdates;
  final VoidCallback? onApplied;
  final MergeProjection _projection;
  final PlaylistArtworkSync? _artwork;
  final WorkerDeploymentService _transport;
  MergeReplica? _replica;
  MergeReplica? _sharedCheckpoint;
  int? _sharedRevision;
  _Session? _session;
  MergeCredentials? _credentials;
  TelegramProfileSync? _telegramProfile;
  TmdbCredentialSync? _tmdbCredential;
  String? tmdbStatus;
  Timer? _timer;
  Future<void>? _running;
  bool _disposed = false, _journalDamaged = false, _signingIn = false;
  bool _captureFailed = false;
  int _generation = 0;
  String? message;
  Uri? get url => _session?.url;
  String? get username => _session?.username;
  bool get _usesSyncKey =>
      deepL != null || telegram != null || channelMetadata?.canConfigureTmdb == true;
  bool get canManageWorker => _session != null && _session!.isOwner != false;
  bool get busy => _running != null || _signingIn || _refreshing != null;
  int get queued => _replica?.pending.length ?? 0;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> restore() async {
    try {
      final raw = await vault.read();
      if (_disposed ||
          raw.isEmpty ||
          _journalDamaged ||
          _signingIn ||
          _session != null) {
        return;
      }
      final session = _Session.stored(raw);
      if (_replica?.account != session.account ||
          _replica?.device != session.device) {
        throw const FormatException(
          'The saved sign-in does not match this library.',
        );
      }
      _install(session);
      unawaited(sync());
    } catch (_) {
      message = 'Saved sync sign-in could not be restored.';
      _notify();
    }
  }

  Future<void> signIn(
    Uri url,
    String username,
    String password,
    String passphrase,
  ) async {
    if (_journalDamaged) {
      throw const WorkerDeploymentException(
        'The saved sync journal needs recovery before sign-in.',
      );
    }
    if (_session != null || _signingIn) return;
    if (_usesSyncKey &&
        (passphrase.trim().length < 12 || passphrase == password)) {
      throw const WorkerDeploymentException(
        'Use a separate sync encryption passphrase of at least 12 characters.',
      );
    }
    _signingIn = true;
    _notify();
    try {
      final generation = _generation;
      final health = await _request(url, 'GET', '/health');
      if (health['service'] != 'auralis-sync' || health['mergeProtocol'] != 1) {
        throw const WorkerDeploymentException(
          'Update this Worker before enabling merge sync.',
        );
      }
      final device = _replica?.device ?? mergeNonce();
      final body = await _request(
        url,
        'POST',
        '/v1/auth/login',
        body: {
          'username': username,
          'password': password,
          'deviceId': device,
          'deviceName': Platform.isWindows
              ? 'Auralis for Windows'
              : 'Auralis for Android',
          'platform': Platform.isWindows ? 'windows' : 'android',
        },
      );
      final user = _text(body, 'userId');
      final key = _usesSyncKey
          ? await MergeCredentials.derive(passphrase, user)
          : null;
      final session = _Session.response(url, body, device, key);
      _checkGeneration(generation);
      if (_replica != null && _replica!.account != session.account) {
        throw const WorkerDeploymentException(
          'This local library is linked to another sync account.',
        );
      }
      if (_replica == null) {
        settings.videoPlayback.beginWatchingSync();
        final replica = MergeReplica(
          account: session.account,
          device: session.device,
        );
        _projection.capture(replica, settings.toJson(), initial: true);
        _replica = replica;
        await _save();
      }
      await vault.write(session.toJson());
      _checkGeneration(generation);
      _install(session);
      message = 'Signed in. Merging library changes…';
    } finally {
      _signingIn = false;
      _notify();
    }
    await sync();
  }

  void _install(_Session session) {
    _session = session;
    final api = deepL;
    final key = session.key;
    _credentials = api == null || key == null
        ? null
        : MergeCredentials(api, key);
    _telegramProfile = telegram == null || key == null
        ? null
        : TelegramProfileSync(settings, session.account, key);
    final metadata = channelMetadata;
    _tmdbCredential = key == null || metadata?.canConfigureTmdb != true
        ? null
        : TmdbCredentialSync(settings, session.account, key, metadata!);
    tmdbStatus = metadata?.canConfigureTmdb == true && key == null
        ? 'Sign in again with your sync encryption passphrase to sync the TMDB token.'
        : null;
    _timer?.cancel();
    _timer = Timer.periodic(
      const Duration(seconds: 20),
      (_) => unawaited(sync()),
    );
    _notify();
  }

  Future<void> signOut() async {
    final current = _session;
    if (current == null || busy) return;
    _signingIn = true;
    _notify();
    try {
      await vault.write({});
      _generation++;
      _session = null;
      _credentials = null;
      _telegramProfile = null;
      _tmdbCredential = null;
      tmdbStatus = null;
      telegram?.suggestSyncProfile(null);
      _timer?.cancel();
      message = 'Signed out. Local data and queued changes are kept.';
    } finally {
      _signingIn = false;
      _notify();
    }
    unawaited(
      _request(
        current.url,
        'POST',
        '/v1/auth/logout',
        token: current.access,
      ).then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }

  void _capture(Json raw) {
    final replica = _replica;
    if (_disposed || replica == null) return;
    try {
      _projection.capture(replica, raw);
      settings.syncState[_journal] = replica.toJson();
      _captureFailed = false;
    } catch (_) {
      _captureFailed = true;
    }
  }

  void _renamePlaylist(String previous, String name) {
    final replica = _replica;
    final id = replica?.playlistIds.remove(previous);
    if (id != null) replica!.playlistIds[name] = id;
  }

  void _removeVideoHistory(String id) {
    final replica = _replica;
    if (replica == null || !id.startsWith('telegram:')) return;
    final key = id.substring('telegram:'.length);
    if (!TelegramVideoActivity.isMessage(key)) return;
    replica.edit(MergeField(['videoRecent', key], null), deleted: true);
  }

  void Function()? _prepareCheckpoint() {
    final core = settings.application;
    final replica = _replica;
    if (_disposed || core == null || !core.supportsProduction || replica == null) {
      return null;
    }
    final previous = _sharedCheckpoint;
    if (previous != null && previous.account == replica.account &&
        previous.device == replica.device && previous.cursor == replica.cursor &&
        previous.clock == replica.clock) {
      return null;
    }
    final saved = replica.copy();
    return () => _checkpoint(saved);
  }

  void _checkpoint(MergeReplica replica) {
    final core = settings.application;
    if (_disposed || core == null || !core.supportsProduction) return;
    final previous = _sharedCheckpoint;
    final compatible = previous != null &&
        previous.account == replica.account && previous.device == replica.device;
    try {
      final revision = replica.checkpoint(
        core,
        previous: compatible ? previous : null,
        revision: compatible ? _sharedRevision : null,
      );
      _sharedCheckpoint = revision == null ? null : replica;
      _sharedRevision = revision;
    } catch (_) {
      // The atomic compatibility save already completed. Replay it next time
      // a native checkpoint is available without losing queued operations.
      _sharedCheckpoint = null;
      _sharedRevision = null;
    }
  }

  Future<void> _save() {
    settings.syncState[_journal] = _replica!.toJson();
    return settings.saveSyncCommit();
  }

  Set<String> _receive(MergeReplica replica, Json page) => replica.receive(
    page, MergeProjection.validate,
    application: settings.application,
    durable: _sharedRevision != null,
  );

  Future<void> sync() {
    if (_disposed || _session == null || _replica == null || _signingIn) {
      return Future.value();
    }
    if (_running case final Future<void> running) return running;
    final work = _cycle(_generation).whenComplete(() {
      _running = null;
      _notify();
    });
    _running = work;
    _notify();
    return work;
  }

  void _checkGeneration(int generation) {
    if (_disposed || generation != _generation) {
      throw const WorkerDeploymentException('The sync session has changed.');
    }
  }

  Future<void> _cycle(int generation) async {
    try {
      await settings.save();
      _checkCapture();
      bool active() => !_disposed && generation == _generation;
      final artwork = _artwork;
      if (artwork != null) {
        await artwork.capture(_replica!, active);
        await settings.save();
        _checkGeneration(generation);
      }
      final credentials = _credentials;
      if (credentials != null) {
        await credentials.api.load();
        _checkGeneration(generation);
        await credentials.capture(_replica!);
        _checkGeneration(generation);
        await _save();
      }
      final status = await _authenticated(generation, 'GET', '/v1/sync/status');
      final cursor = status['serverCursor'];
      if (status['userId'] != _session!.user ||
          status['deviceId'] != _session!.device ||
          cursor is! int ||
          cursor < _replica!.cursor) {
        throw const FormatException(
          'Cloud history is older than the local sync journal.',
        );
      }
      var needsPull = _replica!.cursor < cursor;
      final syncedCounters = <String>{};
      for (var iteration = 0; iteration < 18; iteration++) {
        if (needsPull) {
          final page = await _authenticated(
            generation,
            'GET',
            '/v1/sync/pull',
            query: {'cursor': '${_replica!.cursor}', 'limit': '25'},
          );
          if ((page['changes'] as List?)?.isNotEmpty == true) {
            _capture(settings.toJson());
            _checkCapture();
            var previous = _replica!;
            var next = previous.copy();
            var affected = _receive(next, page);
            if (credentials != null) {
              await credentials.apply(next, previous, affected);
              _checkGeneration(generation);
              // Synchronous local saves may have staged more changes while the
              // secure credential vault was being updated.
              _capture(settings.toJson());
              _checkCapture();
              previous = _replica!;
              final credentialView = next.observed.entries
                  .where(
                    (entry) =>
                        entry.value == 'credential' ||
                        entry.key == 'credential-initialized',
                  )
                  .toList();
              next = previous.copy();
              affected = _receive(next, page);
              next.observed.removeWhere((id, value) => value == 'credential');
              next.observed.addEntries(credentialView);
            } else if (affected.any(
              (id) => const {
                'credential',
                'credentialChoice',
              }.contains((next.records[id] ?? previous.records[id])?.domain),
            )) {
              throw const FormatException(
                'API key sync passphrase is required for these changes.',
              );
            }
            _projection.apply(next, previous, affected);
            _replica = next;
            if (artwork != null) {
              await artwork.apply(next, active);
              _checkGeneration(generation);
            }
            await _save();
            onApplied?.call();
          } else {
            _receive(_replica!.copy(), page);
          }
          if (page['hasMore'] == true) continue;
        }
        if (_replica!.cursor < cursor) {
          throw const FormatException('Cloud change history is incomplete.');
        }
        if (artwork != null) {
          final changed = await artwork.apply(_replica!, active);
          _checkGeneration(generation);
          if (changed) {
            await _save();
            onApplied?.call();
          }
        }
        try {
          await _syncTelegram(generation);
          telegramProfileStatus = null;
        } on FormatException catch (error) {
          telegramProfileStatus = error.message;
        }
        _checkGeneration(generation);
        if (_tmdbCredential case final tmdb?) {
          try {
            if (await tmdb.reconcile(active)) {
              await settings.save();
            }
            tmdbStatus = null;
          } on FormatException catch (error) {
            tmdbStatus = error.message;
          } catch (_) {
            tmdbStatus = 'The TMDB token could not sync. Auralis will retry.';
          }
          _checkGeneration(generation);
        }
        _checkCapture();
        final batch = _batch(_replica!, syncedCounters);
        if (batch.operations.isEmpty) {
          message = _replica!.pending.isEmpty
              ? 'Settings and library changes merged.'
              : 'Sync will continue in the background.';
          return;
        }
        await _save();
        final result = await _authenticated(
          generation,
          'POST',
          '/v1/sync/push',
          body: {'operations': batch.operations},
        );
        final accepted = _validateReceipt(result, batch.operations);
        for (final id in accepted) {
          if (batch.counterKeys[id] case final String key) {
            syncedCounters.add(key);
          }
        }
        needsPull = true;
        // Durable operation IDs are cleared exclusively after pulling our
        // committed change back. A dropped response is safe to retry.
      }
      message = 'Sync will continue in the background.';
    } on WorkerDeploymentException catch (error) {
      if (generation == _generation) message = error.message;
    } on FormatException catch (error) {
      if (generation == _generation) message = error.message;
    } catch (_) {
      if (generation == _generation) {
        message = 'Sync could not finish. Local changes are kept for retry.';
      }
    }
  }

  bool _telegramWasReady = false;
  String? telegramProfileStatus;
  bool get telegramProfileAvailable => telegram?.suggestedProfile != null;
  bool get telegramConnected => telegram?.ready == true;

  void _tmdbChanged() => unawaited(sync());

  void _telegramChanged() {
    final ready = telegramConnected;
    if (ready == _telegramWasReady) return;
    _telegramWasReady = ready;
    _notify();
  }

  Future<void> _syncTelegram(int generation, {bool useLocal = false}) async {
    final service = telegram;
    final encrypted = _telegramProfile;
    if (service == null || encrypted == null) return;
    var profile = await encrypted.read();
    _checkGeneration(generation);
    if ((profile == null || useLocal) && service.ready) {
      try {
        final local = await service.readSyncProfile();
        _checkGeneration(generation);
        if (local != null) {
          await encrypted.save(local, active: () => !_disposed && generation == _generation);
          _checkGeneration(generation);
          await settings.save();
          profile = local;
        } else if (useLocal) {
          throw const FormatException('Connect Telegram and try again.');
        }
      } catch (_) {
        if (useLocal || generation != _generation) rethrow;
      }
    }
    service.suggestSyncProfile(profile);
  }

  Future<void> shareTelegramProfile() async {
    if (busy || _session == null || _telegramProfile == null) return;
    await _syncTelegram(_generation, useLocal: true);
    await sync();
  }

  void _checkCapture() {
    if (_captureFailed) {
      throw const FormatException(
        'Local changes could not be prepared for sync. Your library is kept on this device.',
      );
    }
  }

  static ({List<Json> operations, Map<String, String> counterKeys}) _batch(
    MergeReplica replica,
    Set<String> syncedCounters,
  ) {
    final operations = <Json>[];
    final counterKeys = <String, String>{};
    const limit = 58 * 1024;
    var bytes = 20;
    for (final entry in replica.pending.entries) {
      final key = entry.key, edit = entry.value;
      // Playback can advance while a push is in flight. Keep newer totals
      // durable and let the next cycle send them after this receipt is pulled.
      final counter = counterDomains.contains(edit.field.domain);
      if (counter && syncedCounters.contains(key)) continue;
      final operation = edit.request(replica.versions[key] ?? 0);
      final length = utf8.encode(jsonEncode(operation)).length + 1;
      if (bytes + length > limit) {
        if (operations.isEmpty) {
          throw const FormatException(
            'A local sync record exceeds the Worker size limit.',
          );
        }
        break;
      }
      operations.add(operation);
      if (counter) counterKeys[edit.opId] = key;
      bytes += length;
      if (operations.length == 25) break;
    }
    return (operations: operations, counterKeys: counterKeys);
  }

  static List<String> _validateReceipt(Json result, List<Json> batch) {
    final pending = {for (final item in batch) item['operationId']};
    final accepted = <String>[];
    for (final key in ['accepted', 'conflicts']) {
      final receipts = result[key];
      if (receipts is! List) {
        throw const FormatException('Invalid Worker receipt.');
      }
      for (final item in receipts) {
        final id = item is Json ? item['operationId'] : null;
        if (id is! String || !pending.remove(id)) {
          throw const FormatException('Invalid Worker receipt.');
        }
        if (key == 'accepted') accepted.add(id);
      }
    }
    if (pending.isNotEmpty) {
      throw const FormatException('Incomplete Worker receipt.');
    }
    return accepted;
  }

  Future<_Session>? _refreshing;

  // Account tokens are only sent to the Worker that issued the sign-in.
  Future<String?> roomAccess(Uri backend) async {
    if (url != backend) return null;
    return (await _activeSession(_generation)).access;
  }

  Future<_Session> _activeSession(int generation) async {
    _checkGeneration(generation);
    final session = _session!;
    if (DateTime.now().millisecondsSinceEpoch + 5000 < session.expiresAt) {
      return session;
    }
    return _refreshing ??= _refreshSession(generation, session)
        .whenComplete(() => _refreshing = null);
  }

  Future<_Session> _refreshSession(int generation, _Session session) async {
    final response = await _request(
      session.url,
      'POST',
      '/v1/auth/refresh',
      body: {'deviceId': session.device, 'refreshToken': session.refresh},
    );
    _checkGeneration(generation);
    final updated = _Session.response(
      session.url, response, session.device, session.key,
    );
    if (updated.account != session.account) {
      throw const FormatException('Invalid refreshed session.');
    }
    await vault.write(updated.toJson());
    _checkGeneration(generation);
    return _session = updated;
  }

  Future<Json> _authenticated(
    int generation,
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
  }) async {
    final session = await _activeSession(generation);
    _checkGeneration(generation);
    final result = await _request(
      session.url,
      method,
      path,
      body: body,
      query: query,
      token: session.access,
    );
    _checkGeneration(generation);
    return result;
  }

  Future<Json> _request(
    Uri url,
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    String? token,
  }) async {
    final (status, data) = await _transport.requestJson(
      method,
      url.replace(path: path, queryParameters: query),
      token: token,
      payload: body == null ? null : jsonEncode(body),
    );
    if (status >= 200 && status < 300 && data['ok'] == true) return data;
    throw WorkerDeploymentException(switch (data['code']) {
      'INVALID_CREDENTIALS' =>
        'Auralis could not sign in with those credentials.',
      'INVALID_REFRESH_TOKEN' || 'UNAUTHORIZED' =>
        'Your sync session expired. Sign out and sign in again.',
      'RATE_LIMITED' => 'The Worker is busy. Try again shortly.',
      _ => 'The Worker could not complete this sync request (HTTP $status).',
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _timer?.cancel();
    telegram?.removeListener(_telegramChanged);
    channelMetadata?.tmdbChanges.removeListener(_tmdbChanged);
    settings.captureSync = null;
    settings.prepareSyncCheckpoint = null;
    settings.renameSyncPlaylist = null;
    settings.videoPlayback.onRemoveSyncHistory = null;
    super.dispose();
  }
}

String _text(Json data, String key) {
  final value = data[key];
  if (value is! String || value.isEmpty || value.length > 4096) {
    throw const FormatException('Invalid sync session.');
  }
  return value;
}

class _Session {
  _Session(
    this.url,
    this.user,
    this.username,
    this.device,
    this.access,
    this.refresh,
    this.expiresAt,
    this.key,
    this.isOwner,
  );

  factory _Session.response(Uri url, Json data, String device, List<int>? key) {
    if (data['deviceId'] != device || data['expiresAt'] is! int) {
      throw const FormatException('Invalid sync session.');
    }
    return _Session(
      url,
      _text(data, 'userId'),
      _text(data, 'username'),
      device,
      _text(data, 'accessToken'),
      _text(data, 'refreshToken'),
      data['expiresAt'] as int,
      key,
      data['isOwner'] is bool ? data['isOwner'] as bool : null,
    );
  }

  factory _Session.stored(Json data) {
    final raw = data['key'];
    final key = raw == null ? null : base64Url.decode(raw as String);
    if (key != null && key.length != 32) {
      throw const FormatException('Invalid API key sync credential.');
    }
    return _Session.response(
      WorkerDeploymentService.backendUri(_text(data, 'url')),
      data,
      _text(data, 'deviceId'),
      key,
    );
  }

  final Uri url;
  final String user, username, device, access, refresh;
  final int expiresAt;
  final bool? isOwner;
  final List<int>? key;
  String get account => mergeId([url.origin, user]);

  Json toJson() => {
    'url': url.toString(),
    'userId': user,
    'username': username,
    'isOwner': isOwner,
    'deviceId': device,
    'accessToken': access,
    'refreshToken': refresh,
    'expiresAt': expiresAt,
    if (key != null) 'key': base64UrlEncode(key!),
  };
}
