import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart';

import '../media_cache.dart';

import 'package:path/path.dart' as p;

import '../models.dart';
import '../offline_media.dart';
import '../release_notes.dart' show currentReleaseVersion;
import '../video_duration.dart';
import '../account_backup.dart';
import '../lyrics.dart';
import '../storage.dart';
import 'td_transport.dart';
import 'embedded_cover.dart';
import 'library_index_cache.dart';
import 'mtproto_proxy.dart';
import 'phone_login.dart';
import 'synced_profile.dart';
import 'video_stream_cache.dart';

typedef _Cover = ({Uint8List bytes, int shortEdge});

class _BrowseChannelCheck {
  bool? matches;
}

class TelegramService extends ChangeNotifier {
  TelegramService(
    this.directory,
    this.vault, {
    TdTransport? transport,
    TdTransport Function()? createTransport,
    this._proxyVault,
    this.applicationApiId = const int.fromEnvironment('TELEGRAM_API_ID'),
    this.applicationApiHash = const String.fromEnvironment('TELEGRAM_API_HASH'),
  }) : _createTransport = createTransport ?? TdTransport.new,
       _transport = transport ?? (createTransport ?? TdTransport.new)();
  final Directory directory;
  final SecretVault vault;
  final SecretVault? _proxyVault;
  Future<MtprotoProxy?>? _proxyPreference;
  String? _proxyStartupError;
  String? get proxyStartupError => _proxyStartupError;
  bool get supportsMtprotoProxy => _proxyVault != null;
  bool get canCheckMtprotoProxy =>
      !_clientClosed &&
      (ready ||
          (state.startsWith('authorizationStateWait') &&
              state != 'authorizationStateWaitTdlibParameters'));
  late final videoStreamCache = VideoStreamCache(
    File(p.join(directory.path, 'video-resume.cache')),
    namespace: () => _secrets['databaseKey']?.toString() ?? '',
  );
  late final offline = OfflineMedia(
    Directory(p.join(directory.path, 'offline')),
  )..addListener(notifyListeners);
  String? _mediaCacheKey;
  MediaCache _mediaCache = MediaCache(null);
  String? _libraryIndexScope;
  LibraryIndexCache? _libraryIndex;

  LibraryIndexCache? get libraryIndex {
    final scope = _secrets['libraryIndexScope'] ?? _secrets['databaseKey'];
    if (scope is! String || scope.isEmpty) return null;
    if (scope != _libraryIndexScope) {
      _libraryIndexScope = scope;
      _libraryIndex = LibraryIndexCache(Directory(p.join(
        directory.path, 'library-index', sha256.convert(utf8.encode(scope)).toString(),
      )));
    }
    return _libraryIndex;
  }

  MediaCache get mediaCache {
    final key = _secrets['databaseKey'];
    final databaseKey = key is String && key.isNotEmpty ? key : null;
    if (databaseKey != _mediaCacheKey) {
      _mediaCacheKey = databaseKey;
      _mediaCache = MediaCache(
        databaseKey == null
            ? null
            : Directory(
                p.join(
                  directory.path,
                  'media-cache',
                  sha256.convert(utf8.encode(databaseKey)).toString(),
                ),
              ),
      );
    }
    return _mediaCache;
  }

  final int applicationApiId;
  final String applicationApiHash;
  bool get hasApplicationCredentials =>
      applicationApiId > 0 &&
      RegExp(r'^[a-fA-F0-9]{32}$').hasMatch(applicationApiHash);
  TdTransport _transport;
  final TdTransport Function() _createTransport;
  bool _clientClosed = false;
  bool _foreground = false, _resumeSavedSession = false;
  int _authorizationRevision = 0;
  Future<void>? _sessionRecovery;
  bool get reconnecting =>
      _resumeSavedSession &&
      !ready &&
      (_sessionRecovery != null || state == 'authorizationStateClosing');
  TdTransport get transport => _transport;

  Future<MtprotoProxy?> readMtprotoProxy() => _proxyPreference ??= () async {
    try {
      final stored = await _proxyVault?.read();
      if (stored == null || stored.isEmpty) return null;
      final proxy = MtprotoProxy.fromStorage(stored);
      if (proxy == null) throw const FormatException('Invalid saved proxy.');
      return proxy;
    } catch (_) {
      throw const FormatException(
        'The saved Telegram proxy could not be read. Select a proxy or use a direct connection.',
      );
    }
  }();

  Future<void> _applyMtprotoProxy(
    TdTransport client,
    MtprotoProxy? proxy,
  ) async {
    final result = await client.request({
      if (proxy == null)
        '@type': 'disableProxy'
      else ...{
        '@type': 'addProxy',
        'proxy': proxy.toTdlib(),
        'enable': true,
        'comment': 'Auralis',
      },
    }, timeout: const Duration(seconds: 8));
    if (result['@type'] != (proxy == null ? 'ok' : 'addedProxy')) {
      throw const FormatException('TDLib could not change the Telegram proxy.');
    }
  }

  Future<void> setMtprotoProxy(MtprotoProxy? proxy) async {
    final store = _proxyVault;
    if (store == null || busy || _disposed) {
      throw const FormatException(
        'Telegram proxy settings are unavailable right now.',
      );
    }
    busy = true;
    notifyListeners();
    try {
      final previous = await readMtprotoProxy().onError<FormatException>(
        (_, _) => null,
      );
      final client = canCheckMtprotoProxy ? transport : null;
      if (client != null) {
        try {
          await _applyMtprotoProxy(client, proxy);
        } catch (_) {
          throw const FormatException(
            'TDLib could not change the Telegram proxy.',
          );
        }
      }
      try {
        await store.write(proxy?.toStorage() ?? {});
      } catch (_) {
        if (client != null && identical(client, transport) && !_clientClosed) {
          try {
            await _applyMtprotoProxy(client, previous);
          } catch (_) {
            const message =
                'The previous route could not be restored. Reconnect Telegram to reapply the saved proxy setting.';
            _proxyStartupError = message;
            throw const FormatException(message);
          }
        }
        throw const FormatException(
          'The Telegram proxy setting could not be saved.',
        );
      }
      _proxyPreference = Future.value(proxy);
      _proxyStartupError = null;
    } finally {
      busy = false;
      if (!_disposed) {
        if (_clientClosed) unawaited(_reopenClosedSession());
        notifyListeners();
      }
    }
  }

  Future<Duration> checkMtprotoProxy(MtprotoProxy proxy) async {
    if (!canCheckMtprotoProxy || busy) {
      throw const FormatException('Start Telegram before checking a proxy.');
    }
    try {
      final result = await transport.request({
        '@type': 'pingProxy',
        'proxy': proxy.toTdlib(),
      }, timeout: const Duration(seconds: 10));
      final seconds = result['seconds'];
      if (result['@type'] == 'seconds' &&
          seconds is num &&
          seconds.isFinite &&
          seconds >= 0 &&
          seconds <= 60) {
        return Duration(milliseconds: (seconds * 1000).round());
      }
    } catch (_) {
      // TDLib errors may include part of the supplied proxy link.
    }
    throw const FormatException(
      'This proxy did not reach Telegram from your network.',
    );
  }

  // Resolve the current client even when the playback proxy keeps this tear-off.
  Future<Json> request(Json json) async {
    final client = transport;
    if (json['@type'] == 'cancelDownloadFile' &&
        _fullFileUsers.containsKey(json['file_id'])) {
      return const {'@type': 'ok'};
    }
    final preloading = json['@type'] == 'downloadFile' && json['priority'] == 2;
    if (preloading ||
        json['@type'] == 'downloadFile' && json['priority'] == 32) {
      // Metadata cleanup or startup migration may still own this disk file.
      await _mediaSweep;
      await _storageCleanup;
      await _audioDeletes[json['file_id']];
      if (preloading &&
          (!ready ||
              !isPreloading(json['file_id'] as int) ||
              _fullFileUsers.containsKey(json['file_id']))) {
        return const {};
      }
    }
    if (!identical(client, transport)) {
      throw StateError('The Telegram session changed.');
    }
    return client.request(json);
  }

  StreamSubscription<Json>? _subscription;
  Json _secrets = {};
  String state = 'disconnected';
  String? error;
  String? authenticationPhoneNumber;
  String? _authenticationQrLink;
  String? get authenticationQrLink => _authenticationQrLink;
  bool get waitingForQrLogin =>
      state == 'authorizationStateWaitOtherDeviceConfirmation';
  bool get canRequestQrLogin =>
      state == 'authorizationStateWaitPhoneNumber' ||
      state == 'authorizationStateWaitCode';
  static final _qrLoginLink = RegExp(
    r'^tg://login\?token=[A-Za-z0-9_-]{1,512}={0,2}$',
  );
  bool busy = false;
  bool credentialRecoveryRequired = false;
  final Map<int, MusicChat> _channels = {};
  final _liveBrowseChannels = <int>{};
  final _channelDiscoveries = <int, Future<void>>{};
  List<({int id, String name})> _chatFolders = const [];
  List<({int id, String name})> get chatFolders => _chatFolders;
  final _channelFolders = <int, Set<int>>{};

  bool isChannelInFolder(int chatId, int folderId) =>
      _channelFolders[chatId]?.contains(folderId) ?? false;

  int? _folderId(Json chatList) => chatList['@type'] == 'chatListFolder'
      ? chatList['chat_folder_id'] as int
      : null;

  void _rememberChannelFolders(Json chat) {
    final id = chat['id'] as int;
    final folders = (chat['chat_lists'] as List? ?? const [])
        .whereType<Json>()
        .map(_folderId)
        .nonNulls
        .toSet();
    if (folders.isEmpty) {
      _channelFolders.remove(id);
    } else {
      _channelFolders[id] = folders;
    }
  }

  void _clearChatFolders() {
    _chatFolders = const [];
    _channelFolders.clear();
    _folderLoads.clear();
    _liveBrowseChannels.clear();
    _channelDiscoveries.clear();
  }

  Future<void> _discoverListedChat(int id, {int? folderId, required bool showInBrowse}) async {
    void include() {
      if (!_channels.containsKey(id)) return;
      final added = showInBrowse && _liveBrowseChannels.add(id);
      final filed = folderId != null &&
          (_channelFolders[id] ??= {}).add(folderId);
      if (added || filed) notifyListeners();
    }

    if (_channels.containsKey(id)) {
      include();
      return;
    }
    final client = transport;
    final job = _channelDiscoveries.putIfAbsent(id, () => () async {
      try {
        await channel(id);
      } catch (_) {
        // A later list update or manual refresh can retry the lookup.
      } finally {
        if (identical(client, transport)) _channelDiscoveries.remove(id);
      }
    }());
    await job;
    if (ready && identical(client, transport)) include();
  }

  final _videoPosts = StreamController<({int chatId, Track video})>.broadcast(
    sync: true,
  );
  Stream<({int chatId, Track video})> get videoPosts => _videoPosts.stream;

  void _publishVideo(Object? message) {
    if (!ready || !_videoPosts.hasListener || message is! Json) return;
    final id = message['chat_id'];
    final channel = _channels[id];
    if (channel == null) return;
    final video = Track.fromVideoMessage(message, channel.title);
    if (video == null) return;
    _videoPosts.add((chatId: channel.id, video: video));
    final key = (channel.id, true);
    if (_browseChannelChecks[key]?.matches != true) {
      _browseChannelChecks[key] = _BrowseChannelCheck()..matches = true;
      browseMediaChanges.value++;
    }
  }

  List<MusicChat> get channels => _channels.values.toList()
    ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
  bool get ready => state == 'authorizationStateReady';
  String connection = 'Offline';
  final Map<int, Future<Uint8List?>> _images = {};
  final _videoThumbnails =
      <int, ({String title, Future<Uint8List?> pending})>{};
  final _videoThumbnailBytes = <int, Uint8List>{};
  int _videoThumbnailByteCount = 0;
  static const _videoThumbnailBudget = 8 * 1024 * 1024;
  final _videoArtworkTracks = <String, Future<Track?>>{};
  int _imageGeneration = 0;
  final _structureChanges = ChangeNotifier();
  Listenable get structureChanges => _structureChanges;
  final _coverChanges = ValueNotifier<({int id, int revision})?>(null);
  ValueListenable<({int id, int revision})?> get coverChanges => _coverChanges;
  bool _disposed = false;

  @override
  void notifyListeners() {
    super.notifyListeners();
    _structureChanges.notifyListeners();
  }
  final Map<int, Future<Uint8List?>> _covers = {};
  final Map<int, Uint8List> _coverBytes = {};
  Uint8List? cachedCover(Track track) =>
      ready ? _coverBytes[track.fileId] : null;
  final Set<int> _coverSuccess = {}, _coverDirty = {};
  final Map<int, int> _coverPending = {};
  int _coverJobs = 0;
  Completer<void>? _coverSlot;
  bool Function(int) isStreaming = (_) => false;
  bool Function(int) isPreloading = (_) => false;
  bool Function() hasActiveStream = () => false;
  Future<void>? _mediaSweep, _storageCleanup;
  final Map<int, int> _metadataUsers = {};
  final Map<int, int> _fullFileUsers = {};
  final Map<int, Future<void>> _audioDeletes = {};

  Future<Json> _optimizeMedia(List<Json> types) => transport.request({
    '@type': 'optimizeStorage',
    'size': 0,
    'ttl': 0,
    'count': 0,
    'immunity_delay': 0,
    'file_types': types,
    'chat_ids': <int>[],
    'exclude_chat_ids': <int>[],
    'return_deleted_file_statistics': false,
    'chat_limit': 0,
  });

  Future<void> _purgeOldMedia() async {
    try {
      await _optimizeMedia(const []);
    } catch (_) {
      // Offline cleanup must not prevent sign-in or streaming. Retry next login.
    }
  }

  bool get mediaCacheInUse => hasActiveStream() || _metadataUsers.isNotEmpty;

  Future<int> playbackCacheBytes({required bool video}) async {
    if (!ready) return 0;
    await _mediaSweep;
    final result = await transport.request({
      '@type': 'getStorageStatistics',
      'chat_limit': 0,
    }, timeout: const Duration(seconds: 5));
    final type = _playbackCacheType(video);
    var bytes = video ? await videoStreamCache.bytes : 0;
    for (final chat
        in (result['by_chat'] as List? ?? const []).whereType<Json>()) {
      for (final item
          in (chat['by_file_type'] as List? ?? const []).whereType<Json>()) {
        if (item['file_type']?['@type'] == type) bytes += item['size'] as int;
      }
    }
    return bytes;
  }

  String _playbackCacheType(bool video) =>
      video ? 'fileTypeVideo' : 'fileTypeAudio';

  Future<void> clearPlaybackCache({required bool video}) async {
    final client = transport;
    await _mediaSweep;
    while (_storageCleanup != null) {
      await _storageCleanup;
    }
    if (!ready || !identical(client, transport) || mediaCacheInUse) {
      throw StateError(
        'Playback cache in use or the Telegram session changed.',
      );
    }
    await (_storageCleanup = () async {
      if (video) await videoStreamCache.clear();
      await _optimizeMedia([
        {'@type': _playbackCacheType(video)},
      ]);
    }().whenComplete(() => _storageCleanup = null));
  }

  Future<void> cancelVideoPreload(int fileId) async {
    if (!ready ||
        !isPreloading(fileId) ||
        isStreaming(fileId) ||
        _metadataUsers.containsKey(fileId) ||
        _fullFileUsers.containsKey(fileId)) {
      return;
    }
    await transport.request({
      '@type': 'cancelDownloadFile',
      'file_id': fileId,
      'only_if_pending': false,
    });
  }

  /// Releases a temporary Telegram file after its last playback or metadata read.
  Future<void> releaseAudio(int fileId) async {
    bool inUse() =>
        isStreaming(fileId) ||
        isPreloading(fileId) ||
        _metadataUsers.containsKey(fileId);
    if (!ready || inUse()) {
      return;
    }
    if (_audioDeletes[fileId] case final pending?) return pending;
    final client = transport;
    final cleanup = () async {
      try {
        await client.request({
          '@type': 'cancelDownloadFile',
          'file_id': fileId,
          'only_if_pending': false,
        });
      } catch (_) {
        /* The download may already have ended. Still try to delete its copy. */
      }
      if (inUse()) return;
      try {
        await client.request({'@type': 'deleteFile', 'file_id': fileId});
      } catch (_) {
        /* A reconnect will sweep any leftover media files. */
      }
    }();
    _audioDeletes[fileId] = cleanup;
    try {
      await cleanup;
    } finally {
      if (identical(_audioDeletes[fileId], cleanup)) {
        _audioDeletes.remove(fileId);
      }
    }
  }

  Future<T?> _withTemporaryFile<T>(
    int fileId,
    int generation,
    Future<T?> Function() read, {
    bool Function()? isCurrent,
  }) async {
    final client = transport;
    _metadataUsers.update(fileId, (count) => count + 1, ifAbsent: () => 1);
    try {
      await _mediaSweep;
      await _storageCleanup;
      await _audioDeletes[fileId];
      if (!ready || !(isCurrent?.call() ?? generation == _imageGeneration)) {
        return null;
      }
      return await read();
    } finally {
      final remaining = _metadataUsers[fileId]! - 1;
      if (remaining == 0) {
        _metadataUsers.remove(fileId);
      } else {
        _metadataUsers[fileId] = remaining;
      }
      if (identical(client, transport)) {
        await releaseAudio(fileId);
      }
    }
  }

  void clearImageCache() {
    clearMusicArtworkMemory();
    _videoArtworkTracks.clear();
    _videoThumbnails.clear();
    _videoThumbnailBytes.clear();
    _videoThumbnailByteCount = 0;
  }

  void clearMusicArtworkMemory() {
    ++_imageGeneration;
    _wakeCoverJobs();
    _images.clear();
    _covers.clear();
    _coverBytes.clear();
    _coverSuccess.clear();
    _coverDirty.clear();
  }

  void _wakeCoverJobs() {
    _coverSlot?.complete();
    _coverSlot = null;
  }

  static const _minimumCoverEdge = 64;

  Future<_Cover?> _inspectCover(
    Uint8List bytes, {
    bool allowTiny = false,
  }) async {
    if (!isCoverImage(bytes)) return null;
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      try {
        final descriptor = await ui.ImageDescriptor.encoded(buffer);
        try {
          final shortEdge = min(descriptor.width, descriptor.height);
          // Older caches can contain Telegram's tiny minithumbnail in `art`.
          if (shortEdge < (allowTiny ? 1 : _minimumCoverEdge) ||
              descriptor.width * descriptor.height > 16777216) {
            return null;
          }
          final codec = await descriptor.instantiateCodec(
            targetWidth: min(96, descriptor.width),
          );
          try {
            final frame = await codec.getNextFrame();
            frame.image.dispose();
            return (bytes: bytes, shortEdge: shortEdge);
          } finally {
            codec.dispose();
          }
        } finally {
          descriptor.dispose();
        }
      } finally {
        buffer.dispose();
      }
    } catch (_) {
      return null;
    }
  }

  bool _sharpEnough(Track track, _Cover cover) =>
      cover.shortEdge >= (track.coverFileId == null ? 256 : 384);

  Future<({_Cover cover, bool checked})?> _savedCover(
    Track track,
    MediaCache disk,
  ) async {
    final bytes = await disk.read(track, 'art', maxCoverBytes);
    final cover = bytes == null ? null : await _inspectCover(bytes);
    if (cover == null) return null;
    final checked =
        _sharpEnough(track, cover) ||
        (track.size <= 0 && track.coverFileId == null) ||
        listEquals(
          await disk.read(track, 'art-checked', 32),
          sha256.convert(cover.bytes).bytes,
        );
    return (cover: cover, checked: checked);
  }

  Future<bool> hasCachedCover(Track track) async {
    if (!ready) return false;
    final disk = mediaCache, generation = _imageGeneration;
    final bytes = await disk.read(track, 'art', maxCoverBytes);
    final cover = bytes == null ? null : await _inspectCover(bytes);
    return ready &&
        generation == _imageGeneration &&
        mediaCache.directory?.path == disk.directory?.path &&
        cover != null;
  }

  void _notifyCover(int id, int generation) {
    scheduleMicrotask(() {
      if (_disposed || !ready || generation != _imageGeneration) return;
      _coverChanges.value = (
        id: id,
        revision: (_coverChanges.value?.revision ?? 0) + 1,
      );
      super.notifyListeners();
    });
  }

  Future<Uint8List?> savedCover(
    Track track, {
    required bool Function() active,
  }) async => (await _warmSavedCover(track, active))?.bytes;

  Future<({Uint8List bytes, bool checked})?> _warmSavedCover(
    Track track,
    bool Function() active,
  ) async {
    final id = track.fileId;
    if (!ready || !active() || id == null) return null;
    final disk = mediaCache, generation = _imageGeneration;
    final saved = await _savedCover(track, disk);
    if (saved == null ||
        !ready ||
        !active() ||
        generation != _imageGeneration ||
        mediaCache.directory?.path != disk.directory?.path) {
      return null;
    }

    // A visible request may already be upgrading this disk entry.
    final previous = _coverBytes[id];
    final bytes = listEquals(previous, saved.cover.bytes)
        ? previous!
        : saved.cover.bytes;
    final pending = _coverPending[id] == generation;
    if (!_coverSuccess.contains(id)) {
      if (!pending) {
        _covers.remove(id);
        if (saved.checked) {
          _trimCovers();
          _covers[id] = Future.value(bytes);
          _coverSuccess.add(id);
          _coverDirty.remove(id);
        }
      }
      if (_covers.containsKey(id) && previous == null) {
        _coverBytes[id] = bytes;
        _notifyCover(id, generation);
      }
    }
    return (bytes: bytes, checked: saved.checked);
  }

  Future<Uint8List?> cacheCover(
    Track track, {
    required bool Function() active,
  }) async {
    if (!ready || !active()) return null;
    final disk = mediaCache, generation = _imageGeneration;
    bool current() =>
        ready &&
        active() &&
        generation == _imageGeneration &&
        mediaCache.directory?.path == disk.directory?.path;
    final saved = await _warmSavedCover(track, active);
    if (!current()) return null;
    if (saved?.checked ?? false) return saved!.bytes;
    if (track.fileId case final id?) {
      if (!_coverSuccess.contains(id) && _coverPending[id] != generation) {
        _covers.remove(id);
        // A visible row may have cached a transient thumbnail failure before
        // the explicit refresh reached this track.
        if (track.coverFileId case final thumbnail?) {
          final request = _images[thumbnail];
          if (request != null) {
            final bytes = await request;
            if (bytes == null &&
                current() &&
                identical(_images[thumbnail], request)) {
              _images.remove(thumbnail);
            }
          }
        }
      }
    }
    final bytes = await cover(track);
    // Aliases of one Telegram file need their own key, but never rewrite saved art.
    if (current() &&
        bytes != null &&
        !listEquals(await disk.read(track, 'art', maxCoverBytes), bytes) &&
        current()) {
      await disk.write(track, 'art', bytes);
    }
    return current() ? bytes : null;
  }

  void _trimCovers() {
    if (_covers.length >= 64) {
      final first = _covers.keys.first;
      _covers.remove(first);
      _coverBytes.remove(first);
      _coverSuccess.remove(first);
      _coverDirty.remove(first);
    }
  }

  Future<Uint8List?> cover(Track track) {
    final id = track.fileId;
    if (!ready || id == null) return Future.value(null);
    if (_covers[id] case final cached?) return cached;
    _trimCovers();
    final generation = _imageGeneration;
    _coverPending[id] = generation;
    return _covers[id] = _loadCover(track, generation);
  }

  Future<Uint8List?> _loadCover(Track track, int generation) async {
    final id = track.fileId!;
    _Cover? result;
    var checked = false;
    var metadataJob = false;
    bool active() => ready && generation == _imageGeneration;
    final disk = mediaCache;

    void showWhileLoading(_Cover cover) {
      if (active() && _covers.containsKey(id) && _coverBytes[id] == null) {
        _coverBytes[id] = cover.bytes;
        _notifyCover(id, generation);
      }
    }

    try {
      final saved = await _savedCover(track, disk);
      if (!active()) return null;
      result = saved?.cover;
      if (result != null) {
        checked = saved!.checked;
        if (checked) return result.bytes;
        showWhileLoading(result);
      }
      // Saved covers can display immediately while quality checks share
      // the same bounded Telegram metadata workers.
      while (_coverJobs >= 2 && active()) {
        await (_coverSlot ??= Completer<void>()).future;
      }
      if (!active()) return null;
      ++_coverJobs;
      metadataJob = true;

      Future<_Cover?> thumbnail() async {
        final fileId = track.coverFileId;
        if (fileId == null) return null;
        try {
          final bytes = await image(fileId);
          if (bytes == null || !active()) return null;
          return await _inspectCover(bytes, allowTiny: true);
        } catch (_) {
          return null;
        }
      }

      final thumb = await thumbnail();
      if (thumb != null &&
          thumb.shortEdge >= _minimumCoverEdge &&
          (result == null || thumb.shortEdge > result.shortEdge)) {
        result = thumb;
        showWhileLoading(thumb);
      }
      var embeddedChecked = track.size <= 0;
      if (track.size > 0 &&
          active() &&
          (result == null || !_sharpEnough(track, result))) {
        try {
          var complete = true;
          final bytes = await _withTemporaryFile(id, generation, () {
            final source = _metadataSource(id, generation);
            return readEmbeddedCover((offset, count) async {
              try {
                final bytes = await source(offset, count);
                if (bytes == null) complete = false;
                return bytes;
              } catch (_) {
                complete = false;
                rethrow;
              }
            }, track.size);
          });
          embeddedChecked = complete;
          final embedded = bytes == null ? null : await _inspectCover(bytes);
          if (embedded != null &&
              (result == null || embedded.shortEdge > result.shortEdge)) {
            result = embedded;
          }
        } catch (_) {
          // Keep the usable thumbnail if Telegram cannot read the audio tag.
        }
      }
      if (!active()) return null;
      if (result != null) {
        checked =
            _sharpEnough(track, result) ||
            (embeddedChecked && (track.coverFileId == null || thumb != null));
        if (!identical(result.bytes, saved?.cover.bytes)) {
          await disk.write(track, 'art', result.bytes);
        }
        if (active() && checked && !_sharpEnough(track, result)) {
          await disk.write(
            track,
            'art-checked',
            sha256.convert(result.bytes).bytes,
          );
        }
      }
      return active() ? result?.bytes : null;
    } catch (_) {
      return active() ? result?.bytes : null;
    } finally {
      if (metadataJob) {
        --_coverJobs;
        _wakeCoverJobs();
      }
      if (_coverPending[id] == generation) _coverPending.remove(id);
      if (active()) {
        if (result != null && _covers.containsKey(id)) {
          _coverBytes[id] = result.bytes;
          if (checked) _coverSuccess.add(id);
        }
        if (_coverDirty.remove(id) && !checked && isStreaming(id)) {
          _covers.remove(id);
        }
        _notifyCover(id, generation);
      }
    }
  }

  CoverRange _metadataSource(
    int id,
    int generation, {
    bool Function()? isCurrent,
  }) {
    bool active() =>
        ready && (isCurrent?.call() ?? generation == _imageGeneration);
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    Future<Json> metadataRequest(Json request) {
      final remaining = deadline.difference(DateTime.now());
      if (!active() || remaining <= Duration.zero) {
        throw TimeoutException('Metadata timed out');
      }
      return transport.request(
        request,
        timeout: remaining > const Duration(seconds: 12)
            ? const Duration(seconds: 12)
            : remaining,
      );
    }

    return (offset, count) async {
      if (!active()) return null;
      var prefix = await metadataRequest({
        '@type': 'getFileDownloadedPrefixSize',
        'file_id': id,
        'offset': offset,
      });
      if (!active()) return null;
      if ((prefix['size'] as num? ?? 0) < count) {
        // TDLib has one download offset per file; never move a playing stream.
        if (isStreaming(id) ||
            isPreloading(id) ||
            _fullFileUsers.containsKey(id)) {
          return null;
        }
        await metadataRequest({
          '@type': 'downloadFile',
          'file_id': id,
          'priority': 1,
          'offset': offset,
          'limit': count,
          'synchronous': true,
        });
        if (!active()) return null;
        prefix = await metadataRequest({
          '@type': 'getFileDownloadedPrefixSize',
          'file_id': id,
          'offset': offset,
        });
        if ((prefix['size'] as num? ?? 0) < count) return null;
      }
      final bytes = BytesBuilder(copy: false);
      while (bytes.length < count && active()) {
        final length = min(128 * 1024, count - bytes.length);
        final part = await metadataRequest({
          '@type': 'readFilePart',
          'file_id': id,
          'offset': offset + bytes.length,
          'count': length,
        });
        final data = base64Decode(part['data'] as String);
        if (data.length != length) return null;
        bytes.add(data);
      }
      return active() ? bytes.takeBytes() : null;
    };
  }

  Future<Duration?> readVideoRuntime(Track video) async {
    final id = video.fileId, generation = _imageGeneration;
    if (video.duration > Duration.zero) return video.duration;
    if (!ready || id == null || video.size <= 0) return null;
    final client = transport;
    bool current() => ready && identical(client, transport);
    try {
      return await _withTemporaryFile(
        id,
        generation,
        () => readVideoDuration(
          _metadataSource(id, generation, isCurrent: current),
          video.size,
        ),
        isCurrent: current,
      );
    } catch (_) {
      return null;
    }
  }

  Future<Lyrics?> embeddedLyrics(Track track) async {
    final id = track.fileId, generation = _imageGeneration;
    if (!ready || id == null || track.size <= 0) return null;
    try {
      final text = await _withTemporaryFile(
        id,
        generation,
        () => readEmbeddedLyrics(_metadataSource(id, generation), track.size),
      );
      if (text == null || !ready || generation != _imageGeneration) return null;
      final lyrics = Lyrics.parse(text, embedded: true);
      return lyrics.plain.isEmpty && lyrics.lines.isEmpty ? null : lyrics;
    } catch (_) {
      return null;
    }
  }

  File? _completeMedia(Json file, int size) {
    final local = file['local'] as Json?;
    final path = local?['path'];
    if (local?['is_downloading_completed'] != true ||
        path is! String ||
        path.isEmpty) {
      return null;
    }
    final song = File(path);
    return song.existsSync() && (size <= 0 || song.lengthSync() == size)
        ? song
        : null;
  }

  // TDLib shares one download offset per file. Reserve it for a full download
  // so artwork, lyrics reads, and preload cleanup can't interrupt that transfer.
  Future<T> _withFullFile<T>(int id, Future<T> Function() read) async {
    _fullFileUsers.update(id, (count) => count + 1, ifAbsent: () => 1);
    try {
      return await read();
    } finally {
      if (_fullFileUsers[id] == 1) {
        _fullFileUsers.remove(id);
      } else {
        _fullFileUsers[id] = _fullFileUsers[id]! - 1;
      }
    }
  }

  Future<void> saveOffline(
    Track track, {required bool video, bool recordSelection = true}
  ) async {
    final client = transport;
    bool current() => ready && identical(client, transport);
    if (!current()) throw StateError('Connect Telegram to save this media.');
    final resolved = video && track.fileId == null
        ? await restoreVideo(track)
        : track;
    final id = resolved?.fileId;
    if (resolved == null || id == null || !current()) {
      throw StateError('Telegram could not find this media.');
    }
    await offline.save(
      resolved,
      video: video,
      recordSelection: recordSelection,
      download: (copy, reportProgress) async {
        final saved = await _withTemporaryFile(
          id,
          _imageGeneration,
          () => _withFullFile(id, () async {
            final file = await _downloadOfflineFile(
              client,
              id,
              resolved.size,
              current,
              reportProgress,
            );
            if (!current()) return false;
            await copy(file);
            return true;
          }),
          isCurrent: current,
        );
        if (saved != true) {
          throw StateError('Connect Telegram to finish saving this media.');
        }
      },
    );
  }

  Future<File> _downloadOfflineFile(
    TdTransport client,
    int id,
    int size,
    bool Function() current,
    ValueChanged<double?> reportProgress,
  ) async {
    var streaming = false;
    var requested = false;
    var downloaded = -1;
    var deadline = DateTime.now().add(const Duration(minutes: 2));
    while (current()) {
      final file = await client.request({'@type': 'getFile', 'file_id': id});
      if (!current()) break;
      if (_completeMedia(file, size) case final complete?) {
        reportProgress(.99);
        return complete;
      }
      final local = file['local'] as Json?;
      final bytes = local?['downloaded_size'] as int? ?? 0;
      final total = size > 0 ? size : file['size'] as int? ?? 0;
      final expected = total > 0 ? total : file['expected_size'] as int? ?? 0;
      reportProgress(
        bytes > 0 && expected > 0 ? (bytes / expected).clamp(0.0, .99) : null,
      );
      if (isStreaming(id)) {
        // TDLib has one download offset per file. Let playback own it first.
        streaming = true;
      } else if (!requested || streaming) {
        requested = true;
        streaming = false;
        await client.request({
          '@type': 'downloadFile',
          'file_id': id,
          'priority': 8,
          'offset': 0,
          'limit': 0,
          'synchronous': false,
        });
      } else if (DateTime.now().isAfter(deadline)) {
        throw StateError('The download stalled. Check Telegram and try again.');
      }
      if (streaming || bytes != downloaded) {
        downloaded = bytes;
        deadline = DateTime.now().add(const Duration(minutes: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 750));
    }
    throw StateError('Connect Telegram to finish saving this media.');
  }

  Future<File> songWithLyrics(
    Track track,
    Lyrics lyrics,
    Directory output, {
    String? name,
    String? title,
    String? artist,
    Future<File> Function(Future<File> Function())? withPlaybackReleased,
  }) async {
    final id = track.fileId, generation = _imageGeneration;
    if (!ready || id == null || lyrics.instrumental) {
      throw StateError(
        'This song must be available in Telegram and have lyrics.',
      );
    }
    final client = transport;
    bool current() =>
        ready && identical(client, transport) && generation == _imageGeneration;
    final safeName = (name ?? track.title)
        .replaceAll(RegExp(r'[\x00-\x1f<>:"/\\|?*]'), '_')
        .trim()
        .replaceFirst(RegExp(r'[. ]+$'), '');
    final filename = StringBuffer();
    var bytes = 0;
    for (final rune in safeName.runes.take(96)) {
      final character = String.fromCharCode(rune);
      bytes += utf8.encode(character).length;
      if (bytes > 240) break;
      filename.write(character);
    }
    var shortened = filename.toString().replaceFirst(RegExp(r'[. ]+$'), '');
    if (RegExp(
      r'^(?:CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(?:\.|$)',
      caseSensitive: false,
    ).hasMatch(shortened)) {
      shortened = '_$shortened';
    }
    Future<File> write(File source) async => File(
      await writeEmbeddedLyrics(
        source,
        output,
        lyrics.cleanSyncedTranslations().editedTagText,
        name: shortened.isEmpty ? 'Auralis song' : shortened,
        title: title,
        artist: artist,
      ),
    );
    final result = await _withTemporaryFile(id, generation, () async {
      final cached = _completeMedia(
        await client.request({'@type': 'getFile', 'file_id': id}),
        track.size,
      );
      if (!current()) return null;
      if (cached != null) return write(cached);

      Future<File> downloadAndWrite() => _withFullFile(id, () async {
        if (!current()) throw StateError('The Telegram account changed.');
        if (isStreaming(id)) {
          throw StateError('Stop the current song download and try again.');
        }
        final downloaded = await client.request({
          '@type': 'downloadFile',
          'file_id': id,
          'priority': 16,
          'offset': 0,
          'limit': 0,
          'synchronous': true,
        }, timeout: const Duration(minutes: 5));
        final source = _completeMedia(downloaded, track.size);
        if (source == null || !current()) {
          throw StateError(
            'The complete song is unavailable. Check Telegram and try again.',
          );
        }
        return write(source);
      });

      return withPlaybackReleased == null
          ? downloadAndWrite()
          : withPlaybackReleased(downloadAndWrite);
    }, isCurrent: current);
    if (result == null || !current()) {
      throw StateError(
        'The complete song is unavailable. Check Telegram and try again.',
      );
    }
    return result;
  }

  Future<({Json message, String? fileName})> editableSong(Track track) async {
    final parts = track.id.split(':').map(int.tryParse).toList();
    if (!ready || parts.length != 2 || parts.any((part) => part == null)) {
      throw StateError('The Telegram post is unavailable.');
    }
    final ids = {'chat_id': parts[0], 'message_id': parts[1]};
    final client = transport;
    final properties = await client.request({
      '@type': 'getMessageProperties',
      ...ids,
    });
    if (!ready || !identical(client, transport)) {
      throw StateError('The Telegram account changed.');
    }
    if (properties['can_edit_media'] != true) {
      throw StateError(
        'Telegram does not allow editing the audio in this post.',
      );
    }
    final message = await client.request({'@type': 'getMessage', ...ids});
    if (!ready || !identical(client, transport)) {
      throw StateError('The Telegram account changed.');
    }
    final content = message['content'] as Json?;
    final type = content?['@type'];
    final audio = type == 'messageAudio' ? 'audio' : 'document';
    final filename = content?[audio]?['file_name'];
    if ((type != 'messageAudio' && type != 'messageDocument') ||
        Track.fromMessage(message, track.source)?.fileId != track.fileId) {
      throw StateError(
        'The Telegram post changed. Refresh the Library and try again.',
      );
    }
    return (
      message: message,
      fileName: filename is String
          ? p.basenameWithoutExtension(filename)
          : null,
    );
  }

  Future<Track> replaceSongMedia(
    Track track,
    File audio, {
    String? title,
    String? artist,
  }) async {
    final client = transport;
    final path = p.normalize(audio.absolute.path);
    if (await File(path).length() == 0) {
      throw StateError(
        'The prepared song file is empty. Try preparing it again.',
      );
    }
    if (!ready || !identical(client, transport)) {
      throw StateError('The Telegram account changed.');
    }
    final original = (await editableSong(track)).message;
    if (!ready || !identical(client, transport)) {
      throw StateError('The Telegram account changed.');
    }
    final content = original['content'] as Json;
    final local = {'@type': 'inputFileLocal', 'path': path};
    final input = content['@type'] == 'messageAudio'
        ? {
            '@type': 'inputMessageAudio',
            'audio': {
              '@type': 'inputAudio',
              'audio': local,
              'duration':
                  content['audio']?['duration'] ?? track.duration.inSeconds,
              'title': title ?? content['audio']?['title'] ?? '',
              'performer': artist ?? content['audio']?['performer'] ?? '',
            },
          }
        : {
            '@type': 'inputMessageDocument',
            'document': {
              '@type': 'inputDocument',
              'document': local,
              'disable_content_type_detection': true,
            },
          };
    final changed = await client.request({
      '@type': 'editMessageMedia',
      'chat_id': original['chat_id'],
      'message_id': original['id'],
      'input_message_content': {...input, 'caption': content['caption']},
    }, timeout: const Duration(minutes: 10));
    if (!ready || !identical(client, transport)) {
      throw StateError('The Telegram account changed.');
    }
    final result = Track.fromMessage(changed, track.source);
    if (result == null) {
      throw StateError(
        'Telegram accepted the change. Refresh the Library to see the updated post.',
      );
    }
    return result;
  }

  Future<Uint8List?> image(int fileId) {
    if (!ready) return Future.value(null);
    if (_images[fileId] case final cached?) return cached;
    if (_images.length >= 128) _images.remove(_images.keys.first);
    final generation = _imageGeneration;
    return _images[fileId] = _downloadImage(
      fileId,
      () => ready && generation == _imageGeneration,
    );
  }

  Future<Uint8List?> videoThumbnail(int fileId, String title) {
    if (!ready) return Future.value(null);
    if (_videoThumbnails[fileId] case final cached?) return cached.pending;
    if (_videoThumbnails.length >= 128) {
      discardVideoThumbnail(_videoThumbnails.keys.first);
    }
    late final Future<Uint8List?> pending;
    bool current() => ready && _videoThumbnails[fileId]?.pending == pending;
    pending = _downloadImage(fileId, current).then((bytes) {
      if (current()) {
        if (bytes == null) {
          _videoThumbnails.remove(fileId);
        } else {
          while (_videoThumbnailBytes.isNotEmpty &&
              _videoThumbnailByteCount + bytes.length > _videoThumbnailBudget) {
            discardVideoThumbnail(_videoThumbnailBytes.keys.first);
          }
          if (bytes.length > _videoThumbnailBudget) {
            _videoThumbnails.remove(fileId);
            return bytes;
          }
          _videoThumbnailBytes[fileId] = bytes;
          _videoThumbnailByteCount += bytes.length;
        }
      }
      return bytes;
    });
    _videoThumbnails[fileId] = (title: title, pending: pending);
    return pending;
  }

  Uint8List? cachedVideoThumbnail(int? fileId) => _videoThumbnailBytes[fileId];

  Iterable<({int id, String title, Uint8List bytes})>
  get cachedVideoThumbnails sync* {
    for (final entry in _videoThumbnailBytes.entries) {
      yield (
        id: entry.key,
        title: _videoThumbnails[entry.key]!.title,
        bytes: entry.value,
      );
    }
  }

  void discardVideoThumbnail(int fileId) {
    _videoThumbnails.remove(fileId);
    _videoThumbnailByteCount -=
        _videoThumbnailBytes.remove(fileId)?.length ?? 0;
  }

  void trimVideoThumbnailMemory() {
    for (final id in _videoThumbnailBytes.keys.toList()) {
      discardVideoThumbnail(id);
    }
  }

  Future<Uint8List?> _downloadImage(int fileId, bool Function() current) async {
    try {
      final bytes = await _withTemporaryFile(
        fileId,
        _imageGeneration,
        () async {
          final result = await transport.request({
            '@type': 'downloadFile',
            'file_id': fileId,
            'priority': 1,
            'offset': 0,
            'limit': 0,
            'synchronous': true,
          }, timeout: const Duration(seconds: 20));
          final local = result['local'] as Json?;
          final path = local?['path'];
          if (local?['is_downloading_completed'] != true ||
              path is! String ||
              path.isEmpty ||
              !current()) {
            return null;
          }
          final file = File(path);
          if (await file.length() > maxCoverBytes) return null;
          return file.readAsBytes();
        },
        isCurrent: current,
      );
      return current() ? bytes : null;
    } catch (_) {
      // Artwork failure must not interrupt playback or channel selection.
      return null;
    }
  }

  void onAppBackgrounded() => _foreground = false;

  Future<void> onAppResumed() async {
    _foreground = true;
    if (!_resumeSavedSession || busy) return;
    if (!_clientClosed) {
      final client = transport;
      final revision = _authorizationRevision;
      try {
        // This reads TDLib's local state even while the network is offline.
        final auth = await client.request({
          '@type': 'getAuthorizationState',
        }, timeout: const Duration(seconds: 3));
        if (_foreground &&
            _resumeSavedSession &&
            !busy &&
            identical(client, transport) &&
            revision == _authorizationRevision &&
            auth['@type'] != state) {
          await _onAuthorization(auth);
        }
      } on TimeoutException {
        // An idle receiver may still be waking up. Its updates remain active.
      } on StateError {
        // A close or account operation may have raced the resume check.
      } on TdException {
        // Keep the session until TDLib reports an authorization change.
      }
    }
    await _reopenClosedSession();
  }

  Future<void> _reopenClosedSession() async {
    if (_sessionRecovery case final pending?) return pending;
    if (!_foreground ||
        !_resumeSavedSession ||
        !_clientClosed ||
        busy ||
        credentialRecoveryRequired) {
      return;
    }
    // Let the close update finish clearing transient state before reopening.
    await (_sessionRecovery =
        Future<void>.microtask(() async {
          if (_foreground && _resumeSavedSession && _clientClosed && !busy) {
            await action(_connectClient);
          }
        }).whenComplete(() {
          _sessionRecovery = null;
          notifyListeners();
        }));
  }

  SyncedTelegramProfile? _suggestedProfile;
  SyncedTelegramProfile? get suggestedProfile => _suggestedProfile;

  void suggestSyncProfile(SyncedTelegramProfile? value) {
    if (jsonEncode(_suggestedProfile?.toJson()) == jsonEncode(value?.toJson())) return;
    _suggestedProfile = value;
    notifyListeners();
  }

  SyncedTelegramProfile? _lastSyncProfile;
  int? _lastSyncProfileAuthorization;

  Future<SyncedTelegramProfile?> readSyncProfile() async {
    if (!ready || busy) return null;
    final revision = _authorizationRevision;
    if (_lastSyncProfileAuthorization == revision) return _lastSyncProfile;
    final client = transport;
    final identity = await client.request({'@type': 'getMe'}, timeout: const Duration(seconds: 4));
    if (!ready || !identical(client, transport) || revision != _authorizationRevision) return null;
    final profile = SyncedTelegramProfile.fromJson({
      'userId': identity['id'],
      'phone': identity['phone_number'],
      'apiId': _secrets['apiId'],
      'apiHash': _secrets['apiHash'],
    });
    _lastSyncProfileAuthorization = revision;
    return _lastSyncProfile = profile;
  }

  Future<void> start({
    int? apiId,
    String? apiHash,
    bool preferSavedIdentity = false,
    bool restoreOnly = false,
  }) async {
    await action(() async {
      if (state != 'disconnected') {
        throw StateError('Finish signing out before connecting again.');
      }
      _resumeSavedSession = false;
      try {
        _secrets = await vault.read();
        credentialRecoveryRequired = false;
      } catch (_) {
        credentialRecoveryRequired = true;
        throw const FormatException(
          'Saved Telegram credentials cannot be unlocked on this device. Restore a password-protected account backup to recover your sign-in, or choose Sign in again to create a new local session.',
        );
      }
      final savedKey = _secrets['databaseKey'];
      final hadSavedSession =
          _secrets['apiId'] is int &&
          _secrets['apiHash'] is String &&
          savedKey is String &&
          savedKey.isNotEmpty;
      if (restoreOnly && !hadSavedSession) return;
      if (preferSavedIdentity &&
          _secrets['apiId'] is int &&
          _secrets['apiHash'] is String) {
        apiId = null;
        apiHash = null;
      }
      // Retain the application identity of existing/restored sessions. Use the
      // build identity only for a fresh sign-in with no saved API details.
      if (apiId == null &&
          apiHash == null &&
          !_secrets.containsKey('apiId') &&
          !_secrets.containsKey('apiHash') &&
          hasApplicationCredentials) {
        _secrets['apiId'] = applicationApiId;
        _secrets['apiHash'] = applicationApiHash;
      }
      if (apiId == null &&
          apiHash == null &&
          !_secrets.containsKey('apiId') &&
          !_secrets.containsKey('apiHash')) {
        state = 'disconnected';
        return;
      }
      if (apiId != null) _secrets['apiId'] = apiId;
      if (apiHash != null) _secrets['apiHash'] = apiHash;
      if ((_secrets['apiId'] as int? ?? 0) <= 0 ||
          !RegExp(r'^[a-fA-F0-9]{32}$')
              .hasMatch(_secrets['apiHash'] as String? ?? '')) {
        throw const FormatException(
          'Enter your Telegram API ID and 32-character API hash from my.telegram.org.',
        );
      }
      _secrets.putIfAbsent('databaseKey', SecretVault.newDatabaseKey);
      await vault.write(_secrets);
      _resumeSavedSession = hadSavedSession;
      await _connectClient();
    });
  }

  Future<void> _connectClient() async {
    await directory.create(recursive: true);
    await _subscription?.cancel();
    if (_clientClosed) {
      await _transport.close();
      _transport = _createTransport();
      _clientClosed = false;
      _parametersRequest = null;
    }
    _subscription = transport.updates.listen(_onUpdate);
    final native = switch (Platform.operatingSystem) {
      'android' => 'libtdjson.so',
      'macos' => p.join(
        p.dirname(p.dirname(Platform.resolvedExecutable)),
        'Frameworks',
        'libtdjson.dylib',
      ),
      _ => p.join(
            p.dirname(Platform.resolvedExecutable),
            'native',
            'tdjson.dll',
          ),
    };
    state = 'connecting';
    try {
      final revision = _authorizationRevision;
      await transport.start(native);
      final auth = await transport.request({'@type': 'getAuthorizationState'});
      if (revision == _authorizationRevision) {
        await _onAuthorization(auth);
      } else {
        // The ordered auth update, including any parameters it started, wins.
        await _parametersRequest;
      }
    } catch (_) {
      final resumeSavedSession = _resumeSavedSession;
      // A retry must create a fresh client, including after partial startup.
      try {
        await shutdown();
      } catch (_) {
        /* Preserve the original initialization error. */
      } finally {
        _resumeSavedSession = resumeSavedSession;
      }
      rethrow;
    }
  }

  void _onUpdate(Json json) {
    switch (json['@type']) {
      case 'updateAuthorizationState':
        final client = transport;
        unawaited(
          _onAuthorization(json['authorization_state'] as Json)
              .catchError((Object e) {
                if (!identical(client, transport) || _clientClosed) return;
                error = e is FormatException ? e.message : 'Telegram initialization failed. Check your API credentials and network.';
                notifyListeners();
              }),
        );
      case 'updateNewChat':
        final chat = json['chat'] as Json;
        final id = chat['id'] as int;
        final channel = MusicChat.fromChat(chat);
        if (channel != null) {
          if (ready && _chatRefresh == null && !_channels.containsKey(id) &&
              ((chat['chat_lists'] as List?)?.isNotEmpty == true ||
                  (chat['positions'] as List?)?.isNotEmpty == true)) {
            _liveBrowseChannels.add(id);
          }
          _channels[id] = channel;
          _rememberChannelFolders(chat);
          _publishVideo(chat['last_message']);
        } else {
          _channels.remove(id);
          _channelFolders.remove(id);
          _liveBrowseChannels.remove(id);
        }
        notifyListeners();
      case 'updateChatFolders':
        final folders = (json['chat_folders'] as List).whereType<Json>().map(
          (folder) => (
            id: folder['id'] as int,
            name: folder['name']['text']['text'] as String,
          ),
        );
        final next = List<({int id, String name})>.unmodifiable(folders);
        final removed = _chatFolders.map((folder) => folder.id).toSet()
          ..removeAll(next.map((folder) => folder.id));
        for (final id in removed) {
          _folderLoads.remove(id);
        }
        if (removed.isNotEmpty) {
          _channelFolders.removeWhere((_, ids) {
            ids.removeAll(removed);
            return ids.isEmpty;
          });
        }
        _chatFolders = next;
        notifyListeners();
      case 'updateChatPosition':
        final position = json['position'];
        if (ready && position is Json &&
            (int.tryParse('${position['order']}') ?? 0) > 0 &&
            !_channels.containsKey(json['chat_id'])) {
          final list = position['list'];
          unawaited(_discoverListedChat(
            json['chat_id'] as int,
            folderId: list is Json ? _folderId(list) : null,
            showInBrowse: _chatRefresh == null,
          ));
        }
      case 'updateChatAddedToList':
        if (!ready) return;
        final id = json['chat_id'] as int;
        final list = json['chat_list'] as Json;
        final folderId = _folderId(list);
        unawaited(_discoverListedChat(
          id,
          folderId: folderId,
          showInBrowse: _chatRefresh == null && folderId == null,
        ));
      case 'updateChatRemovedFromList':
        final id = json['chat_id'] as int;
        final folderId = _folderId(json['chat_list'] as Json);
        if (folderId == null) {
          if (_liveBrowseChannels.remove(id)) notifyListeners();
          return;
        }
        final changed = _channelFolders[id]?.remove(folderId) ?? false;
        if (_channelFolders[id]?.isEmpty ?? false) _channelFolders.remove(id);
        if (changed) notifyListeners();
      case 'updateNewMessage':
      case 'updateMessageSendSucceeded':
        _publishVideo(json['message']);
      case 'updateChatLastMessage':
        _publishVideo(json['last_message']);
      case 'updateChatTitle':
        final id = json['chat_id'] as int;
        if (_channels.containsKey(id)) {
          _channels[id] = MusicChat(
            id,
            json['title'] as String,
            photoFileId: _channels[id]!.photoFileId,
            photoPreview: _channels[id]!.photoPreview,
          );
          notifyListeners();
        }
      case 'updateChatPhoto':
        final id = json['chat_id'] as int;
        if (_channels[id] case final channel?) {
          _channels[id] = MusicChat(
            id,
            channel.title,
            photoFileId: json['photo']?['small']?['id'] as int?,
            photoPreview: decodePreview(
              json['photo']?['minithumbnail']?['data'],
            ),
          );
          notifyListeners();
        }
      case 'updateConnectionState':
        connection = switch (json['state']?['@type']) {
          'connectionStateReady' => 'Connected',
          'connectionStateUpdating' => 'Syncing',
          'connectionStateWaitingForNetwork' => 'Waiting for network',
          _ => 'Connecting',
        };
        notifyListeners();
      case 'updateFile':
        final file = json['file'] as Json;
        final id = file['id'] as int;
        // Deleting a temporary audio copy isn't new artwork becoming available.
        // Don't turn cleanup into an endless metadata download/retry cycle.
        if (_audioDeletes.containsKey(id) ||
            file['local']?['downloaded_size'] == 0) {
          return;
        }
        if (_covers.containsKey(id) && !_coverSuccess.contains(id)) {
          if (_coverPending[id] == _imageGeneration) {
            _coverDirty.add(id);
          } else {
            _covers.remove(id);
            _notifyCover(id, _imageGeneration);
          }
        }
    }
  }

  Future<Json>? _parametersRequest;
  Future<void> _onAuthorization(Json auth) async {
    _authorizationRevision++;
    state = auth['@type'] as String;
    final link = auth['link'];
    _authenticationQrLink =
        waitingForQrLogin && link is String && _qrLoginLink.hasMatch(link)
        ? link
        : null;
    switch (state) {
      case 'authorizationStateReady':
        _resumeSavedSession = true;
      case 'authorizationStateWaitTdlibParameters':
      case 'authorizationStateClosing':
      case 'authorizationStateClosed':
        break;
      default:
        _resumeSavedSession = false;
    }
    if (state == 'authorizationStateWaitCode') {
      final info = auth['code_info'];
      if (info is Map && info['phone_number'] is String) {
        final reported = (info['phone_number'] as String).trim();
        try {
          authenticationPhoneNumber = internationalLoginNumber(
            reported.startsWith('+') || reported.startsWith('00')
                ? reported
                : '+$reported',
          );
        } on FormatException {
          /* Keep the last known number if Telegram omits it. */
        }
      }
    } else if (waitingForQrLogin ||
        state == 'authorizationStateReady' ||
        state == 'authorizationStateClosed') {
      authenticationPhoneNumber = null;
    }
    if (state == 'authorizationStateClosed') {
      _clientClosed = true;
      _mediaSweep = null;
      _parametersRequest = null;
      _chatRefresh = null;
      connection = 'Offline';
      _channels.clear();
      _clearChatFolders();
      state = 'disconnected';
    }
    if (!ready) {
      if (state == 'authorizationStateLoggingOut') {
        unawaited(videoStreamCache.clear());
      }
      _clearChannelMediaCounts();
      clearImageCache();
      if (state == 'authorizationStateLoggingOut') {
        _channels.clear();
        _clearChatFolders();
      }
    }
    if (ready && !hasActiveStream()) {
      _mediaSweep ??= _purgeOldMedia();
    }
    error = null;
    if (_clientClosed) unawaited(_reopenClosedSession());
    notifyListeners();
    if (state == 'authorizationStateWaitTdlibParameters') {
      // Both the auth update and startup may await the same parameter request.
      // Keep its safe error message on the shared future.
      await (_parametersRequest ??= _setTdlibParameters());
    } else if (ready) {
      unawaited(
        refreshChats(discoverMissing: false).catchError((Object _) {
          // A failed network refresh cannot invalidate a saved authorization.
        }),
      );
    }
  }

  Future<Json> _setTdlibParameters() async {
    final client = transport;
    Future<void>? proxyRequest;
    if (supportsMtprotoProxy) {
      _proxyStartupError = null;
      try {
        final proxy = await readMtprotoProxy();
        // TDLib queues proxy changes until the database opens. Sending the
        // request first puts it in place before Telegram starts connecting.
        proxyRequest = _applyMtprotoProxy(client, proxy).onError((_, _) {
          _proxyStartupError =
              'Telegram could not apply the saved proxy setting.';
        });
      } on FormatException catch (e) {
        _proxyStartupError = e.message;
      }
    }
    try {
      return await client
          .request({
            '@type': 'setTdlibParameters',
            'use_test_dc': false,
            'database_directory': p.join(directory.path, 'database'),
            'files_directory': p.join(directory.path, 'cache'),
            'database_encryption_key': _secrets['databaseKey'],
            'use_file_database': true,
            'use_chat_info_database': true,
            'use_message_database': true,
            'use_secret_chats': false,
            'api_id': _secrets['apiId'],
            'api_hash': _secrets['apiHash'],
            'system_language_code': 'en',
            'device_model': Platform.isAndroid
                ? 'Auralis Android'
                : 'Auralis Windows x64',
            'system_version': Platform.operatingSystem,
            'application_version': currentReleaseVersion,
          })
          .onError<TdException>((e, _) {
            throw FormatException(
              'Telegram could not open the saved session (TDLib ${e.code}). Restore a valid account backup or retry connecting.',
            );
          });
    } finally {
      await proxyRequest;
    }
  }

  Future<void> submit(String value) => action(() async {
    if (state == 'authorizationStateWaitPhoneNumber') {
      await _sendLoginPhoneNumber(value);
      return;
    }
    final request = switch (state) {
      'authorizationStateWaitCode' => {
        '@type': 'checkAuthenticationCode',
        'code': value.trim(),
      },
      'authorizationStateWaitPassword' => {
        '@type': 'checkAuthenticationPassword',
        'password': value,
      },
      'authorizationStateWaitEmailAddress' => {
        '@type': 'setAuthenticationEmailAddress',
        'email_address': value.trim(),
      },
      'authorizationStateWaitEmailCode' => {
        '@type': 'checkAuthenticationEmailCode',
        'code': {
          '@type': 'emailAddressAuthenticationCode',
          'code': value.trim(),
        },
      },
      _ => throw StateError(
        'Complete this sign-in step in the official Telegram application.',
      ),
    };
    if (value.isEmpty) {
      throw const FormatException('Enter a value to continue.');
    }
    await transport.request(request);
  });

  Future<List<PhoneCountry>> loginCountries() async =>
      PhoneCountry.fromResponse(await request({'@type': 'getCountries'}));

  Future<void> requestQrLogin() => action(() async {
    if (!canRequestQrLogin) {
      throw StateError('Start Telegram sign-in before requesting a QR code.');
    }
    await transport.request({
      '@type': 'requestQrCodeAuthentication',
      'other_user_ids': <int>[],
    });
  });

  Future<void> cancelQrLogin() => action(() async {
    if (!waitingForQrLogin) return;
    final client = transport;
    final closed = Completer<void>();
    final updates = client.updates.listen((update) {
      if (update['@type'] == 'updateAuthorizationState' &&
          update['authorization_state']?['@type'] ==
              'authorizationStateClosed' &&
          !closed.isCompleted) {
        closed.complete();
      }
    });
    try {
      // TDLib requires a new client to switch an unconfirmed QR login back to phone sign-in.
      await client.request({'@type': 'logOut'});
      await closed.future.timeout(const Duration(seconds: 15));
    } finally {
      await updates.cancel();
    }
    if (identical(client, transport) && _clientClosed) await _connectClient();
  });

  Future<void> _sendLoginPhoneNumber(String input) async {
    final number = internationalLoginNumber(input),
        previous = authenticationPhoneNumber;
    authenticationPhoneNumber = number;
    try {
      await transport.request({
        '@type': 'setAuthenticationPhoneNumber',
        'phone_number': number,
      });
      if (ready || state == 'disconnected') authenticationPhoneNumber = null;
    } catch (_) {
      authenticationPhoneNumber = previous;
      rethrow;
    }
  }

  Future<void> changeLoginPhoneNumber(String number) => action(() async {
    if (state != 'authorizationStateWaitCode') {
      throw StateError(
        'The number can be edited while waiting for a login code.',
      );
    }
    await _sendLoginPhoneNumber(number);
  });

  Future<void>? _chatRefresh;
  Future<void> refreshChats({bool discoverMissing = true}) {
    if (_chatRefresh case final pending?) return pending;
    final client = transport;
    late final Future<void> refresh;
    refresh =
        Future.wait([
          for (final type in ['chatListMain', 'chatListArchive'])
            _refreshChatList(client, {'@type': type}, discoverMissing),
        ]).then<void>((_) {}).whenComplete(() {
          if (identical(_chatRefresh, refresh)) _chatRefresh = null;
        });
    return _chatRefresh = refresh;
  }

  Future<void> _refreshChatList(TdTransport client, Json list, bool discoverMissing) async {
    final known = discoverMissing ? _channels.keys.toSet() : const <int>{};
    await _loadChatList(client, list);
    if (!discoverMissing || !ready || !identical(client, transport)) return;
    final snapshot = await client.request({
      '@type': 'getChats',
      'chat_list': list,
      'limit': 100,
    });
    if (!ready || !identical(client, transport)) return;
    final ids = snapshot['chat_ids'];
    if (ids is! List) return;
    final unknown = ids.whereType<int>().where((id) => !known.contains(id)).toList();
    for (var offset = 0; offset < unknown.length; offset += 8) {
      if (!ready || !identical(client, transport)) return;
      await Future.wait([
        for (final id in unknown.skip(offset).take(8))
          _discoverListedChat(id, showInBrowse: true),
      ]);
    }
  }

  final _folderLoads = <int, Future<void>>{};

  Future<void> loadChatFolder(int id) async {
    if (!ready || !_chatFolders.any((folder) => folder.id == id)) return;
    if (_folderLoads[id] case final pending?) return pending;
    final client = transport;
    final list = {'@type': 'chatListFolder', 'chat_folder_id': id};
    late final Future<void> loading;
    Future<void> load() async {
      // TDLib sends membership updates while loading each page.
      while (await _loadChatList(client, list)) {
        if (!ready || !identical(_folderLoads[id], loading)) return;
      }
    }

    loading = load().whenComplete(() {
      if (identical(_folderLoads[id], loading)) _folderLoads.remove(id);
    });
    return _folderLoads[id] = loading;
  }

  Future<bool> _loadChatList(TdTransport client, Json list) async {
    try {
      await client.request({
        '@type': 'loadChats',
        'chat_list': list,
        'limit': 100,
      });
      return true;
    } on TdException catch (e) {
      if (e.code != 404) rethrow;
      return false;
    }
  }

  Future<MusicChat?> channel(int id) async {
    if (_channels[id] case final known?) return known;
    final client = transport;
    final chat = await client.request({'@type': 'getChat', 'chat_id': id});
    if (!identical(client, transport) || !ready) return null;
    if (_channels[id] case final known?) return known;
    final channel = MusicChat.fromChat(chat);
    if (channel != null) {
      _channels[id] = channel;
      _rememberChannelFolders(chat);
      notifyListeners();
    }
    return channel;
  }

  final _channelMediaCounts = <(int, bool), Future<int?>>{};
  final _browseChannelChecks = <(int, bool), _BrowseChannelCheck>{};
  final _browseMediaWorkers = List.generate(4, (_) => Future<void>.value());
  int _nextBrowseMediaWorker = 0;
  final browseMediaChanges = ValueNotifier(0);

  void clearChannelMediaCounts({required bool video}) {
    _channelMediaCounts.removeWhere((key, _) => key.$2 == video);
    _browseChannelChecks.removeWhere((key, _) => key.$2 == video);
  }

  void _clearChannelMediaCounts() {
    _channelMediaCounts.clear();
    _browseChannelChecks.clear();
  }

  // Explicitly discovered channels appear immediately, including empty ones.
  // The regular catalog still filters channels by supported media.
  bool? browseChannelMatches(MusicChat channel, {required AppInterface mode}) {
    if (_liveBrowseChannels.contains(channel.id)) return true;
    final video = mode == AppInterface.video;
    final key = (channel.id, video);
    final check = _browseChannelChecks.putIfAbsent(key, () {
      final check = _BrowseChannelCheck();
      final worker = _nextBrowseMediaWorker++ % _browseMediaWorkers.length;
      bool current() => ready && identical(_browseChannelChecks[key], check);
      _browseMediaWorkers[worker] = _browseMediaWorkers[worker].then((_) async {
        if (!current()) return;
        final matches = await _checkBrowseMedia(channel, video, current);
        if (!current()) return;
        check.matches = matches;
        browseMediaChanges.value++;
      });
      return check;
    });
    return check.matches;
  }

  Future<bool> _checkBrowseMedia(
    MusicChat channel,
    bool video,
    bool Function() current,
  ) async {
    if (video) {
      try {
        if ((await recentVideos(channel)).isNotEmpty) return true;
      } catch (_) {
        // Continue with media search when recent history is unavailable.
      }
    }

    Future<bool> hasMedia({required bool documents}) async {
      var before = 0;
      try {
        do {
          if (!current()) return false;
          final page = video
              ? await videos(channel, before: before, documents: documents)
              : await music(
                  channel.id,
                  channel.title,
                  before: before,
                  documents: documents,
                );
          if (page.tracks.isNotEmpty) return true;
          final next = page.nextMessageId;
          if (before != 0 && next >= before) return false;
          before = next;
        } while (before != 0);
      } catch (_) {
        // A failed search offers no evidence. The next refresh retries it.
      }
      return false;
    }

    return await hasMedia(documents: false) || await hasMedia(documents: true);
  }

  // Browse can show this estimate without scanning every document in a channel.
  Future<int?> channelMediaCount(int chatId, {required bool video}) =>
      _channelMediaCounts.putIfAbsent((chatId, video), () async {
        final client = transport;
        try {
          final result = await client.request({
            '@type': 'getChatMessageCount',
            'chat_id': chatId,
            'topic_id': null,
            'filter': {
              '@type': video
                  ? 'searchMessagesFilterVideo'
                  : 'searchMessagesFilterAudio',
            },
            'return_local': false,
          });
          if (!ready || !identical(client, transport)) return null;
          return result['count'] as int?;
        } catch (_) {
          return null;
        }
      });

  Future<({List<Track> tracks, int nextMessageId})> music(
    int chatId,
    String title, {
    int before = 0,
    bool documents = false,
  }) => _searchMedia(
    chatId,
    before: before,
    filter: documents
        ? 'searchMessagesFilterDocument'
        : 'searchMessagesFilterAudio',
    parse: (message) => Track.fromMessage(message, title),
  );

  Future<({List<Track> tracks, int nextMessageId})> videos(
    MusicChat channel, {
    int before = 0,
    String query = '',
    bool documents = false,
  }) => _searchMedia(
    channel.id,
    before: before,
    query: query,
    limit: 40,
    filter: documents
        ? 'searchMessagesFilterDocument'
        : 'searchMessagesFilterVideo',
    parse: (message) => Track.fromVideoMessage(message, channel.title),
  );

  Future<List<Track>> recentVideos(MusicChat channel) async {
    final client = transport;
    final response = await client.request({
      '@type': 'getChatHistory',
      'chat_id': channel.id,
      'from_message_id': 0,
      'offset': 0,
      'limit': 40,
      'only_local': false,
    });
    if (!ready || !identical(client, transport)) return const [];
    final messages = response['messages'] as List;
    return messages
        .whereType<Json>()
        .map((message) => Track.fromVideoMessage(message, channel.title))
        .whereType<Track>()
        .toList();
  }

  Future<Track?> videoArtworkTrack(Track reference) {
    if (!ready) return Future.value(null);
    if (_videoArtworkTracks[reference.id] case final cached?) return cached;
    if (_videoArtworkTracks.length >= 128) {
      _videoArtworkTracks.remove(_videoArtworkTracks.keys.first);
    }
    late final Future<Track?> pending;
    pending = () async {
      try {
        final track = await restoreVideo(reference);
        return identical(_videoArtworkTracks[reference.id], pending)
            ? track
            : null;
      } catch (_) {
        // Deleted posts and disconnected channels can still appear in History.
        return null;
      }
    }();
    return _videoArtworkTracks[reference.id] = pending;
  }

  Future<Track?> restoreMusic(Track reference) async {
    final parts = reference.id.split(':').map(int.tryParse).toList();
    if (!ready || parts.length != 2 || parts.any((part) => part == null)) return null;
    final client = transport;
    final message = await client.request({
      '@type': 'getMessage', 'chat_id': parts[0], 'message_id': parts[1],
    });
    if (!ready || !identical(client, transport)) return null;
    return Track.fromMessage(message, reference.source);
  }

  Future<Track?> restoreVideo(Track reference) async {
    final parts = reference.id.split(':').map(int.tryParse).toList();
    if (!ready || parts.length != 2 || parts.any((part) => part == null)) {
      return null;
    }
    final client = transport;
    final message = await client.request({
      '@type': 'getMessage',
      'chat_id': parts[0],
      'message_id': parts[1],
    });
    if (!ready || !identical(client, transport)) return null;
    return Track.fromVideoMessage(message, reference.source);
  }

  Future<({List<Track> tracks, int nextMessageId})> _searchMedia(
    int chatId, {
    required int before,
    required String filter,
    required Track? Function(Json) parse,
    String query = '',
    int limit = 100,
  }) async {
    final result = await transport.request({
      '@type': 'searchChatMessages',
      'chat_id': chatId,
      'topic_id': null,
      'query': query,
      'sender_id': null,
      'from_message_id': before,
      'offset': 0,
      'limit': limit,
      'filter': {'@type': filter},
    });
    return (
      tracks: (result['messages'] as List)
          .map((m) => parse(m as Json))
          .whereType<Track>()
          .toList(),
      nextMessageId: (result['next_from_message_id'] as int?) ?? 0,
    );
  }

  Future<TelegramAccount> backupAccount() async {
    if (!ready || busy) {
      throw const FormatException(
        'Connect Telegram before backing up the account.',
      );
    }
    busy = true;
    notifyListeners();
    try {
      await shutdown(); // close must finish successfully before reading the database.
      _clientClosed = true;
      return await TelegramAccount.capture(
        Directory(p.join(directory.path, 'database')),
        {
          for (final key in ['apiId', 'apiHash', 'databaseKey'])
            key: _secrets[key],
        },
      );
    } finally {
      busy = false;
      await start();
    }
  }

  Future<void> restoreAccount(
    TelegramAccount account,
    Future<void> Function() restoreData,
  ) async {
    // Validate all paths and credentials before closing the current account.
    final checked = TelegramAccount.fromJson(account.toJson());
    if (busy) {
      throw const FormatException(
        'Wait for Telegram to finish its current operation.',
      );
    }
    await directory.create(recursive: true);
    final stage = await directory.createTemp('restore-');
    final database = Directory(p.join(directory.path, 'database'));
    final old = Directory(p.join(stage.path, 'previous'));
    final incoming = Directory(p.join(stage.path, 'incoming'));
    final previousVault = File(p.join(stage.path, 'previous-vault'));
    var savedVault = false;
    var moved = false, installed = false, safeToRestart = true;
    busy = true;
    notifyListeners();
    try {
      await checked.write(incoming);
      // A device-protected recovery copy remains if a filesystem rollback fails.
      if (await vault.file.exists()) {
        await vault.file.copy(previousVault.path);
        savedVault = true;
      }
      await shutdown();
      _clientClosed = true;
      if (await database.exists()) {
        await database.rename(old.path);
        moved = true;
      }
      safeToRestart = false;
      await incoming.rename(database.path);
      installed = true;
      // A confirmed portable restore can replace an unusable device key.
      // Keep healthy keys, and retain the previous vault bytes for rollback.
      if (credentialRecoveryRequired) await vault.resetProtection();
      await vault.write(checked.credentials);
      await restoreData();
      await videoStreamCache.clear();
      safeToRestart = true;
      _channels.clear();
      _clearChannelMediaCounts();
    } catch (_) {
      if (installed) await database.delete(recursive: true);
      if (moved) await old.rename(database.path);
      // Roll back the original protected bytes. Reading them would prevent
      // recovery when this device cannot decrypt a stale/imported vault.
      if (savedVault) {
        await atomicWrite(vault.file, await previousVault.readAsBytes());
      } else if (installed && await vault.file.exists()) {
        await vault.file.delete();
      }
      safeToRestart = true;
      rethrow;
    } finally {
      // Only this operation's staging folder is removed, never caches/music.
      // Preserve a failed rollback's previous database for manual recovery.
      if (safeToRestart) {
        try {
          await stage.delete(recursive: true);
        } on FileSystemException {
          /* Retry cleanup later. */
        }
      }
      busy = false;
      if (safeToRestart && _clientClosed) await start();
      notifyListeners();
    }
  }

  /// Explicit recovery only: keep unreadable files, then start a new sign-in.
  Future<void> recoverLocalSession() => action(() async {
    if (!credentialRecoveryRequired || state != 'disconnected') {
      throw StateError(
        'A fresh sign-in is only available for an unreadable local session.',
      );
    }
    await shutdown();
    await videoStreamCache.clear();
    await directory.create(recursive: true);
    final recovery = await directory.createTemp('unreadable-session-');
    final database = Directory(p.join(directory.path, 'database'));
    final savedDatabase = Directory(p.join(recovery.path, 'database'));
    final savedVault = File(p.join(recovery.path, 'credentials.protected'));
    var movedDatabase = false, movedVault = false;
    try {
      if (await database.exists()) {
        await database.rename(savedDatabase.path);
        movedDatabase = true;
      }
      if (await vault.file.exists()) {
        await vault.file.rename(savedVault.path);
        movedVault = true;
      }
      await vault.resetProtection();
    } catch (_) {
      if (movedVault) await savedVault.rename(vault.file.path);
      if (movedDatabase) await savedDatabase.rename(database.path);
      rethrow;
    }
    _secrets = {};
    _channels.clear();
    _clearChannelMediaCounts();
    clearImageCache();
    credentialRecoveryRequired = false;
    state = 'disconnected';
    connection = 'Offline';
  });

  Future<void> logout() => action(() async {
    await transport.request({'@type': 'logOut'});
    _resumeSavedSession = false;
    authenticationPhoneNumber = null;
    state = _clientClosed ? 'disconnected' : 'authorizationStateLoggingOut';
    connection = _clientClosed ? 'Offline' : 'Signing out';
    _channels.clear();
    _clearChatFolders();
    _clearChannelMediaCounts();
    clearImageCache();
    await videoStreamCache.clear();
    _secrets = {..._secrets}
      ..remove('apiId')
      ..remove('apiHash')
      ..['libraryIndexScope'] = SecretVault.newDatabaseKey();
    try {
      // Keep the database key until TDLib finishes closing its encrypted store.
      await vault.write(_secrets);
    } catch (_) {
      throw StateError(
        hasApplicationCredentials
            ? 'Signed out, but saved connection details could not be cleared. Restart Auralis and try connecting again.'
            : 'Signed out, but saved API details could not be cleared. Enter your API ID and hash again before connecting.',
      );
    }
  });

  Future<void> action(Future<void> Function() operation) async {
    if (busy) return;
    busy = true;
    error = null;
    notifyListeners();
    try {
      await operation();
    } catch (e) {
      error = e is FormatException
          ? e.message
          : e is TdException
          ? 'Telegram rejected the request (${e.code}). Check the value and try again; Telegram may require a wait.'
          : e is TimeoutException
          ? 'Telegram did not respond in time. Check your connection and retry.'
          : e is StateError
          ? e.message.toString()
          : 'Could not connect. Check the installed native libraries, credentials, and network.';
    } finally {
      busy = false;
      if (_clientClosed) unawaited(_reopenClosedSession());
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _foreground = false;
    _resumeSavedSession = false;
    unawaited(_videoPosts.close());
    _clearChannelMediaCounts();
    browseMediaChanges.dispose();
    _structureChanges.dispose();
    _coverChanges.dispose();
    offline.dispose();
    super.dispose();
  }

  Future<void> shutdown() async {
    _resumeSavedSession = false;
    _authorizationRevision++;
    state = 'disconnected';
    authenticationPhoneNumber = null;
    _authenticationQrLink = null;
    _clearChatFolders();
    _clearChannelMediaCounts();
    clearImageCache();
    await _subscription?.cancel();
    await videoStreamCache.close();
    try {
      await transport.close();
    } finally {
      await offline.drain();
      await MediaCache.drain(directory);
      _clientClosed = true;
      _mediaSweep = null;
      _parametersRequest = null;
      _chatRefresh = null;
      connection = 'Offline';
      notifyListeners();
    }
  }
}
