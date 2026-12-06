import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../data_backup.dart';
import '../deepl_api.dart';
import '../json_processing.dart';
import '../models.dart';
import '../playlist_photos.dart';
import '../storage.dart';
import '../telegram/telegram_service.dart';
import '../video_playback_data.dart';
import 'document.dart';
import 'deployment.dart';
import 'portable.dart';
import 'content.dart';
import 'credential_cipher.dart';
part 'accounts.dart';
part 'credentials.dart';
part 'telegram_account.dart';

class _SyncRequestFailure extends FormatException {
  _SyncRequestFailure(int status)
    : super(switch (status) {
        HttpStatus.unauthorized || HttpStatus.forbidden =>
          'The Worker rejected this sign-in (HTTP $status). Sign in again to the same Worker and account.',
        HttpStatus.notFound =>
          'The sync endpoint was not found (HTTP $status). Check your Worker URL.',
        HttpStatus.tooManyRequests =>
          'The Worker is rate limiting sync (HTTP $status).',
        >= 500 =>
          'The sync Worker or its database is unavailable (HTTP $status).',
        _ => 'The Worker rejected the sync request (HTTP $status).',
      });
}

class SyncController extends ChangeNotifier {
  SyncController(
    this.settings,
    this.vault, {
    required this.onApplied,
    required this.paused,
    this.deploymentVault,
    this.telegram,
    this.deepL,
    this.workerVersion = currentSyncWorkerVersion,
  }) {
    settings.captureSync = _capture;
    settings.onSaved = () {
      if (connected && document.dirty.any(_canSend)) _schedule();
    };
    deepL?.addListener(_schedule);
    telegram?.addListener(_telegramChanged);
    telegram?.offline.onRecord = _recordOffline;
    telegram?.remoteOfflineRecord = _hasRemoteOfflineRecord;
    if (telegram != null) {
      _telegramTimer = Timer.periodic(
        const Duration(seconds: 8),
        (_) => unawaited(syncTelegramAccount()),
      );
    }
  }
  String _offlineKey(String id, bool video) =>
      '${video ? 'video' : 'music'}:$id';

  bool _hasRemoteOfflineRecord(String id, bool video) {
    final part = _offlineKey(id, video);
    final local = settings.syncState['device'];
    return settings.portableMedia['offline']?.entries.any(
          (entry) =>
              entry.key != '$local:$part' && entry.key.endsWith(':$part'),
        ) ??
        false;
  }

  Future<void> _recordOffline(bool video, Track track, bool saved) async {
    final key = '${document.device}:${_offlineKey(track.id, video)}';
    final map = settings.portableMedia.putIfAbsent('offline', () => {});
    if (saved) {
      map[key] = {'at': DateTime.now().millisecondsSinceEpoch};
    } else {
      map.remove(key);
    }
    await settings.save();
  }

  final AppSettings settings;
  final SecretVault vault;
  final SecretVault? deploymentVault;
  final String workerVersion;
  final TelegramService? telegram;
  final DeepLApi? deepL;
  String? credentialError;
  bool credentialWorkerUpdateNeeded = false;
  DateTime? _credentialRetryAfter;
  List<Map<String, dynamic>> devices = [];
  String get devicePlatform => Platform.isAndroid ? 'Android' : 'Windows';
  Map<String, String> get _deviceHeaders => {
    'X-Auralis-Platform': devicePlatform,
    'X-Auralis-Device': '$devicePlatform · ${document.device.substring(0, 6)}'
        .replaceAll(' · ', ' '),
  };

  Future<void> refreshDevices() async {
    if (!signedIn) return;
    final active = _account;
    final reply = await accountRequest('/v1/account/devices', method: 'GET');
    if (identical(active, _account) && !_closed) {
      devices = (reply['devices'] as List)
          .whereType<Map<String, dynamic>>()
          .toList();
      _changed();
    }
  }

  Future<void> revokeDevice(String id) async {
    await accountRequest(
      '/v1/account/devices',
      method: 'DELETE',
      data: {'id': id},
    );
    await refreshDevices();
  }

  final VoidCallback onApplied;
  final bool Function() paused;
  HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10);
  String? _url, _key;
  final _workerRoutes = <String, String>{};
  SyncAccount? _account;
  final _profiles = <Map<String, dynamic>>[];
  String _serviceUrl = '';
  String? _localOwner;
  Map<String, dynamic>? _legacy;
  bool accountBusy = false, workerUpdating = false;
  String? workerUpdateProgress;
  String? deploymentError, workerUpdateError;
  String? _verifiedWorkerEndpoint;
  bool get bundledWorkerVerified =>
      _verifiedWorkerEndpoint != null && _verifiedWorkerEndpoint == _url;
  String? _telegramOwner,
      _telegramCode,
      _telegramRequestId,
      _telegramPublishedLink,
      _telegramError;
  String _telegramStatus = 'Connect an Auralis account to include Telegram.';
  bool _telegramPhoneFallback = false,
      _telegramIncluded = true,
      _telegramPolling = false,
      _telegramOperating = false;
  Map<String, dynamic>? _telegramProfile;
  List<Map<String, dynamic>> _telegramRequests = [];
  Timer? _telegramTimer, _telegramDebounce;
  int _telegramEpoch = 0;
  bool _closed = false, syncing = false, _again = false;
  int _generation = 0, revision = 0;
  Timer? _debounce, _poll, _retry;
  WebSocket? _socket;
  int? _connectingLive;
  StreamSubscription<dynamic>? _live;
  Future<void>? _running;
  Future<void> _accountWrites = Future<void>.value();
  String status = 'Connect your devices to sync your library.';
  String? error;
  bool get connected => _url != null;
  String get url => _url ?? '';
  String get syncEndpoint => _routeFor(url);
  String _routeFor(String endpoint) => _workerRoutes[endpoint] ?? endpoint;
  SyncDocument get document => SyncDocument(settings.syncState);
  DateTime? get lastSync {
    final stamp = settings.syncState['lastSync'];
    return stamp is int ? DateTime.fromMillisecondsSinceEpoch(stamp) : null;
  }

  int get pendingChanges => connected ? document.dirty.length : 0;

  bool _canSend(String key) {
    if (key.startsWith('["portable",')) {
      return settings.syncState[PortableData.capability] == true &&
          (!(key.startsWith('["portable","artistMerge",') ||
              key == '["portable","app","autoMix"]') ||
              settings.syncState[PortableData.artistMergeCapability] == true) &&
          (!key.startsWith('["portable","credential",') ||
              _credentialCipher != null);
    }
    if (SyncDocument.isWatchingRecord(key)) {
      return settings.syncState['videoWatchingSupported'] == true;
    }
    return settings.syncState['videoActivitySupported'] == true ||
        !SyncDocument.isVideoRecord(key);
  }

  static String normalize(String value) {
    final uri = Uri.tryParse(value.trim().replaceFirst(RegExp(r'/+$'), ''));
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.hasPort && uri.port != 443)) {
      throw const FormatException(
        'Enter an HTTPS sync service URL without a path.',
      );
    }
    return uri.replace(path: '').toString();
  }

  void _changed() {
    if (!_closed) notifyListeners();
  }

  Future<void> start() async {
    try {
      final saved = await vault.read();
      if (await _loadAccounts(saved)) {
        accountBusy = true;
        _changed();
        try {
          await _recoverOwnerDeployment(onlyIfMissing: true);
        } finally {
          accountBusy = false;
          _changed();
        }
        unawaited(checkWorkerUpdates());
        unawaited(syncTelegramAccount());
        return;
      }
      if (saved['url'] is String && saved['key'] is String) {
        _activate(normalize(saved['url'] as String), saved['key'] as String);
        _legacy = {'url': _url, 'key': _key};
        unawaited(checkWorkerUpdates());
        unawaited(sync());
      }
    } catch (_) {
      error = 'Could not unlock sync settings. Reconnect to retry.';
      _changed();
    }
  }

  Future<void> connect(String endpoint, String key) async {
    endpoint = normalize(endpoint);
    key = key.trim();
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(key)) {
      throw const FormatException(
        'Use the 64-character sync key from your service.',
      );
    }
    // Validate credentials before replacing the current connection or local state.
    await _request(endpoint, key, {'cursor': 0, 'ops': <String, dynamic>{}});
    await vault.write({'url': endpoint, 'key': key});
    _activate(endpoint, key);
    settings.syncState['cursor'] = 0;
    settings.syncState['dirty'] = document.records.keys.toList();
    await settings.save();
    await sync();
  }

  void _activate(String endpoint, String key) {
    _client.close(force: true);
    _client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    _generation++;
    _socket?.close();
    _socket = null;
    unawaited(_live?.cancel());
    _debounce?.cancel();
    _poll?.cancel();
    _retry?.cancel();
    devices = [];
    credentialError = null;
    credentialWorkerUpdateNeeded = false;
    _credentialRetryAfter = null;
    _verifiedWorkerEndpoint = null;
    _url = endpoint;
    _key = key;
    final scope = sha256
        .convert(utf8.encode('$endpoint:${_account?.id ?? key}'))
        .toString();
    if (settings.syncState['scope'] != scope) {
      settings.syncState = {'scope': scope};
    }
    try {
      _capture(settings.toJson());
    } catch (_) {
      // Rebuild damaged local sync metadata from the intact application data.
      settings.syncState = {'scope': scope};
      _capture(settings.toJson());
    }
    if (_credentialCipher != null) {
      settings.syncState['retryCredentials'] = true;
    }
    _pollSync(const Duration(seconds: 5));
    unawaited(_connectLive(_generation));
    status = 'Connected. Syncing…';
    error = null;
    _changed();
  }

  void _capture(Map<String, dynamic> snapshot) {
    if (connected && !_closed) {
      final doc = document;
      doc.capture(snapshot);
      if (doc.state[PortableData.capability] == true) {
        doc.capturePortable(PortableData.capture(settings, snapshot));
      }
    }
  }

  void _pollSync(Duration interval) {
    _poll?.cancel();
    _poll = Timer.periodic(interval, (_) => unawaited(sync()));
  }

  void _schedule() {
    if (!connected ||
        _closed ||
        syncing ||
        accountBusy ||
        _debounce?.isActive == true) {
      return;
    }
    _debounce = Timer(
      const Duration(milliseconds: 150),
      () => unawaited(sync()),
    );
  }

  Future<Map<String, dynamic>> _request(
    String endpoint,
    String key,
    Map<String, dynamic> data,
  ) async {
    final request = await _client
        .postUrl(Uri.parse('${_routeFor(endpoint)}/v1/sync'))
        .timeout(const Duration(seconds: 15));
    request.followRedirects = false;
    request.headers.set('Authorization', 'Bearer $key');
    _deviceHeaders.forEach(request.headers.set);
    request.headers.contentType = ContentType.json;
    request.add(
      utf8.encode(
        jsonEncode({
          ...data,
          PortableData.capability: true,
          PortableData.artistMergeCapability: true,
          'videoActivity': true,
          VideoWatchingStats.key: true,
        }),
      ),
    );
    final response = await request.close().timeout(const Duration(seconds: 15));
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 15))) {
      if (bytes.length + chunk.length > 4 * 1024 * 1024) {
        throw const FormatException('Sync response is too large.');
      }
      bytes.add(chunk);
    }
    if (response.statusCode != HttpStatus.ok) {
      throw _SyncRequestFailure(response.statusCode);
    }
    final result = await decodeJsonBytes(bytes.takeBytes());
    if (result is! Map<String, dynamic> ||
        result['cursor'] is! int ||
        (result['cursor'] as int) < 0 ||
        result['more'] is! bool ||
        result['records'] is! Map<String, dynamic>) {
      throw const FormatException('Invalid sync response.');
    }
    if (result['more'] == true &&
        (result['cursor'] as int) <= (data['cursor'] as int)) {
      throw const FormatException('Sync cursor did not advance.');
    }
    return result;
  }

  Future<void> sync() {
    if (_closed || !connected || paused() || accountBusy) return Future.value();
    if (_running != null) {
      _again = true;
      return _running!;
    }
    _debounce?.cancel();
    final task = _sync(_generation);
    _running = task;
    return task.whenComplete(() {
      _running = null;
      if (_again) {
        _again = false;
        _schedule();
      } else if (!_closed &&
          connected &&
          error == null &&
          document.dirty.any(_canSend)) {
        _schedule();
      }
    });
  }

  Future<bool> _mergeCloudCopy(int generation) async {
    await settings.save();
    final remote = <String, dynamic>{};
    var cursor = 0,
        more = true,
        videoSupported = false,
        watchingSupported = false,
        portableSupported = false,
        artistMergesSupported = false;
    while (more) {
      final page = await _request(_url!, _key!, {
        'cursor': cursor,
        'ops': <String, dynamic>{},
      });
      if (_closed || generation != _generation || paused()) return false;
      remote.addAll(page['records'] as Map<String, dynamic>);
      cursor = page['cursor'] as int;
      more = page['more'] as bool;
      videoSupported = page['videoActivity'] == true;
      watchingSupported = page[VideoWatchingStats.key] == true;
      portableSupported = page[PortableData.capability] == true;
      artistMergesSupported = page[PortableData.artistMergeCapability] == true;
    }
    await _captureCredentials(generation);
    if (_closed || generation != _generation || paused()) return false;
    _capture(settings.toJson());
    final merged = SyncDocument(detached(settings.syncState));
    if (portableSupported) {
      if (telegram != null &&
          !merged.state.containsKey('portableObserved') &&
          !merged.state.containsKey('skipOfflineMigration')) {
        final map = settings.portableMedia.putIfAbsent('offline', () => {});
        for (final video in [true, false]) {
          for (final track in telegram!.offline.tracks(video: video)) {
            map.putIfAbsent(
              '${merged.device}:${_offlineKey(track.id, video)}',
              () => {'at': 0},
            );
          }
        }
      }
      merged.capturePortable(PortableData.capture(settings, settings.toJson()));
    }
    if (merged.state['bootstrap'] == true) merged.reconcileBaseline(remote);
    merged.merge(remote);
    merged.state['cursor'] = cursor;
    merged.state['bootstrap'] = false;
    merged.state['videoActivitySupported'] = videoSupported;
    merged.state[PortableData.artistMergeCapability] = artistMergesSupported;
    merged.state['videoWatchingSupported'] = watchingSupported;
    if (portableSupported) merged.state[PortableData.capability] = true;
    if (!portableSupported) merged.state.remove(PortableData.capability);
    merged.state['dirty'] = merged.dirty.toList();
    await _apply(merged, remote.keys, generation);
    return true;
  }

  Future<void> _publishPlaylistPhotos() async {
    final content = PortableContent(settings);
    final scope = settings.musicPhotoScope;
    for (final name in settings.playlists.keys.toList()) {
      final token = settings.playlistPhotos.photo('music', scope, name);
      if (token == null || content.revision('photo:$token') != null) continue;
      final file = await PlaylistPhotoStore.shared.file(token);
      if (scope != settings.musicPhotoScope) return;
      if (await file.exists() && await file.length() <= 1536 * 1024) {
        await content.write('photo:$token', await file.readAsBytes());
      }
    }
  }

  Future<void> _receivePlaylistPhotos() async {
    final content = PortableContent(settings);
    final scope = settings.musicPhotoScope;
    for (final name in settings.playlists.keys.toList()) {
      final token = settings.playlistPhotos.photo('music', scope, name);
      if (token == null || content.revision('photo:$token') == null) continue;
      final file = await PlaylistPhotoStore.shared.file(token);
      if (scope != settings.musicPhotoScope) return;
      if (await file.exists()) continue;
      final bytes = await content.read('photo:$token');
      if (bytes != null && scope == settings.musicPhotoScope) {
        await PlaylistPhotoStore.shared.install(token, bytes);
      }
    }
  }

  Future<void> _apply(
    SyncDocument merged,
    Iterable<String> changes,
    int generation,
  ) async {
    final snapshot = merged.project(settings.toJson());
    final portable = merged.portable(changes).toList();
    for (final (domain, id, value) in portable) {
      if (domain == 'app' && value is Map) snapshot[id] = value['v'];
    }
    DataBackup.validateSnapshot(snapshot);
    settings.syncState = merged.state;
    settings.applyJson(snapshot);
    final positions = merged.portable(
      merged.records.keys.where(
        (key) => key.startsWith('["portable","positions",'),
      ),
    );
    PortableData.apply(settings, [...portable, ...positions]);
    if (merged.state[PortableData.capability] == true) {
      merged.capturePortable(
        PortableData.capture(settings, snapshot),
        observeOnly: true,
      );
    }
    merged.state['observed'] = detached(settings.toJson());
    if (portable.any(
      (entry) =>
          entry.$1 == 'playlistPhoto' ||
          entry.$1 == 'contentPart' ||
          entry.$1 == 'content' && entry.$2.startsWith('photo:'),
    )) {
      await _receivePlaylistPhotos();
    }
    if (changes.any((key) => key.startsWith('["portable","credential",'))) {
      await _tryApplyCredentials(merged, generation);
    }
    if (_closed || generation != _generation) return;
    await settings.save();
    revision++;
    onApplied();
  }

  Future<void> _sync(int generation) async {
    syncing = true;
    error = null;
    status = 'Syncing your library…';
    _changed();
    try {
      if (document.state['bootstrap'] == true &&
          !await _mergeCloudCopy(generation)) {
        return;
      }
      await _ensureCredentialSync(generation);
      if (_closed || generation != _generation || paused()) return;
      if (document.state['retryCredentials'] == true &&
          _credentialCipher != null) {
        await _captureCredentials(generation);
        if (_closed || generation != _generation) return;
        await _tryApplyCredentials(document, generation);
        if (_closed || generation != _generation || paused()) return;
        await settings.save();
      }
      if (settings.syncState[PortableData.capability] == true &&
          settings.playlistPhotos.toJson().isNotEmpty) {
        await _publishPlaylistPhotos();
      }
      if (_closed || generation != _generation) return;
      var more = true;
      final sentKeys = <String>{};
      while (more && !_closed && generation == _generation && !paused()) {
        await _captureCredentials(generation);
        if (_closed || generation != _generation) return;
        // Persist local edits/outbox before sending them, including offline changes.
        if (document.dirty.isNotEmpty) await settings.save();
        if (_closed || generation != _generation) return;
        final doc = document;
        final sent = <String, dynamic>{};
        var bytes = 0;
        for (final key in doc.dirty.where(
          (key) => _canSend(key) && !sentKeys.contains(key),
        )) {
          final record = doc.records[key] as Map;
          final size = utf8.encode(jsonEncode({key: record})).length;
          if (sent.length >= 100 || bytes + size > 1800000) break;
          sent[key] = Map<String, dynamic>.from(record);
          bytes += size;
        }
        sentKeys.addAll(sent.keys);
        final result = await _request(_url!, _key!, {
          'cursor': doc.state['cursor'],
          'ops': sent,
        });
        if (_closed || generation != _generation || paused()) return;
        if ((result[PortableData.capability] == true &&
                doc.state[PortableData.capability] != true) ||
            (result[PortableData.artistMergeCapability] == true &&
                doc.state[PortableData.artistMergeCapability] != true) ||
            (result['videoActivity'] == true &&
                doc.state['videoActivitySupported'] != true) ||
            (result[VideoWatchingStats.key] == true &&
                doc.state['videoWatchingSupported'] != true)) {
          // Earlier clients advanced past revisions they could not read.
          if (!await _mergeCloudCopy(generation)) return;
          sentKeys.removeAll(sent.keys);
          continue;
        }
        // A healthy idle poll has nothing to merge or publish. Keep the live
        // socket and polling cadence, without reapplying the complete library,
        // rewriting settings, or notifying the UI of a fictitious remote edit.
        if (sent.isEmpty &&
            (result['records'] as Map).isEmpty &&
            result['cursor'] == doc.state['cursor'] &&
            result['more'] != true) {
          break;
        }
        // Capture edits made while HTTP was pending before merging remote fields.
        await _captureCredentials(generation);
        if (_closed || generation != _generation || paused()) return;
        _capture(settings.toJson());
        final merged = SyncDocument(detached(settings.syncState));
        final incoming = result['records'] as Map<String, dynamic>;
        final remaining = merged.dirty;
        for (final e in sent.entries) {
          if (jsonEncode(merged.records[e.key]) == jsonEncode(e.value)) {
            remaining.remove(e.key);
          }
        }
        merged.merge(incoming);
        merged.state['dirty'] = remaining.toList();
        merged.state['cursor'] = result['cursor'];
        final changed = incoming.keys
            .where(
              (key) =>
                  jsonEncode(doc.records[key]) !=
                  jsonEncode(merged.records[key]),
            )
            .toList();
        if (changed.isEmpty) {
          settings.syncState = merged.state;
          await settings.save();
        } else {
          await _apply(merged, changed, generation);
        }
        more =
            result['more'] == true ||
            remaining.any((key) => _canSend(key) && !sentKeys.contains(key));
      }
      status = document.dirty.any((key) => !_canSend(key))
          ? 'Update the sync Worker to share all supported data.'
          : 'Up to date across your devices.';
      if (!_closed && generation == _generation) {
        final last = lastSync;
        final now = DateTime.now();
        if (last == null ||
            now.difference(last) >= const Duration(minutes: 1)) {
          settings.syncState['lastSync'] = now.millisecondsSinceEpoch;
          await settings.save();
        }
      }
    } catch (failure) {
      if (!_closed && generation == _generation) {
        _client.close(force: true);
        _client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
        final message = switch (failure) {
          _SyncRequestFailure() => failure.message,
          FormatException() => 'Auralis could not apply the sync data.',
          FileSystemException() =>
            'Auralis could not save sync changes. Check your device storage.',
          _ => 'Sync is pending. Check your connection and Worker URL.',
        };
        error = '$message Auralis will retry.';
        status = 'Offline changes are saved on this device.';
      }
    } finally {
      syncing = false;
      _changed();
    }
  }

  Future<void> _connectLive(int generation) async {
    if (_closed ||
        generation != _generation ||
        !connected ||
        _connectingLive == generation ||
        _socket?.readyState == WebSocket.open) {
      return;
    }
    _connectingLive = generation;
    var abandoned = false;
    final pending = WebSocket.connect(
      '${syncEndpoint.replaceFirst('https:', 'wss:')}/v1/live',
      headers: {'Authorization': 'Bearer $_key', ..._deviceHeaders},
      customClient: _client,
    );
    unawaited(
      pending.then<void>((socket) {
        if (abandoned || _closed || generation != _generation) {
          unawaited(socket.close());
        }
      }, onError: (Object _) {}),
    );
    try {
      final socket = await pending.timeout(const Duration(seconds: 15));
      if (_closed || generation != _generation) {
        await socket.close();
        return;
      }
      final old = _socket;
      _socket = socket;
      await _live?.cancel();
      unawaited(old?.close());
      if (_closed || generation != _generation) {
        await socket.close();
        return;
      }
      _live = socket.listen(
        (_) => unawaited(sync()),
        onError: (Object _) => _reconnect(generation, socket),
        onDone: () => _reconnect(generation, socket),
        cancelOnError: true,
      );
      _pollSync(const Duration(minutes: 2));
      unawaited(sync());
    } catch (_) {
      abandoned = true;
      _reconnect(generation);
    } finally {
      if (_connectingLive == generation) _connectingLive = null;
    }
  }

  void _reconnect(int generation, [WebSocket? socket]) {
    if (_closed ||
        generation != _generation ||
        (socket != null && !identical(socket, _socket))) {
      return;
    }
    if (_socket != null) {
      _socket = null;
      _pollSync(const Duration(seconds: 5));
    }
    _retry?.cancel();
    _retry = Timer(
      const Duration(seconds: 10),
      () => unawaited(_connectLive(generation)),
    );
  }

  Future<String> connectionDetails() async {
    final generation = _generation;
    final saved = await vault.read();
    if (!connected || generation != _generation) {
      throw StateError('Sync is disconnected.');
    }
    final legacy = saved['format'] == 2 ? saved['legacy'] as Map? : saved;
    if (_account != null || legacy == null) {
      throw StateError('Legacy sync is disconnected.');
    }
    return jsonEncode({'url': legacy['url'], 'key': legacy['key']});
  }

  void resume() {
    unawaited(syncTelegramAccount());
    unawaited(checkWorkerUpdates());
    if (connected) {
      unawaited(sync());
      if (_socket == null) unawaited(_connectLive(_generation));
    }
  }

  Future<void> flush({bool retryCredentials = false}) async {
    if (_closed || !connected || paused()) return;
    final running = _running;
    if (running != null) await running;
    if (retryCredentials) _credentialRetryAfter = null;
    await sync();
  }

  Future<void> close() async {
    if (_closed) return;
    try {
      await flush().timeout(const Duration(seconds: 3));
    } catch (_) {
      /* Durable outbox retries on next launch. */
    }
    _closed = true;
    _telegramTimer?.cancel();
    _telegramDebounce?.cancel();
    deepL?.removeListener(_schedule);
    telegram?.removeListener(_telegramChanged);
    telegram?.offline.onRecord = null;
    telegram?.remoteOfflineRecord = null;
    _generation++;
    _debounce?.cancel();
    _poll?.cancel();
    _retry?.cancel();
    settings.captureSync = null;
    settings.onSaved = null;
    await _live?.cancel();
    unawaited(_socket?.close());
    _client.close(force: true);
    dispose();
  }
}
