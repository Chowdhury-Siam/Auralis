import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../deepl_api.dart';
import '../models.dart';
import '../playlist_photos.dart';
import 'playlist_artwork_sync.dart';
import '../telegram/telegram_service.dart';
import 'telegram_profile_sync.dart';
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
    settings.captureSync = _capture;
    settings.renameSyncPlaylist = _renamePlaylist;
    settings.videoPlayback.onRemoveSyncHistory = _removeVideoHistory;
    telegram?.offline.onSelection = _offlineSelection;
  }

  static const _journal = 'mergeJournalV1';
  final AppSettings settings;
  final SecretVault vault;
  final DeepLApi? deepL;
  final TelegramService? telegram;
  final WorkerUpdates? workerUpdates;
  final VoidCallback? onApplied;
  final MergeProjection _projection;
  final PlaylistArtworkSync? _artwork;
  final WorkerDeploymentService _transport;
  MergeReplica? _replica;
  _Session? _session;
  MergeCredentials? _credentials;
  TelegramProfileSync? _telegramProfile;
  Timer? _timer;
  Future<void>? _running;
  bool _disposed = false, _journalDamaged = false, _signingIn = false;
  bool _captureFailed = false;
  int _generation = 0;
  String? message;
  Uri? get url => _session?.url;
  String? get username => _session?.username;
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
    if ((deepL != null || telegram != null) &&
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
      final key = deepL == null && telegram == null
          ? null
          : await MergeCredentials.derive(passphrase, user);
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

  Future<void> _save() {
    settings.syncState[_journal] = _replica!.toJson();
    return settings.saveSyncCommit();
  }

  Future<void> sync() {
    if (_disposed || _session == null || _replica == null || _signingIn) {
      return Future.value();
    }
    if (_running case final Future<void> running) return running;
    final work = _cycle(_generation);
    _running = work;
    _notify();
    return work.whenComplete(() {
      _running = null;
      _notify();
    });
  }

  void _checkGeneration(int generation) {
    if (_disposed || generation != _generation) {
      throw const WorkerDeploymentException('The sync session has changed.');
    }
  }

  Future<void> _cycle(int generation) async {
    try {
      await _seedDownloads();
      _checkGeneration(generation);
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
      for (var iteration = 0; iteration < 18; iteration++) {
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
          var affected = next.receive(page, MergeProjection.validate);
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
            affected = next.receive(page, MergeProjection.validate);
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
          _replica!.copy().receive(page, MergeProjection.validate);
          if (_replica!.cursor < cursor) {
            throw const FormatException('Cloud change history is incomplete.');
          }
        }
        if (page['hasMore'] == true) continue;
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
        _checkCapture();
        if (_replica!.pending.isEmpty) {
          message = 'Settings and library changes merged.';
          return;
        }
        final batch = _batch(_replica!);
        await _save();
        final result = await _authenticated(
          generation,
          'POST',
          '/v1/sync/push',
          body: {'operations': batch},
        );
        _validateReceipt(result, batch);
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

  bool restoringDownloads = false;
  String? downloadStatus, telegramProfileStatus;
  bool get telegramProfileAvailable => telegram?.suggestedProfile != null;
  bool get telegramConnected => telegram?.ready == true;
  int get pendingDownloads {
    final service = telegram;
    if (service == null) return 0;
    return _projection.coverage.offlinePlan
        .where((item) => !service.offline.contains(item.id, video: item.video)).length;
  }

  void _offlineSelection(String id, bool video, bool saved) {
    _projection.coverage.setOffline(id, video: video, saved: saved);
    unawaited(settings.save().then<void>((_) => _notify(), onError: (Object _) {}));
  }

  Future<void> _seedDownloads() async {
    final service = telegram;
    final coverage = _projection.coverage;
    if (service == null || coverage.importedLocalDownloads) return;
    await service.offline.load();
    for (final video in [false, true]) {
      for (final track in service.offline.tracks(video: video)) {
        coverage.setOffline(track.id, video: video, saved: true);
      }
    }
    coverage.importedLocalDownloads = true;
  }

  Future<void> restoreDownloads() async {
    final service = telegram;
    if (service == null || !service.ready || _session == null || restoringDownloads) return;
    restoringDownloads = true;
    final generation = _generation;
    var saved = 0, unavailable = 0;
    final items = _projection.coverage.offlinePlan.toList();
    try {
      for (final item in items) {
        if (_disposed || generation != _generation || !service.ready) break;
        if (service.offline.contains(item.id, video: item.video)) continue;
        final reference = Track(id: item.id, title: '', artist: '', source: 'Telegram');
        try {
          downloadStatus = 'Restoring offline downloads… $saved saved';
          _notify();
          final track = item.video
              ? await service.restoreVideo(reference)
              : await service.restoreMusic(reference);
          if (_disposed || generation != _generation || !service.ready) break;
          if (track == null) {
            unavailable++;
            continue;
          }
          await service.saveOffline(track, video: item.video, recordSelection: false);
          saved++;
        } catch (_) {
          unavailable++;
        }
      }
    } finally {
      restoringDownloads = false;
      downloadStatus = unavailable == 0
          ? '$saved downloads restored.'
          : '$saved downloads restored. $unavailable could not be downloaded.';
      _notify();
    }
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

  static List<Json> _batch(MergeReplica replica) {
    final result = <Json>[];
    const limit = 58 * 1024;
    var bytes = 20;
    for (final entry in replica.pending.entries) {
      final operation = entry.value.request(replica.versions[entry.key] ?? 0);
      final length = utf8.encode(jsonEncode(operation)).length + 1;
      if (bytes + length > limit) {
        if (result.isEmpty) {
          throw const FormatException(
            'A local sync record exceeds the Worker size limit.',
          );
        }
        break;
      }
      result.add(operation);
      bytes += length;
      if (result.length == 25) break;
    }
    return result;
  }

  static void _validateReceipt(Json result, List<Json> batch) {
    final pending = {for (final item in batch) item['operationId']};
    for (final key in ['accepted', 'conflicts']) {
      final receipts = result[key];
      if (receipts is! List) {
        throw const FormatException('Invalid Worker receipt.');
      }
      for (final item in receipts) {
        if (item is! Json || !pending.remove(item['operationId'])) {
          throw const FormatException('Invalid Worker receipt.');
        }
      }
    }
    if (pending.isNotEmpty) {
      throw const FormatException('Incomplete Worker receipt.');
    }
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
    telegram?.offline.onSelection = null;
    settings.captureSync = null;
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
