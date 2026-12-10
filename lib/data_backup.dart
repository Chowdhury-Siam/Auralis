import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';

import 'listening.dart';
import 'models.dart';
import 'music_visualizer_data.dart';
import 'storage.dart';
import 'video_playback_data.dart';

enum BackupSection {
  playlists('Playlists', 'Your custom playlists and track order.', {
    'playlists',
  }),
  preferences(
    'App & navigation',
    'Startup mode, navigation, library scrolling and app updates.',
    {
      'defaultInterface',
      'navigationStyle',
      'navigationRadius',
      'libraryScrollDirection',
      'reducedMotion',
      'automaticUpdates',
    },
  ),
  musicPlayback(
    'Music playback & library',
    'Volume, Auto Mix, repeat and library sorting.',
    {'volume', 'autoMix', 'librarySort', 'repeatMode'},
  ),
  lyrics(
    'Lyrics & translation',
    'Lyrics sources, translation language and provider preferences.',
    {
      'automaticLyrics',
      'automaticTranslation',
      'keepArtwork',
      'artworkPreload',
      'lyricsFirst',
      'lyricsFallback',
      'translationFirst',
      'translationFallback',
      'translationDirection',
    },
  ),
  favorites('Favorites', 'Tracks you marked as favorites.', {'favoriteIds'}),
  recent('Music history', 'Your recently played songs.', {'recentIds'}),
  listening('Listening stats', 'Listening time, play counts and rankings.', {
    'listening',
  }),
  channels(
    'Telegram channels',
    'Selected music channels and your last open video channel.',
    {'selectedChannels', 'videoChannelId'},
  ),
  hiddenChannels(
    'Hidden Telegram channels',
    'Channels hidden from your music and video libraries.',
    {
      AppSettings.backupHiddenMusicChannels,
      AppSettings.backupHiddenVideoChannels,
    },
  ),
  videoHistory(
    'Telegram video history',
    'Recent videos, resume positions and watched markers.',
    {TelegramVideoActivity.key},
  ),
  watching(
    'Watching stats',
    'Watch time, play counts and daily activity.',
    {VideoWatchingStats.key},
    {'watchingDays'},
  ),
  videoBookmarks(
    'Video bookmarks & skip segments',
    'Saved timestamps and custom skip ranges.',
    {},
    {'bookmarks', 'skipSegments'},
  ),
  visualizer(
    'Visualizer & spectrum',
    'Visualizer presets, spectrum style, palette and frame rate.',
    {AppSettings.backupVisualizer},
  ),
  videoPlayback(
    'Video playback & display',
    'Speed, autoplay, picture-in-picture, HDR and video sorting.',
    {},
    {
      'librarySort',
      'autoAdvance',
      'background',
      'autoPip',
      'volumeBoost',
      'autoplay',
      'audioPitchCorrection',
      'defaultVideoSpeed',
      'autoSkip',
      'gpuNext',
      'matchRefreshRate',
      'hdrProfile',
      'ambientMode',
    },
  ),
  videoControls(
    'Video controls & gestures',
    'Control layouts, gestures, seek steps and orientation preferences.',
    {},
    {
      'seekSeconds',
      'gestures',
      'gestureOptions',
      'strictDoubleTap',
      'transparentControls',
      'animation',
      'controlLayouts',
      'orientations',
    },
  ),
  videoSubtitles(
    'Video subtitles & channel settings',
    'Subtitle styling, saved audio tracks and channel-specific adjustments.',
    {},
    {'subtitleStyle', 'snapshotSubtitles', 'channelSettings'},
  );

  const BackupSection(
    this.label,
    this.description,
    this.keys, [
    this.videoKeys = const {},
  ]);

  final String label, description;
  final Set<String> keys, videoKeys;

  bool isIn(Map<String, dynamic> data) {
    final video = data[AppSettings.backupVideo];
    return keys.any(data.containsKey) ||
        video is Map && videoKeys.any(video.containsKey);
  }
}

class DataBackup {
  DataBackup._(this.snapshot, this.createdAt, this._version);
  final Map<String, dynamic> snapshot;
  final DateTime createdAt;
  final int _version;
  bool get isPartial => _version != 1;
  Iterable<BackupSection> get sections =>
      BackupSection.values.where((section) => section.isIn(snapshot));
  static const maxBytes = 64 * 1024 * 1024;

  static DataBackup create(
    AppSettings settings,
    DateTime now, {
    Set<BackupSection>? sections,
  }) {
    final data = settings.toJson();
    Map<String, dynamic> snapshot = data;
    if (sections != null) {
      final videoKeys = {for (final section in sections) ...section.videoKeys};
      final video = videoKeys.isEmpty
          ? const {}
          : settings.videoPlayback.toJson();
      data.addAll({
        if (sections.contains(BackupSection.visualizer))
          AppSettings.backupVisualizer: settings.musicVisualizer.toJson(),
        if (sections.contains(BackupSection.hiddenChannels)) ...{
          AppSettings.backupHiddenMusicChannels: settings.hiddenMusicChannelIds
              .toList(),
          AppSettings.backupHiddenVideoChannels: settings.hiddenVideoChannelIds
              .toList(),
        },
      });
      snapshot = {
        for (final section in sections)
          for (final key in section.keys)
            if (data.containsKey(key)) key: data[key],
        if (videoKeys.isNotEmpty)
          AppSettings.backupVideo: {
            for (final key in videoKeys) key: video[key],
          },
      };
    }
    return DataBackup._(
      jsonDecode(jsonEncode(snapshot)) as Map<String, dynamic>,
      now.toUtc(),
      sections == null ? 1 : 3,
    );
  }

  String encode() {
    final digest = sha256.convert(utf8.encode(jsonEncode(snapshot))).toString();
    return const JsonEncoder.withIndent('  ').convert({
      'format': 'auralis-backup',
      'version': _version,
      'createdAt': createdAt.toUtc().toIso8601String(),
      'data': snapshot,
      'sha256': digest,
    });
  }

  static DataBackup parse(String text) {
    if (utf8.encode(text).length > maxBytes) {
      throw const FormatException('Backup exceeds 64 MiB.');
    }
    final json = jsonDecode(text);
    if (json is! Map<String, dynamic> ||
        json['format'] != 'auralis-backup' ||
        json['version'] is! int ||
        !const {1, 2, 3}.contains(json['version'])) {
      throw const FormatException('Choose a supported Auralis backup.');
    }
    final version = json['version'] as int;
    final snapshot = json['data'];
    final stamp = json['createdAt'];
    final created = stamp is String ? DateTime.tryParse(stamp) : null;
    if (snapshot is! Map<String, dynamic> ||
        created == null ||
        json['sha256'] is! String) {
      throw const FormatException('Incomplete backup.');
    }
    if (sha256.convert(utf8.encode(jsonEncode(snapshot))).toString() !=
        json['sha256']) {
      throw const FormatException(
        'Backup integrity check failed. The file may be damaged.',
      );
    }
    snapshot.remove(_retiredLibraryPreference);
    _validate(snapshot, partial: version != 1, expanded: version == 3);
    return DataBackup._(snapshot, created, version);
  }

  static void _validatePreferences(
    Map<String, dynamic> data, {
    required bool partial,
  }) {
    bool check(String key) => !partial || data.containsKey(key);
    if (data.containsKey('defaultInterface') &&
        !AppInterface.values.any(
          (mode) => mode.name == data['defaultInterface'],
        )) {
      throw const FormatException('Invalid default interface.');
    }
    if (data['videoChannelId'] != null && data['videoChannelId'] is! int) {
      throw const FormatException('Invalid video channel.');
    }
    if (data.containsKey('libraryScrollDirection') &&
        !LibraryScrollDirection.values.any(
          (direction) => direction.name == data['libraryScrollDirection'],
        )) {
      throw const FormatException('Invalid library scroll direction.');
    }
    if ((check('reducedMotion') && data['reducedMotion'] is! bool) ||
        (check('automaticUpdates') && data['automaticUpdates'] is! bool)) {
      throw const FormatException('Invalid preferences.');
    }
    final volume = data['volume'];
    if (check('volume') &&
        (volume is! num || !volume.isFinite || volume < 0 || volume > 100)) {
      throw const FormatException('Invalid volume preference.');
    }
    if ((check('librarySort') &&
            !LibrarySort.values.any((v) => v.name == data['librarySort'])) ||
        (check('repeatMode') &&
            !PlaybackRepeat.values.any((v) => v.name == data['repeatMode']))) {
      throw const FormatException('Invalid playback preferences.');
    }
    for (final name in [
      'automaticLyrics',
      'autoMix',
      'automaticTranslation',
      'keepArtwork',
    ]) {
      if (data.containsKey(name) && data[name] is! bool) {
        throw const FormatException('Invalid media preference.');
      }
    }
    if (data.containsKey('artworkPreload') &&
        (data['artworkPreload'] is! int ||
            (data['artworkPreload'] as int) < 0 ||
            (data['artworkPreload'] as int) > 50)) {
      throw const FormatException('Invalid artwork preload count.');
    }
    if ((data.containsKey('navigationStyle') &&
            !AppNavigationStyle.values.any(
              (v) => v.name == data['navigationStyle'],
            )) ||
        (data.containsKey('navigationRadius') &&
            (data['navigationRadius'] is! num ||
                !(data['navigationRadius'] as num).isFinite ||
                (data['navigationRadius'] as num) < 0 ||
                (data['navigationRadius'] as num) > 40))) {
      throw const FormatException('Invalid navigation preferences.');
    }
    for (final (first, fallback, values) in [
      (
        'lyricsFirst',
        'lyricsFallback',
        LyricsSource.values.map((v) => v.name).toSet(),
      ),
      (
        'translationFirst',
        'translationFallback',
        TranslationSource.values.map((v) => v.name).toSet(),
      ),
    ]) {
      if ((data.containsKey(first) && !values.contains(data[first])) ||
          (data[fallback] != null && !values.contains(data[fallback])) ||
          (data[first] != null && data[first] == data[fallback])) {
        throw const FormatException('Invalid provider order.');
      }
    }
    if (data.containsKey('translationDirection') &&
        TranslationDirection.fromName(data['translationDirection']) == null) {
      throw const FormatException('Invalid translation direction.');
    }
  }

  static final _allowed = {
    for (final section in BackupSection.values) ...section.keys,
    AppSettings.backupVideo,
    _retiredLibraryPreference,
  };
  static const _expandedKeys = {
    AppSettings.backupVideo,
    AppSettings.backupVisualizer,
    AppSettings.backupHiddenMusicChannels,
    AppSettings.backupHiddenVideoChannels,
  };
  static final _videoKeys = {
    for (final section in BackupSection.values) ...section.videoKeys,
  };
  // Legacy account snapshots can still contain this preference.
  static const _retiredLibraryPreference = 'compactLibrary';

  static void _validate(
    Map<String, dynamic> data, {
    bool partial = false,
    bool expanded = false,
  }) {
    if (data.keys.any(
      (key) =>
          !_allowed.contains(key) || !expanded && _expandedKeys.contains(key),
    )) {
      throw const FormatException('Backup contains unsupported app data.');
    }
    if (data.containsKey(TelegramVideoActivity.key)) {
      TelegramVideoActivity.validate(data[TelegramVideoActivity.key]);
    }
    if (data.containsKey(VideoWatchingStats.key)) {
      final watching = data[VideoWatchingStats.key];
      if (watching is! Map ||
          watching.length > 50000 ||
          watching.entries.any(
            (entry) =>
                !VideoWatchingStats.isId(entry.key) ||
                !VideoWatchingStats.isCounter(entry.value),
          )) {
        throw const FormatException('Invalid watching statistics.');
      }
    }
    if (expanded) {
      _validateExpanded(data);
    }
    if (!partial ||
        expanded ||
        [
          BackupSection.preferences,
          BackupSection.musicPlayback,
          BackupSection.lyrics,
        ].any((section) => section.isIn(data)) ||
        data.containsKey('videoChannelId')) {
      _validatePreferences(data, partial: expanded);
    }

    void ids(Object? value, int maximum) {
      if (value is! List || value.length > maximum) {
        throw const FormatException('Invalid collection size.');
      }
      final seen = <String>{};
      for (final id in value) {
        if (!seen.add(dataText(id, maximum: 200, empty: false))) {
          throw const FormatException('Duplicate collection entry.');
        }
      }
    }

    if (!partial || data.containsKey('favoriteIds')) {
      ids(data['favoriteIds'], 10000);
    }
    if (!partial || data.containsKey('recentIds')) {
      ids(data['recentIds'], 100);
    }
    if (!partial || data.containsKey('playlists')) {
      final playlists = data['playlists'];
      if (playlists is! Map || playlists.length > 100) {
        throw const FormatException('Invalid playlists.');
      }
      final names = <String>{};
      for (final entry in playlists.entries) {
        final name = dataText(entry.key, maximum: 60, empty: false);
        if (name.trim() != name || !names.add(name.toLowerCase())) {
          throw const FormatException('Invalid playlist name.');
        }
        ids(entry.value, 5000);
      }
    }
    if (!partial || data.containsKey('selectedChannels')) {
      final channels = data['selectedChannels'];
      if (channels is! List || channels.length > 1000) {
        throw const FormatException('Invalid channel preferences.');
      }
      final channelIds = <int>{};
      for (final channel in channels) {
        if (channel is! Map ||
            channel['id'] is! int ||
            !channelIds.add(channel['id'] as int)) {
          throw const FormatException('Invalid channel reference.');
        }
        dataText(channel['title']);
      }
    }
    if (!partial || data.containsKey('listening')) {
      if (data['listening'] == null) {
        throw const FormatException('Listening statistics are missing.');
      }
      ListeningStats.fromJson(data['listening']);
    }
  }

  static void _validateExpanded(Map<String, dynamic> data) {
    const equality = DeepCollectionEquality();
    if (data.containsKey(AppSettings.backupVideo)) {
      final video = data[AppSettings.backupVideo];
      if (video is! Map<String, dynamic> ||
          video.keys.any((key) => !_videoKeys.contains(key))) {
        throw const FormatException('Invalid video backup settings.');
      }
      final normalized = VideoPlaybackData.fromJson(video).toJson();
      if (video.entries.any(
        (entry) => !equality.equals(entry.value, normalized[entry.key]),
      )) {
        throw const FormatException('Invalid video backup settings.');
      }
    }
    if (data.containsKey(AppSettings.backupVisualizer)) {
      final visualizer = data[AppSettings.backupVisualizer];
      if (!equality.equals(
        visualizer,
        MusicVisualizerSettings.fromJson(visualizer).toJson(),
      )) {
        throw const FormatException('Invalid visualizer backup settings.');
      }
    }
    for (final key in [
      AppSettings.backupHiddenMusicChannels,
      AppSettings.backupHiddenVideoChannels,
    ]) {
      if (!data.containsKey(key)) continue;
      final channels = data[key];
      if (channels is! List ||
          channels.length > 10000 ||
          channels.any((id) => id is! int) ||
          channels.toSet().length != channels.length) {
        throw const FormatException('Invalid hidden Telegram channels.');
      }
    }
  }

  static void validateSnapshot(Map<String, dynamic> data) => _validate(data);
}
