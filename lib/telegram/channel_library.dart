import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../models.dart';
import '../storage.dart';
import 'library_index_cache.dart';
import 'telegram_service.dart';

class ChannelLibrary extends ChangeNotifier {
  ChannelLibrary(this.telegram, this.settings)
    : _ready = telegram.ready,
      _cache = telegram.libraryIndex,
      _connected = telegram.connection == 'Connected' {
    telegram.addListener(_authorizationChanged);
    _musicChanges = telegram.musicChanges.listen(_onMusicChanges);
    _musicSyncProblems = telegram.musicSyncProblems.listen((chat) {
      if (chat != null && !selected(chat)) return;
      if (!telegram.transport.schedulesReconnectRepairs) {
        _requestCatchUp(chat);
      } else if (!_disposed && _ready) {
        _nativeRepairFailed = true;
        error = 'Could not synchronize music. Pull down to retry.';
        notifyListeners();
      }
    });
    if (_ready) unawaited(_refresh(restore: true));
  }

  final TelegramService telegram;
  final AppSettings settings;
  final _compatibilityTracks = <Track>[];
  late final List<Track> tracks = UnmodifiableListView(_compatibilityTracks);
  final _compatibilityById = <String, Track>{};
  final _trackCounts = <int, int>{};
  final _deferredMusicChanges = <String, (int, Track?, int?)>{};
  final _pageRevisions = <int, int>{};
  late final StreamSubscription<MusicChange> _musicChanges;

  void _onMusicChanges(MusicChange change) {
    if (_disposed || !_ready || !selected(change.chat)) return;
    if (_queryBacked) {
      if (_nativeRepairFailed && change.revision == null &&
          change.tracks.isEmpty && change.removed.isEmpty) {
        _nativeRepairFailed = false;
        error = null;
      }
      _liveHeadersDirty = true;
      if (_activeRefresh == null) unawaited(_updateLiveHeaders());
      return;
    }
    final deltas = <String, (int, Track?, int?)>{
      for (final id in change.removed) id: (change.chat, null, change.revision),
      for (final track in change.tracks)
        track.id: (change.chat, track, change.revision),
    };
    if (_activeRefresh != null) {
      _deferredMusicChanges.addAll(deltas);
    } else {
      _applyMusicChanges(deltas);
    }
  }

  bool _readingLiveHeaders = false, _liveHeadersDirty = false;

  Future<void> _updateLiveHeaders() async {
    _liveHeadersDirty = true;
    if (_readingLiveHeaders) return;
    _readingLiveHeaders = true;
    try {
      while (_liveHeadersDirty && !_disposed && _ready && _queryBacked) {
        _liveHeadersDirty = false;
        final generation = _generation;
        final disk = _cache;
        if (disk == null) return;
        await _updateHeaders(
          disk,
          settings.musicChannels.toList(),
          () => !_disposed && _ready && generation == _generation,
        );
      }
    } catch (_) {
      _requestCatchUp();
    } finally {
      _readingLiveHeaders = false;
    }
  }

  void _flushMusicChanges() {
    if (_deferredMusicChanges.isEmpty) return;
    final deferred = Map.of(_deferredMusicChanges);
    _deferredMusicChanges.clear();
    _applyMusicChanges(deferred);
  }

  void _applyMusicChanges(Map<String, (int, Track?, int?)> changes) {
    changes.removeWhere((_, value) {
      final (chat, _, revision) = value;
      return !selected(chat) ||
          (revision != null && revision <= (_pageRevisions[chat] ?? 0));
    });
    final removed = <String>{};
    var changed = false, existingChanged = false;
    for (final entry in changes.entries) {
      final (chat, track, _) = entry.value;
      if (track == null) {
        if (_compatibilityById.remove(entry.key) == null) continue;
        removed.add(entry.key);
        _trackCounts[chat] = (_trackCounts[chat] ?? 1) - 1;
        existingChanged = true;
      } else if (_compatibilityById.containsKey(track.id)) {
        _compatibilityById[track.id] = track;
        existingChanged = true;
      } else {
        _compatibilityById[track.id] = track;
        _compatibilityTracks.add(track);
        _trackCounts[chat] = (_trackCounts[chat] ?? 0) + 1;
      }
      changed = true;
    }
    if (!changed) return;
    if (existingChanged) {
      if (removed.isNotEmpty) {
        _compatibilityTracks.removeWhere((track) => removed.contains(track.id));
      }
      for (var i = 0; i < _compatibilityTracks.length; i++) {
        final id = _compatibilityTracks[i].id;
        if (changes.containsKey(id)) {
          _compatibilityTracks[i] = _compatibilityById[id]!;
        }
      }
      _trackEpoch++;
    }
    _trackRevision++;
    notifyListeners();
  }

  late final StreamSubscription<int?> _musicSyncProblems;
  bool _connected;
  bool _catchUp = false;
  bool _retryAfterRepair = true;
  bool _nativeRepairFailed = false;
  Set<int>? _repairChannels;

  void _requestCatchUp([int? chat]) {
    if (_disposed || !_ready || !telegram.usesNativeMusicPublication) return;
    final client = telegram.transport;
    if (client.schedulesReconnectRepairs) {
      unawaited(client.repairWatchedMedia(chat).catchError((Object _) {}));
      return;
    }
    if (chat == null) {
      _repairChannels = null;
    } else if (!_catchUp) {
      _repairChannels = {chat};
    } else {
      _repairChannels?.add(chat);
    }
    _catchUp = true;
    _maybeCatchUp();
  }

  void _maybeCatchUp() {
    if (!_catchUp || !_connected || saving || !_ready ||
        _activeRefresh != null || !_retryAfterRepair || _disposed) {
      return;
    }
    _catchUp = false;
    final repair = _repairChannels;
    _repairChannels = null;
    _retryAfterRepair = false;
    unawaited(_refresh(restart: true, repairChannels: repair));
  }

  bool loading = false, saving = false, _disposed = false, _ready;
  LibraryIndexCache? _cache;
  bool _refreshAfterSave = false;
  int _generation = 0;
  int _trackRevision = 0, _trackEpoch = 0;
  ({
    int generation,
    List<(int, String)> channels,
    bool restoring,
    Future<void> done,
  })?
  _activeRefresh;
  String? error;

  List<(int, String)>? _querySelection;
  bool _queryBacked = false;
  bool get queryBacked => _queryBacked;
  int get trackTotal => _queryBacked
      ? settings.musicChannels.fold(
          0,
          (count, channel) => count + (_trackCounts[channel.id] ?? 0),
        )
      : tracks.length;

  Future<Map<String, dynamic>?> createQueue(
    Map<String, Object?> request,
    int position,
    String id,
  ) async {
    if (!usesMusicQueries) return null;
    return _cache?.createMusicQueue(
      settings.musicChannels.toList(),
      request,
      position,
      id,
    );
  }

  Stream<List<Track>> trackWindows() async* {
    if (!_queryBacked) {
      yield tracks;
      return;
    }
    final disk = _cache;
    final generation = _generation;
    if (disk == null || !usesMusicQueries) return;
    final channels = settings.musicChannels.toList();
    for (final channel in channels) {
      await for (final result in disk.publishedMusic(channel)) {
        if (_disposed || generation != _generation || !identical(disk, _cache)) {
          return;
        }
        yield result.page.tracks;
      }
    }
  }

  Future<void> _updateHeaders(
    LibraryIndexCache disk,
    List<MusicChat> channels,
    bool Function() active, {
    bool checkProvenance = false,
  }) async {
    final headers = await disk.musicHeaders(
      channels,
      checkProvenance: checkProvenance,
      allowPartial: !checkProvenance,
    );
    if (!active() || headers == null) return;
    _queryBacked = true;
    _clearTracks();
    _trackCounts
      ..clear()
      ..addEntries(
        headers.map((header) => MapEntry(header.chat, header.count)),
      );
    _pageRevisions
      ..clear()
      ..addEntries(
        headers.map((header) => MapEntry(header.chat, header.revision)),
      );
    _querySelection = [
      for (final channel in channels) (channel.id, channel.title),
    ];
    _trackRevision++;
    notifyListeners();
  }

  bool get usesMusicQueries =>
      _ready && listEquals(_querySelection, [
        for (final channel in settings.musicChannels) (channel.id, channel.title)
      ]);

  Future<MusicBrowsePage<T>?> query<T>(Map<String, Object?> request) async {
    if (!usesMusicQueries) return null;
    final generation = _generation;
    final cache = _cache;
    final result = await cache?.queryMusic<T>(settings.musicChannels.toList(), request);
    return !_disposed && generation == _generation && identical(cache, _cache)
        ? result
        : null;
  }

  Future<void> _checkMusicQueries(
    LibraryIndexCache cache,
    List<MusicChat> channels,
    bool Function() active, {
    bool checkProvenance = false,
  }) async {
    var available = false;
    try {
      available = await cache.hasMusicQueries(
        channels, checkProvenance: checkProvenance,
      );
    } catch (_) {
      // A query probe must not prevent the current publication from opening.
    }
    if (!active()) return;
    _querySelection = available
        ? [for (final channel in channels) (channel.id, channel.title)]
        : null;
    notifyListeners();
  }

  Track? trackById(String id) => _compatibilityById[id];
  int get trackRevision => _trackRevision;
  int get trackEpoch => _trackEpoch;
  int? trackCount(int channelId) => _trackCounts[channelId];

  bool selected(int id) => settings.musicChannels.any((c) => c.id == id);

  Future<void> select(MusicChat channel, bool selected) async {
    if (saving ||
        _disposed ||
        settings.hiddenMusicChannelIds.contains(channel.id)) {
      return;
    }
    final previous = settings.selectedChannels;
    final selection = [
      for (final c in previous)
        if (c.id != channel.id) c,
      if (selected) channel,
    ];
    settings.selectedChannels = selection;
    await _saveSelection(
      rollback: () {
        // Sign-out or sync may already have replaced this selection.
        if (identical(settings.selectedChannels, selection)) {
          settings.selectedChannels = previous;
        }
      },
      failureMessage:
          'Could not save your channel selection. Please try again.',
    );
  }

  Future<void> hide(MusicChat channel) async {
    if (saving || _disposed) return;
    final wasSelected = selected(channel.id);
    if (!settings.hiddenMusicChannelIds.add(channel.id)) return;
    await _saveSelection(
      rollback: () => settings.hiddenMusicChannelIds.remove(channel.id),
      failureMessage: 'Could not delete the channel. Please try again.',
      reload: wasSelected,
    );
  }

  Future<void> _saveSelection({
    required VoidCallback rollback,
    required String failureMessage,
    bool reload = true,
  }) async {
    saving = true;
    error = null;
    notifyListeners();
    String? saveError;
    try {
      await settings.save();
    } catch (_) {
      rollback();
      saveError = failureMessage;
    } finally {
      saving = false;
    }
    if (_disposed) return;
    if (_refreshAfterSave || (saveError == null && reload)) {
      await _refresh(selectionError: saveError);
    } else {
      error = saveError;
      notifyListeners();
      _maybeCatchUp();
    }
  }

  void _authorizationChanged() {
    final ready = telegram.ready;
    final cache = telegram.libraryIndex;
    final connected = telegram.connection == 'Connected';
    final returnedOnline = connected && !_connected;
    _connected = connected;
    if (_ready == ready && identical(_cache, cache)) {
      if (returnedOnline) {
        _retryAfterRepair = true;
        if (!telegram.transport.schedulesReconnectRepairs) _requestCatchUp();
      }
      return;
    }
    final changedAccount = !identical(_cache, cache);
    _ready = ready;
    _cache = cache;
    if (!ready || changedAccount) {
      _catchUp = false;
      _nativeRepairFailed = false;
      _repairChannels = null;
      _retryAfterRepair = true;
      ++_generation;
      loading = false;
      _clearTracks();
      _trackCounts.clear();
      _pageRevisions.clear();
      _querySelection = null;
      _queryBacked = false;
      _deferredMusicChanges.clear();
      error = null;
      notifyListeners();
    }
    if (ready) unawaited(_refresh(restore: true));
  }

  Future<void> refresh() {
    final restart = _catchUp;
    _catchUp = false;
    _repairChannels = null;
    _retryAfterRepair = true;
    return _refresh(restart: restart);
  }

  void _clearTracks() {
    if (_compatibilityTracks.isEmpty) return;
    _compatibilityTracks.clear();
    _compatibilityById.clear();
    _trackEpoch++;
    _trackRevision++;
  }

  Future<void> _refresh({
    String? selectionError,
    bool restore = false,
    bool restart = false,
    Set<int>? repairChannels,
  }) {
    if (_disposed) return Future<void>.value();
    if (saving) {
      // Reconnect and sync can request a refresh while selection is saving.
      _refreshAfterSave = true;
      return Future<void>.value();
    }
    _refreshAfterSave = false;
    restore = restore && telegram.libraryIndex != null;
    final channels = settings.musicChannels.toList();
    final selection = [
      for (final channel in channels) (channel.id, channel.title),
    ];
    final active = _activeRefresh;
    if (!restart && selectionError == null &&
        active != null &&
        (restore || !active.restoring) &&
        active.generation == _generation &&
        listEquals(active.channels, selection)) {
      return active.done;
    }
    final generation = ++_generation;
    final done =
        Future<void>.microtask(
          () => _loadChannels(
            channels, selectionError, generation, restore, restart, repairChannels,
          ),
        ).whenComplete(() {
          if (_activeRefresh?.generation == generation) {
            _activeRefresh = null;
            if (!_disposed && _ready && generation == _generation) {
              _flushMusicChanges();
              if (_queryBacked && _liveHeadersDirty) {
                unawaited(_updateLiveHeaders());
              }
              _maybeCatchUp();
            }
          }
        });
    _activeRefresh = (
      generation: generation,
      channels: selection,
      restoring: restore,
      done: done,
    );
    return done;
  }

  void _appendCachedTracks(List<Track> page) {
    _compatibilityTracks.addAll(page);
    for (final track in page) {
      _compatibilityById[track.id] = track;
      final delimiter = track.id.indexOf(':');
      final channel = delimiter < 0
          ? null
          : int.tryParse(track.id.substring(0, delimiter));
      if (_trackCounts[channel] case final count?) {
        _trackCounts[channel!] = count + 1;
      }
    }
    _trackRevision++;
  }

  Future<void> _catchUpRestoredMusic(List<MusicChat> channels) async {
    final client = telegram.transport;
    if (client.schedulesReconnectRepairs) {
      try {
        await client.watchMedia(
          channels.map((channel) => (channel.id, channel.title)),
          catchUp: true,
        );
      } catch (_) {
        if (identical(client, telegram.transport)) _requestCatchUp();
      }
    } else {
      _requestCatchUp();
    }
  }

  Future<void> _loadChannels(
    List<MusicChat> channels,
    String? selectionError,
    int generation,
    bool restore,
    bool restart,
    Set<int>? repairChannels,
  ) async {
    final disk = telegram.libraryIndex;
    bool active() =>
        !_disposed &&
        generation == _generation &&
        identical(disk, telegram.libraryIndex);
    if (!active()) return;
    if (disk != null && telegram.transport.schedulesReconnectRepairs) {
      try {
        await telegram.transport.watchMedia(
          channels.map((channel) => (channel.id, channel.title)),
        );
      } catch (_) {
        // Manual refresh still uses the current selection and publication.
      }
      if (!active()) return;
    }
    if (disk != null &&
        (restore ||
            _queryBacked ||
            telegram.transport.usesNativeMusicPublication)) {
      if (restore && channels.isNotEmpty) {
        try {
          await _updateHeaders(disk, channels, active, checkProvenance: true);
        } catch (_) {
          // A failed header read is repaired by the publication workflow.
        }
        if (!active()) return;
        if (usesMusicQueries) {
          await _catchUpRestoredMusic(channels);
          return;
        }
        if (telegram.transport.usesNativeMusicPublication) {
          try {
            if (await disk.importLegacyMusic(channels) && active()) {
              await _updateHeaders(disk, channels, active);
              if (usesMusicQueries) {
                await _catchUpRestoredMusic(channels);
                return;
              }
            }
          } catch (_) {
            // The source stays intact if import fails. The normal scan can repair it.
          }
          if (!active()) return;
        }
      }
      if (_queryBacked || telegram.transport.usesNativeMusicPublication) {
        _queryBacked = true;
        await _loadQueryPublications(
          channels,
          disk,
          active,
          selectionError,
          restart,
          repairChannels: repairChannels,
        );
        return;
      }
    }
    if (restore && disk != null && channels.isNotEmpty) {
      var restored = false;
      try {
        await for (final page in disk.musicPages(channels)) {
          if (!active()) return;
          if (!restored) {
            _clearTracks();
            _trackCounts
              ..clear()
              ..addEntries(channels.map((channel) => MapEntry(channel.id, 0)));
            loading = true;
            error = null;
            restored = true;
          }
          _appendCachedTracks(page.tracks);
          final done = page.offset + page.tracks.length == page.total;
          if (done || page.offset == 0 || page.offset % 2048 == 0) {
            loading = !done;
            notifyListeners();
          }
          if (done) {
            await _checkMusicQueries(disk, channels, active, checkProvenance: true);
            if (!active()) return;
            _requestCatchUp();
            return;
          }
        }
      } catch (_) {
        // Retry with the whole compatibility snapshot if a page cannot be read.
      }
      if (!active()) return;
      final saved = await disk.readMusic(channels);
      if (!active()) return;
      if (saved != null) {
        _clearTracks();
        _trackCounts
          ..clear()
          ..addEntries(channels.map((channel) => MapEntry(channel.id, 0)));
        _appendCachedTracks(saved);
        loading = false;
        error = null;
        notifyListeners();
        _requestCatchUp();
        return;
      }
    }
    if (disk != null && telegram.usesNativeMusicPublication) {
      await _loadPublished(channels, disk, active, selectionError, restart);
      return;
    }
    _clearTracks();
    _trackCounts.clear();
    error = selectionError;
    loading = telegram.ready && channels.isNotEmpty;
    notifyListeners();
    if (!loading) return;
    for (final selected in channels) {
      final start = tracks.length;
      try {
        final channel = await telegram.channel(selected.id);
        if (!active()) return;
        if (channel == null) throw StateError('Channel unavailable');
        await for (final page in telegram.scanMusic(channel)) {
          if (!active()) return;
          final before = tracks.length;
          for (final track in page) {
            if (_compatibilityById.containsKey(track.id)) continue;
            _compatibilityById[track.id] = track;
            _compatibilityTracks.add(track);
          }
          if (tracks.length != before) {
            _trackRevision++;
            notifyListeners();
          }
        }
        _trackCounts[channel.id] = tracks.length - start;
        notifyListeners();
      } catch (_) {
        if (!active()) return;
        final message =
            'Could not load all music from ${selected.title}. Check channel access and refresh in Browse.';
        error = error == null ? message : '$error\n$message';
        notifyListeners();
      }
    }
    if (active()) {
      if (error == null && disk != null) {
        _flushMusicChanges();
        if (!active()) return;
        await disk.writeMusic(channels, List.of(_compatibilityTracks));
        if (!active()) return;
      }
      loading = false;
      notifyListeners();
    }
  }

  Future<void> _loadQueryPublications(
    List<MusicChat> channels,
    LibraryIndexCache disk,
    bool Function() active,
    String? selectionError,
    bool restart, {
    Set<int>? repairChannels,
  }) async {
    error = selectionError;
    loading = channels.isNotEmpty;
    notifyListeners();
    var published = true;
    for (final selected in channels) {
      if (repairChannels != null && !repairChannels.contains(selected.id)) {
        continue;
      }
      try {
        final channel = await telegram.channel(selected.id);
        if (!active()) return;
        if (channel == null) throw StateError('Channel unavailable');
        await telegram.publishMusic(channel, restart: restart);
        if (!active()) return;
        final headers = await disk.musicHeaders([channel]);
        if (!active()) return;
        if (headers == null) {
          throw StateError('The Music publication is unavailable.');
        }
        _trackCounts[channel.id] = headers.single.count;
        _trackRevision++;
        notifyListeners();
      } catch (_) {
        if (!active()) return;
        published = false;
        final message =
            'Could not synchronize music from ${selected.title}. Pull down to retry.';
        error = error == null ? message : '$error\n$message';
      }
    }
    if (published && repairChannels == null && active()) {
      await disk.rememberMusicPublication();
    }
    if (!active()) return;
    await _updateHeaders(disk, channels, active);
    if (!active()) return;
    loading = false;
    if (published && !_catchUp) _retryAfterRepair = true;
    notifyListeners();
  }

  Future<void> _loadPublished(
    List<MusicChat> channels,
    LibraryIndexCache disk,
    bool Function() active,
    String? selectionError,
    bool restart,
  ) async {
    final ids = channels.map((channel) => channel.id).toSet();
    for (final id in _trackCounts.keys.toList()) {
      if (!ids.contains(id)) {
        _removeChannelTracks(id);
        _trackCounts.remove(id);
        _pageRevisions.remove(id);
      }
    }
    error = selectionError;
    loading = telegram.ready && channels.isNotEmpty;
    notifyListeners();
    if (!loading) return;

    var published = true;
    for (final selected in channels) {
      try {
        final channel = await telegram.channel(selected.id);
        if (!active()) return;
        if (channel == null) throw StateError('Channel unavailable');
        await telegram.publishMusic(channel, restart: restart);
        if (!active()) return;
        var complete = false;
        await for (final result in disk.publishedMusic(channel)) {
          final page = result.page;
          if (!active()) return;
          if (page.offset == 0) {
            _removeChannelTracks(channel.id);
            _trackCounts[channel.id] = 0;
          }
          _appendCachedTracks(page.tracks);
          complete = page.offset + page.tracks.length == page.total;
          if (complete) _pageRevisions[channel.id] = result.revision;
          if (page.offset == 0 || complete) notifyListeners();
        }
        if (!complete) throw StateError('The Music publication changed.');
      } catch (_) {
        if (!active()) return;
        published = false;
        final message =
            'Could not synchronize music from ${selected.title}. Pull down to retry.';
        error = error == null ? message : '$error\n$message';
        notifyListeners();
      }
    }
    if (!active()) return;
    if (published) {
      await disk.rememberMusicPublication();
      if (active()) await _checkMusicQueries(disk, channels, active);
    }
    if (!active()) return;
    loading = false;
    if (published && !_catchUp) _retryAfterRepair = true;
    notifyListeners();
  }

  void _removeChannelTracks(int channel) {
    final prefix = '$channel:';
    _compatibilityTracks.removeWhere((track) {
      if (!track.id.startsWith(prefix)) return false;
      _compatibilityById.remove(track.id);
      return true;
    });
    _trackEpoch++;
    _trackRevision++;
  }

  @override
  void dispose() {
    _disposed = true;
    ++_generation;
    telegram.removeListener(_authorizationChanged);
    unawaited(_musicChanges.cancel());
    unawaited(_musicSyncProblems.cancel());
    super.dispose();
  }
}
