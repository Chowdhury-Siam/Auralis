import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../models.dart';
import '../storage.dart';
import 'telegram_service.dart';

class ChannelLibrary extends ChangeNotifier {
  ChannelLibrary(this.telegram, this.settings) : _ready = telegram.ready {
    telegram.addListener(_authorizationChanged);
    if (_ready) unawaited(_refresh(restore: true));
  }

  final TelegramService telegram;
  final AppSettings settings;
  final _tracks = <Track>[];
  late final List<Track> tracks = UnmodifiableListView(_tracks);
  final _tracksById = <String, Track>{};
  final _trackCounts = <int, int>{};

  bool loading = false, saving = false, _disposed = false, _ready;
  bool _refreshAfterSave = false;
  int _generation = 0;
  int _trackRevision = 0;
  ({
    int generation,
    List<(int, String)> channels,
    bool restoring,
    Future<void> done,
  })?
  _activeRefresh;
  String? error;

  Track? trackById(String id) => _tracksById[id];
  int get trackRevision => _trackRevision;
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
    }
  }

  void _authorizationChanged() {
    if (_ready == telegram.ready) return;
    _ready = telegram.ready;
    if (_ready) {
      unawaited(_refresh(restore: true));
    } else {
      ++_generation;
      loading = false;
      _clearTracks();
      _trackCounts.clear();
      error = null;
      notifyListeners();
    }
  }

  Future<void> refresh() => _refresh();

  void _clearTracks() {
    if (_tracks.isEmpty) return;
    _tracks.clear();
    _tracksById.clear();
    _trackRevision++;
  }

  Future<void> _refresh({String? selectionError, bool restore = false}) {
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
    if (selectionError == null &&
        active != null &&
        (restore || !active.restoring) &&
        active.generation == _generation &&
        listEquals(active.channels, selection)) {
      return active.done;
    }
    final generation = ++_generation;
    final done =
        Future<void>.microtask(
          () => _loadChannels(channels, selectionError, generation, restore),
        ).whenComplete(() {
          if (_activeRefresh?.generation == generation) _activeRefresh = null;
        });
    _activeRefresh = (
      generation: generation,
      channels: selection,
      restoring: restore,
      done: done,
    );
    return done;
  }

  Future<void> _loadChannels(
    List<MusicChat> channels,
    String? selectionError,
    int generation,
    bool restore,
  ) async {
    if (_disposed || generation != _generation) return;
    final disk = telegram.libraryIndex;
    if (restore && disk != null && channels.isNotEmpty) {
      final saved = await disk.readMusic(channels);
      if (_disposed || generation != _generation) return;
      if (saved != null) {
        _clearTracks();
        _tracks.addAll(saved);
        _tracksById.addEntries(saved.map((track) => MapEntry(track.id, track)));
        _trackCounts
          ..clear()
          ..addEntries(channels.map((channel) => MapEntry(channel.id, 0)));
        for (final track in saved) {
          final id = int.tryParse(track.id.split(':').first);
          if (_trackCounts[id] case final count?) _trackCounts[id!] = count + 1;
        }
        _trackRevision++;
        loading = false;
        error = null;
        notifyListeners();
        return;
      }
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
        if (_disposed || generation != _generation) return;
        if (channel == null) throw StateError('Channel unavailable');
        for (final documents in [false, true]) {
          var cursor = 0;
          final cursors = <int>{0};
          do {
            final page = await telegram.music(
              channel.id,
              channel.title,
              before: cursor,
              documents: documents,
            );
            if (_disposed || generation != _generation) return;
            final before = tracks.length;
            for (final track in page.tracks) {
              if (_tracksById.containsKey(track.id)) continue;
              _tracksById[track.id] = track;
              _tracks.add(track);
            }
            if (tracks.length != before) {
              _trackRevision++;
              notifyListeners();
            }
            cursor = page.nextMessageId;
            if (cursor != 0 && !cursors.add(cursor)) {
              throw StateError('Telegram repeated a page cursor');
            }
          } while (cursor != 0);
        }
        _trackCounts[channel.id] = tracks.length - start;
        notifyListeners();
      } catch (_) {
        if (_disposed || generation != _generation) return;
        final message =
            'Could not load all music from ${selected.title}. Check channel access and refresh in Browse.';
        error = error == null ? message : '$error\n$message';
        notifyListeners();
      }
    }
    if (!_disposed && generation == _generation) {
      if (error == null && disk != null) {
        await disk.writeMusic(channels, List.of(_tracks));
        if (_disposed || generation != _generation) return;
      }
      loading = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    ++_generation;
    telegram.removeListener(_authorizationChanged);
    super.dispose();
  }
}
