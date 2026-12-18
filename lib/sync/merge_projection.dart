import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../library_content.dart';
import '../listening.dart';
import '../music_visualizer_data.dart';
import '../models.dart';
import '../storage.dart';
import '../video_playback_data.dart';
import 'merge_replica.dart';
import 'sync_coverage.dart';

typedef _FieldPath = (String, String, String?, String?);

class MergeProjection {
  MergeProjection(this.settings) : coverage = SyncCoverage(settings);
  final AppSettings settings;
  final SyncCoverage coverage;
  Map<_FieldPath, MergeField> _previousFields = {};

  static final _defaults = AppSettings(File(''));
  static final _preferences = {
    'automaticUpdates',
    'volume',
    'automaticLyrics',
    'autoMix',
    'automaticTranslation',
    'lyricsFirst',
    'lyricsFallback',
    'translationFirst',
    'translationFallback',
    'translationDirection',
    'defaultInterface',
    'videoChannelId',
    'navigationStyle',
    'navigationRadius',
    'librarySort',
    'repeatMode',
  };
  static const _videoPrefs = {
    'librarySort',
    'ambientMode',
    'snapshotSubtitles',
    'seekSeconds',
    'gestures',
    'gestureOptions',
    'strictDoubleTap',
    'autoAdvance',
    'background',
    'autoPip',
    'volumeBoost',
    'defaultVideoSpeed',
    'audioPitchCorrection',
    'autoSkip',
    'autoplay',
    'transparentControls',
    'animation',
  };
  static const _videoMaps = {
    'channelSettings',
    'subtitleStyle',
    'positions',
    'videoDurations',
    'bookmarks',
    'orientations',
    'skipSegments',
    'controlLayouts',
  };
  static const _videoTrackMaps = {
    'positions',
    'videoDurations',
    'bookmarks',
    'orientations',
    'skipSegments',
  };
  static const _portable = {
    'content',
    'contentPart',
    'localVideo',
    'musicPositions',
  };
  static final _telegramVideo = RegExp(r'^telegram:-?\d{1,19}:\d{1,19}$');
  static final _digest = RegExp(r'^[a-f0-9]{64}$');
  static final _base64 = RegExp(r'^[A-Za-z0-9_-]{43}$');

  Map<String, MergeField> read(MergeReplica replica, Json raw) {
    final result = <String, MergeField>{};
    final fields = <_FieldPath, MergeField>{};
    void put(List<String> path, Object? value) {
      final key = (
        path[0],
        path[1],
        path.length > 2 ? path[2] : null,
        path.length > 3 ? path[3] : null,
      );
      final previous = _previousFields[key];
      final MergeField field;
      if (previous != null && _sameJson(previous.value, value)) {
        field = previous;
      } else {
        final record = MergeField(path, value);
        try {
          validate(record, false);
        } on FormatException {
          return;
        }
        // Keep queued records independent of mutable settings.
        field = value is List || value is Map
            ? MergeField(path, _copy(value))
            : record;
      }
      fields[key] = field;
      result[field.id] = field;
    }

    final video = settings.videoPlayback.toJson();
    for (final name in _preferences) {
      put(['preference', name], raw[name]);
    }
    for (final id in settings.favoriteIds.where(portableTrack.hasMatch)) {
      put(['favorite', id], true);
    }
    for (final entry in settings.playlists.entries) {
      final id = replica.playlistIds.putIfAbsent(
        entry.key,
        () => mergeId(['playlist', entry.key.toLowerCase()]),
      );
      put(['playlist', id], entry.key);
      for (final (rank, track) in entry.value.indexed) {
        if (portableTrack.hasMatch(track)) {
          put(['playlistItem', id, track], rank);
        }
      }
    }
    for (final (rank, track) in settings.recentIds.indexed) {
      if (portableTrack.hasMatch(track)) {
        final path = ['recent', track];
        final id = MergeField(path, null).id;
        final old = replica.records[id]?.value;
        final last = rank == 0 ? replica.observed.remove('recent-head') : null;
        final at = rank == 0 && last != track && old != null
            ? DateTime.now().millisecondsSinceEpoch
            : old ?? DateTime.now().millisecondsSinceEpoch - rank;
        if (rank == 0) replica.observed['recent-head'] = track;
        put(path, at);
      }
    }
    for (final channel in settings.selectedChannels) {
      put(['channel', '${channel.id}'], channel.title);
    }
    final activity = raw[TelegramVideoActivity.key] as Json;
    for (final entry in (activity['recent'] as Json).entries) {
      put(['videoRecent', entry.key], entry.value);
    }
    for (final id in (activity['watched'] as List).cast<String>()) {
      put(['videoWatched', id], true);
    }
    for (final name in _videoPrefs) {
      put(['videoSetting', name], video[name]);
    }
    for (final group in _videoMaps) {
      for (final entry in (video[group] as Json).entries) {
        if (!_videoTrackMaps.contains(group) ||
            _telegramVideo.hasMatch(entry.key)) {
          put(['videoRecord', group, entry.key], entry.value);
        }
      }
    }
    for (final entry in settings.musicVisualizer.toJson().entries) {
      put(['visualizer', entry.key], entry.value);
    }
    for (final (domain, data) in [
      ('watch', raw[VideoWatchingStats.key] as Json),
      ('watchDay', settings.videoPlayback.watchingDays),
    ]) {
      for (final entry in data.entries) {
        put([domain, entry.key], entry.value);
      }
    }
    for (final kind in _portable) {
      for (final entry in (settings.portableMedia[kind] ?? {}).entries) {
        put(['portable', kind, entry.key], entry.value);
      }
    }
    _previousFields = fields;
    return result;
  }

  // Match the JSON fingerprint, including map order and integer/decimal types.
  static bool _sameJson(Object? before, Object? after) {
    if (identical(before, after)) return true;
    if (before is double && after is double && before == 0 && after == 0) {
      return before.isNegative == after.isNegative;
    }
    if (before is Map && after is Map) {
      if (before.length != after.length) return false;
      final right = after.entries.iterator;
      for (final entry in before.entries) {
        right.moveNext();
        if (entry.key != right.current.key ||
            !_sameJson(entry.value, right.current.value)) {
          return false;
        }
      }
      return true;
    }
    if (before is List && after is List) {
      if (before.length != after.length) return false;
      for (var index = 0; index < before.length; index++) {
        if (!_sameJson(before[index], after[index])) return false;
      }
      return true;
    }
    return before.runtimeType == after.runtimeType && before == after;
  }

  void capture(MergeReplica replica, Json raw, {bool initial = false}) {
    coverage.capture(replica);
    final previousHead = replica.observed['recent-head'];
    final credentials = _credentialObservations(replica);
    final current = read(replica, raw);
    final head = replica.observed['recent-head'];
    replica.observed.remove('recent-head');
    for (final entry in current.entries) {
      final field = entry.value;
      final before = replica.observed[entry.key];
      if (before == field.fingerprint) continue;
      if (!initial || !_isDefault(field)) {
        // A filtered or truncated history view must never create a deletion.
        replica.edit(field, seed: initial || (before == null &&
            !replica.versions.containsKey(field.id) && SyncCoverage.isExtension(field)));
      }
    }
    for (final id in replica.observed.keys) {
      if (current.containsKey(id)) continue;
      final field = replica.records[id];
      if (field != null && _presenceRepresentsIntent(field)) {
        replica.edit(field, deleted: true);
      }
    }
    replica.observed
      ..clear()
      ..addEntries(
        current.entries.map(
          (entry) => MapEntry(entry.key, entry.value.fingerprint),
        ),
      );
    replica.observed.addAll(credentials);
    if (head ?? previousHead case final String id) {
      replica.observed['recent-head'] = id;
    }
    _captureListening(replica, raw, initial);
  }

  void resetView(MergeReplica replica) {
    final raw = settings.toJson();
    final credentials = _credentialObservations(replica);
    final recent = settings.recentIds.firstWhere(
      portableTrack.hasMatch,
      orElse: () => '',
    );
    replica.observed['recent-head'] = recent;
    final current = read(replica, raw);
    replica.observed
      ..clear()
      ..addEntries(
        current.entries.map(
          (entry) => MapEntry(entry.key, entry.value.fingerprint),
        ),
      );
    replica.observed.addAll(credentials);
    if (recent.isNotEmpty) replica.observed['recent-head'] = recent;
    _rememberListening(replica, raw);
  }

  static Map<String, String> _credentialObservations(MergeReplica replica) =>
      Map.fromEntries(
        replica.observed.entries.where(
          (entry) =>
              entry.value == 'credential' ||
              entry.key == 'credential-initialized',
        ),
      );

  static bool _presenceRepresentsIntent(MergeField field) =>
      const {
        'favorite',
        'playlist',
        'playlistItem',
        'channel',
        'videoWatched',
        'videoRecord',
      }.contains(field.domain) ||
      field.domain == 'portable' && field.path[1] != 'contentPart';

  static bool _isDefault(MergeField field) {
    final name = field.path[1];
    final defaults = switch (field.domain) {
      'preference' => _defaults.toJson(),
      'videoSetting' => _defaults.videoPlayback.toJson(),
      'visualizer' => _defaults.musicVisualizer.toJson(),
      _ => null,
    };
    return defaults != null &&
        jsonEncode(defaults[name]) == jsonEncode(field.value);
  }

  static const _listeningGroups = {
    'listenTrack': 'tracks',
    'listenDay': 'days',
  };
  static Iterable<(String, String, Json)> _listening(Json raw) sync* {
    final listening = raw['listening'] as Json;
    for (final entry in _listeningGroups.entries) {
      for (final row in (listening[entry.value] as Json).entries) {
        yield (entry.key, row.key, row.value as Json);
      }
    }
  }

  static String _portableListeningKey(String domain, String id) =>
      domain == 'listenDay' ||
          portableTrack.hasMatch(id) ||
          id.startsWith('legacyTrack:')
      ? id
      : 'legacyTrack:${mergeId(id)}';

  static String _listeningKey(String domain, String id) => '$domain:$id';

  static void _rememberListening(MergeReplica replica, Json raw) {
    replica.listeningView
      ..clear()
      ..addEntries(
        _listening(raw).map(
          (row) => MapEntry(_listeningKey(row.$1, row.$2), [
            row.$3['milliseconds'],
            row.$3['plays'],
          ]),
        ),
      );
  }

  static void _captureListening(MergeReplica replica, Json raw, bool initial) {
    for (final (domain, id, value) in _listening(raw)) {
      final key = _listeningKey(domain, id);
      final totals = replica.listeningView[key] ?? [0, 0];
      final ms = (value['milliseconds'] as int) - (totals[0] as int);
      final plays = (value['plays'] as int) - (totals[1] as int);
      if (ms <= 0 && plays <= 0) continue;
      final source = initial ? 'legacy-${replica.device}' : replica.device;
      final path = [domain, _portableListeningKey(domain, id), source];
      final previous =
          replica.records[MergeField(path, null).id]?.value as Json?;
      final field = MergeField(path, {
        ...value,
        'milliseconds': (previous?['milliseconds'] as int? ?? 0) + max(0, ms),
        'plays': (previous?['plays'] as int? ?? 0) + max(0, plays),
      });
      validate(field, false);
      replica.edit(field, seed: initial);
    }
    _rememberListening(replica, raw);
  }

  static Object? _copy(Object? value) => jsonDecode(jsonEncode(value));
  static Json _map(Object? value) => value as Json;
  static bool _number(Object? value, num lo, num hi) =>
      value is num && value.isFinite && value >= lo && value <= hi;
  static bool _int(Object? value, int hi) =>
      value is int && value >= 0 && value <= hi;

  static bool _genericSetting(Object? value, Object? example) {
    if (example is bool) return value is bool;
    if (example is int) return value is int && value.abs() < 1 << 24;
    if (example is num) return _number(value, -10000, 10000);
    if (example is String) return value is String && value.length <= 100;
    return value is Json && jsonEncode(value).length <= 6000;
  }

  static void validate(MergeField field, bool deletion) {
    final path = field.path;
    final key = path[1], value = field.value;
    final expected = switch (field.domain) {
      'playlistItem' ||
      'videoRecord' ||
      'portable' ||
      'listenTrack' ||
      'listenDay' => 3,
      _ => 2,
    };
    if (path.length != expected) {
      throw const FormatException('Invalid sync record path.');
    }
    bool valid;
    switch (field.domain) {
      case 'favorite':
        valid = portableTrack.hasMatch(key) && (deletion || value == true);
      case 'playlist':
        valid =
            _base64.hasMatch(key) &&
            (deletion ||
                value is String &&
                    value.isNotEmpty &&
                    value.trim() == value &&
                    value.length <= 60);
      case 'playlistItem':
        valid =
            _base64.hasMatch(key) &&
            portableTrack.hasMatch(path[2]) &&
            (deletion || _int(value, 1000000));
      case 'recent':
        valid =
            !deletion &&
            portableTrack.hasMatch(key) &&
            _int(value, 8640000000000000);
      case 'channel':
        valid =
            int.tryParse(key) != null &&
            (deletion || value is String && value.length <= 1000);
      case 'videoRecent':
        valid =
            TelegramVideoActivity.isMessage(key) &&
            (deletion || TelegramVideoActivity.isRecent(value));
      case 'videoWatched':
        valid =
            TelegramVideoActivity.isMessage(key) && (deletion || value == true);
      case 'preference':
        valid =
            !deletion &&
            _preferences.contains(key) &&
            switch (key) {
              'videoChannelId' => value == null || value is int,
              'volume' => _number(value, 0, 100),
              'navigationRadius' => _number(value, 0, 40),
              'lyricsFirst' => LyricsSource.values.any(
                (entry) => entry.name == value,
              ),
              'lyricsFallback' =>
                value == null ||
                    LyricsSource.values.any((entry) => entry.name == value),
              'translationFirst' => TranslationSource.values.any(
                (entry) => entry.name == value,
              ),
              'translationFallback' =>
                value == null ||
                    TranslationSource.values.any(
                      (entry) => entry.name == value,
                    ),
              'translationDirection' =>
                TranslationDirection.fromName(value) != null,
              'defaultInterface' => AppInterface.values.any(
                (entry) => entry.name == value,
              ),
              'navigationStyle' => AppNavigationStyle.values.any(
                (entry) => entry.name == value,
              ),
              'librarySort' => LibrarySort.values.any(
                (entry) => entry.name == value,
              ),
              'repeatMode' => PlaybackRepeat.values.any(
                (entry) => entry.name == value,
              ),
              _ => _genericSetting(value, _defaults.toJson()[key]),
            };
      case 'visualizer':
        valid =
            !deletion &&
            _defaults.musicVisualizer.toJson().containsKey(key) &&
            _genericSetting(value, _defaults.musicVisualizer.toJson()[key]);
      case 'videoSetting':
        valid =
            !deletion &&
            _videoPrefs.contains(key) &&
            _genericSetting(value, _defaults.videoPlayback.toJson()[key]);
      case 'videoRecord':
        valid =
            _videoMaps.contains(key) &&
            (!_videoTrackMaps.contains(key) ||
                _telegramVideo.hasMatch(path[2])) &&
            (deletion || _validVideoRecord(key, value));
      case 'watch':
        valid =
            !deletion &&
            VideoWatchingStats.isId(key) &&
            VideoWatchingStats.isCounter(value);
      case 'watchDay':
        valid = !deletion && VideoPlaybackData.validWatchingDay(key, value);
      case 'listenTrack':
      case 'listenDay':
        valid =
            !deletion &&
            (portableTrack.hasMatch(key) ||
                field.domain == 'listenDay' ||
                RegExp(r'^legacyTrack:[A-Za-z0-9_-]{43}$').hasMatch(key)) &&
            RegExp(r'^(?:legacy-)?[A-Za-z0-9_-]{16,80}$').hasMatch(path[2]);
        if (valid) {
          ListeningStats.fromJson({
            'tracks': field.domain == 'listenTrack' ? {key: value} : {},
            'days': field.domain == 'listenDay' ? {key: value} : {},
          });
        }
      case 'portable':
        valid =
            _portable.contains(key) &&
            _validPortable(key, path[2], value, deletion);
      case 'credential':
        valid =
            _base64.hasMatch(key) &&
            (deletion ||
                value is String &&
                    value.length <= 1000 &&
                    RegExp(r'^[A-Za-z0-9_=-]+$').hasMatch(value));
      case 'credentialProof':
        valid =
            !deletion &&
            key == 'key' &&
            value is String &&
            _base64.hasMatch(value);
      case 'credentialChoice':
        valid =
            !deletion &&
            key == 'selected' &&
            (value == null || value is String && _base64.hasMatch(value));
      default:
        valid = false;
    }
    if (!valid) throw const FormatException('Invalid synchronized data.');
  }

  static bool _validVideoRecord(String key, Object? value) => switch (key) {
    'positions' => _int(value, 31536000000),
    'videoDurations' =>
      value is List &&
          value.length == 2 &&
          _int(value[0], 8640000000000000) &&
          _int(value[1], 31536000000),
    'orientations' || 'subtitleStyle' => value is String && value.length <= 150,
    'channelSettings' => value is Json && jsonEncode(value).length <= 3000,
    'bookmarks' || 'skipSegments' || 'controlLayouts' =>
      value is List && value.length <= 200 && jsonEncode(value).length <= 30000,
    _ => false,
  };

  static bool _validPortable(
    String kind,
    String id,
    Object? value,
    bool deletion,
  ) => switch (kind) {
    'content' =>
      RegExp(r'^[a-zA-Z0-9_-]{1,36}:[a-f0-9]{64}$').hasMatch(id) &&
          (deletion ||
              value is Json &&
                  value.length == 2 &&
                  value['digest'] is String &&
                  _digest.hasMatch(value['digest'] as String) &&
                  _int(value['parts'], 420) &&
                  value['parts'] != 0),
    'contentPart' =>
      RegExp(r'^[a-f0-9]{64}:\d{1,3}$').hasMatch(id) &&
          !deletion &&
          value is String &&
          value.length <= 10000 &&
          value.isNotEmpty &&
          RegExp(r'^[A-Za-z0-9+/=]+$').hasMatch(value),
    'localVideo' =>
      RegExp(r'^[a-f0-9]{64}:(?:watched|position)$').hasMatch(id) &&
          (deletion ||
              (id.endsWith(':watched')
                  ? value is bool
                  : _int(value, 31536000000))),
    'musicPositions' =>
      portableTrack.hasMatch(id) && (deletion || _int(value, 31536000000)),
    _ => false,
  };

  void apply(MergeReplica next, MergeReplica previous, Set<String> affected) {
    if (affected.isEmpty) return;
    final raw = _map(_copy(settings.toJson()));
    final video = _map(_copy(settings.videoPlayback.toJson()));
    final visualizer = _map(_copy(settings.musicVisualizer.toJson()));
    final portable = _map(_copy(settings.portableMedia));

    final domains = <String>{};
    for (final id in affected) {
      final changed = next.records[id];
      final field = changed ?? previous.records[id];
      if (field == null) continue;
      domains.add(field.domain);
      final key = field.path[1];
      void patch(Json target, String name) {
        if (changed == null) {
          target.remove(name);
        } else {
          target[name] = changed.value;
        }
      }

      void member(String name, Json target) {
        final ids = (target[name] as List);
        if (changed == null) {
          ids.remove(key);
        } else if (!ids.contains(key)) {
          ids.add(key);
        }
      }

      switch (field.domain) {
        case 'preference':
          patch(raw, key);
        case 'favorite':
          member('favoriteIds', raw);
        case 'channel':
          final channels = raw['selectedChannels'] as List;
          final i = channels.indexWhere(
            (r) => (r as Json)['id'].toString() == key,
          );
          if (i != -1) channels.removeAt(i);
          if (changed != null) {
            final row = {'id': int.parse(key), 'title': changed.value};
            channels.insert(i == -1 ? channels.length : i, row);
          }
        case 'videoSetting':
          patch(video, key);
        case 'videoRecord':
          patch(_map(video[key]), field.path[2]);
        case 'visualizer':
          patch(visualizer, key);
        case 'portable':
          final group =
              portable.putIfAbsent(key, () => <String, dynamic>{}) as Json;
          if (key == 'content' && changed != null) break;
          if (key == 'contentPart' &&
              group[field.path[2]] != null &&
              group[field.path[2]] != changed?.value) {
            throw const FormatException(
              'Cloud content disagrees with a saved content chunk.',
            );
          }
          patch(group, field.path[2]);
      }
    }
    if (domains.contains('portable')) _readyContent(next, portable);
    if (domains.contains('playlist') || domains.contains('playlistItem')) {
      raw['playlists'] = _playlists(next);
    }
    if (domains.contains('recent')) {
      final remote = _byDomain(next, 'recent').toList()
        ..sort((a, b) {
          final time = (b.value as int).compareTo(a.value as int);
          return time == 0 ? a.path[1].compareTo(b.path[1]) : time;
        });
      raw['recentIds'] = <String>{
        ...remote.map((field) => field.path[1]),
        ...(raw['recentIds'] as List).cast<String>(),
      }.take(100).toList();
    }

    if (domains.any(_listeningGroups.containsKey)) {
      raw['listening'] = _sumListening(next, raw);
    }
    final appliedVideo = VideoPlaybackData.fromJson(video);
    final music = MusicVisualizerSettings.fromJson(visualizer);
    // Validate the full prospective listening view before changing any model.
    ListeningStats.fromJson(raw['listening']);
    settings.applyJson(
      raw,
      syncFields: {
        if (domains.contains('favorite')) 'favoriteIds',
        if (domains.contains('playlist') || domains.contains('playlistItem'))
          'playlists',
        if (domains.contains('channel')) 'selectedChannels',
        if (domains.contains('recent')) 'recentIds',
        if (domains.any(_listeningGroups.containsKey)) 'listening',
      },
    );
    if (domains.contains('videoSetting') || domains.contains('videoRecord')) {
      settings.videoPlayback.applyPortablePreferences(appliedVideo);
    }
    for (final id in affected) {
      final record = next.records[id] ?? previous.records[id];
      if (record == null) continue;
      final value = next.records[id]?.value;
      final key = record.path[1];
      switch (record.domain) {
        case 'videoRecent':
          settings.videoPlayback.applySyncRecent(key, value as Json?);
        case 'videoWatched':
          settings.videoPlayback.applySyncWatched(key, value == true);
        case 'watch':
          settings.videoPlayback.mergeSyncCounter(key, value as Json);
        case 'watchDay':
          settings.videoPlayback.watchingDays[key] = Map.of(value as Json);
      }
    }
    if (domains.contains('visualizer')) {
      settings.applyPortableVisualizer(music.toJson());
    }
    if (domains.contains('portable')) {
      for (final entry in portable.entries) {
        final group = settings.portableMedia.putIfAbsent(entry.key, () => {});
        final merged = entry.value as Json;
        group.removeWhere((key, _) => !merged.containsKey(key));
        group.addEntries(
          merged.entries.where(
            (record) =>
                jsonEncode(group[record.key]) != jsonEncode(record.value),
          ),
        );
      }
      coverage.apply();
      settings.catalogueEditsRevision++;
    }
    resetView(next);
  }

  static Iterable<MergeField> _byDomain(MergeReplica replica, String domain) =>
      replica.records.values.where((field) => field.domain == domain);

  Json _playlists(MergeReplica replica) {
    final grouped = <String, List<MergeField>>{};
    for (final item in _byDomain(replica, 'playlistItem')) {
      grouped.putIfAbsent(item.path[1], () => []).add(item);
    }
    final names = <String>{};
    final result = <String, List<String>>{};
    final localNames = {
      for (final entry in replica.playlistIds.entries) entry.value: entry.key,
    };
    final nextNames = <String, String>{};
    final lists = _byDomain(replica, 'playlist').toList()
      ..sort((a, b) => a.path[1].compareTo(b.path[1]));
    for (final list in lists) {
      final id = list.path[1];
      final title = list.value as String;
      var name = title, duplicate = 1;
      while (!names.add(name.toLowerCase())) {
        final suffix = ' (${++duplicate})';
        name =
            '${title.substring(0, min(title.length, 60 - suffix.length))}$suffix';
      }
      final items = grouped[id] ?? [];
      items.sort((a, b) {
        final rank = (a.value as int).compareTo(b.value as int);
        return rank == 0 ? a.path[2].compareTo(b.path[2]) : rank;
      });
      final oldName = localNames[id];
      result[name] = [
        ...items.map((field) => field.path[2]),
        ...?settings.playlists[oldName]?.where(
          (track) => !portableTrack.hasMatch(track),
        ),
      ];
      nextNames[name] = id;
    }
    replica.playlistIds
      ..clear()
      ..addAll(nextNames);
    return result;
  }

  static Json _sumListening(MergeReplica replica, Json raw) {
    final result = <String, dynamic>{
      'tracks': <String, dynamic>{},
      'days': <String, dynamic>{},
    };
    final aliases = {
      for (final (domain, id, _) in _listening(raw))
        _listeningKey(domain, _portableListeningKey(domain, id)): id,
    };
    final legacy = <String, (int, int)>{};
    final fresh = <String, (int, int)>{};
    for (final record in replica.records.values) {
      final group = _listeningGroups[record.domain];
      if (group == null) continue;
      final id = record.path[1], value = record.value as Json;
      final key = _listeningKey(record.domain, id);
      final projectedId = aliases[key] ?? id;
      final ms = value['milliseconds'] as int, plays = value['plays'] as int;
      if (record.path[2].startsWith('legacy-')) {
        final (oldMs, oldPlays) = legacy[key] ?? (0, 0);
        legacy[key] = (max(oldMs, ms), max(oldPlays, plays));
      } else {
        final (oldMs, oldPlays) = fresh[key] ?? (0, 0);
        fresh[key] = (oldMs + ms, oldPlays + plays);
      }
      final map = result[group] as Json;
      final earlier = map[projectedId] as Json?;
      if (earlier == null ||
          (value['lastListened'] as String? ?? '').compareTo(
                earlier['lastListened'] as String? ?? '',
              ) >
              0) {
        map[projectedId] = {...value};
      }
    }
    for (final (domain, id, value) in _listening(raw)) {
      final map = result[_listeningGroups[domain]] as Json;
      map.putIfAbsent(id, () => {...value});
    }
    for (final (domain, group) in _listeningGroups.entries.map(
      (entry) => (entry.key, entry.value),
    )) {
      for (final entry in (result[group] as Json).entries) {
        final portable = entry.key.startsWith('legacyTrack:')
            ? entry.key
            : _portableListeningKey(domain, entry.key);
        final key = _listeningKey(domain, portable);
        final (lm, lp) = legacy[key] ?? (0, 0);
        final (fm, fp) = fresh[key] ?? (0, 0);
        if (legacy.containsKey(key) || fresh.containsKey(key)) {
          (entry.value as Json)['milliseconds'] = lm + fm;
          (entry.value as Json)['plays'] = lp + fp;
        }
      }
    }
    return result;
  }

  static void _readyContent(MergeReplica replica, Json portable) {
    final headers =
        portable.putIfAbsent('content', () => <String, dynamic>{}) as Json;
    final parts = portable['contentPart'] as Json? ?? {};
    for (final field in _byDomain(
      replica,
      'portable',
    ).where((r) => r.path[1] == 'content')) {
      final id = field.path[2];
      final header = field.value as Json;
      if (jsonEncode(headers[id]) != jsonEncode(header) &&
          PortableContent.validRevision(header, parts)) {
        headers[id] = header;
      }
    }
  }
}
