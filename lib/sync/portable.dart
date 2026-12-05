import '../storage.dart';
import '../artist_merges.dart';
import '../playlist_photo_data.dart';
import '../video_playback_data.dart';

/// The wire format uses one operation per preference, channel, media item,
/// or content part. Optional fields use a map wrapper so a null preference
/// (e.g. no translation fallback) is distinct from a record deletion.
class PortableData {
  static const capability = 'portableV1';
  static const artistMergeCapability = 'artistMergesV1';
  static const preferences = {
    'automaticUpdates',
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
  };
  static const videoPreferences = {
    'librarySort',
    'ambientMode',
    'snapshotSubtitles',
    'seekSeconds',
    'gestures',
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
  static const videoMaps = {
    'channelSettings',
    'subtitleStyle',
    'controlLayouts',
    'gestureOptions',
    'videoDurations',
    'positions',
    'bookmarks',
    'orientations',
    'skipSegments',
  };
  static const domains = {
    'app',
    'video',
    'visualizer',
    'musicHidden',
    'videoHidden',
    ...videoMaps,
    'musicPositions',
    'musicSession',
    'watchingDay',
    'content',
    'contentPart',
    'localVideo',
    'playlistPhoto',
    'offline',
    'credential',
    ArtistMerges.domain,
  };

  static bool valid(String domain, String id, Object? value) {
    if (!domains.contains(domain)) return false;
    if (value == null) return true;
    return switch (domain) {
      'app' =>
        preferences.contains(id) &&
            value is Map &&
            value.length == 1 &&
            value.containsKey('v'),
      'video' =>
        videoPreferences.contains(id) &&
            (value is bool || value is String || value is num),
      'musicHidden' ||
      'videoHidden' => int.tryParse(id) != null && value == true,
      'videoDurations' ||
      'positions' ||
      'bookmarks' ||
      'orientations' ||
      'skipSegments' =>
        id.startsWith('telegram:') &&
            TelegramVideoActivity.isMessage(id.substring(9)),
      'localVideo' =>
        RegExp(r'^[a-f0-9]{64}:').hasMatch(id) &&
            (id.endsWith(':position') &&
                    value is int &&
                    value >= 0 &&
                    value <= 31536000000 ||
                id.endsWith(':watched') && value is bool),
      ArtistMerges.domain => ArtistMerges.valid(value),
      'playlistPhoto' => value is String && PlaylistPhotos.validToken(value),
      'watchingDay' => VideoPlaybackData.validWatchingDay(id, value),
      'credential' =>
        value is String &&
            RegExp(r'^[A-Za-z0-9+/=]{40,15000}$').hasMatch(value),
      _ => true,
    };
  }

  static Iterable<(String, String, Object?)> capture(
    AppSettings settings,
    Map<String, dynamic> snapshot,
  ) sync* {
    for (final field in preferences) {
      if (field == 'autoMix' &&
          snapshot[field] != true &&
          settings.syncState[artistMergeCapability] != true) {
        continue;
      }
      yield ('app', field, {'v': snapshot[field]});
    }
    for (final id in settings.hiddenMusicChannelIds) {
      yield ('musicHidden', '$id', true);
    }
    for (final id in settings.hiddenVideoChannelIds) {
      yield ('videoHidden', '$id', true);
    }
    for (final entry in settings.musicVisualizer.toJson().entries) {
      if (entry.key != 'rotation') yield ('visualizer', entry.key, entry.value);
    }
    final video = settings.videoPlayback.toJson();
    for (final field in videoPreferences) {
      yield ('video', field, video[field]);
    }
    for (final field in videoMaps) {
      final values = video[field];
      if (values is! Map) continue;
      for (final entry in values.entries) {
        final id = entry.key as String;
        if (valid(field, id, entry.value)) yield (field, id, entry.value);
      }
    }
    for (final name in settings.playlists.keys) {
      final key = PlaylistPhotos.storageKey(
        'music',
        settings.musicPhotoScope,
        name,
      );
      final token = settings.playlistPhotos.photosByStorageKey(key);
      if (token != null) yield ('playlistPhoto', key, token);
    }
    for (final entry in settings.videoPlayback.watchingDays.entries) {
      yield ('watchingDay', entry.key, entry.value);
    }
    for (final entry in settings.portableMedia.entries) {
      for (final value in entry.value.entries) {
        yield (entry.key, value.key, value.value);
      }
    }
  }

  static void apply(
    AppSettings settings,
    Iterable<(String, String, Object?)> operations,
  ) {
    final changes = <String, dynamic>{};
    late final video = settings.videoPlayback.toJson();
    late final visualizer = Map<String, dynamic>.from(
      settings.musicVisualizer.toJson(),
    );
    var videoChanged = false, visualizerChanged = false;
    for (final (domain, id, value) in operations) {
      switch (domain) {
        case 'app':
          break;
        case 'video':
          if (value != null) {
            video[id] = value;
            videoChanged = true;
          }
        case 'visualizer':
          if (value != null) {
            visualizer[id] = value;
            visualizerChanged = true;
          }
        case 'musicHidden' || 'videoHidden':
          final ids = domain == 'musicHidden'
              ? settings.hiddenMusicChannelIds
              : settings.hiddenVideoChannelIds;
          final channel = int.tryParse(id);
          if (channel == null) continue;
          if (value == true) {
            ids.add(channel);
          } else {
            ids.remove(channel);
          }
        case _ when videoMaps.contains(domain):
          final values = changes.putIfAbsent(
            domain,
            () => Map<String, dynamic>.from(video[domain] as Map? ?? {}),
          ) as Map<String, dynamic>;
          _update(values, id, value);
          videoChanged = true;
        case 'playlistPhoto':
          settings.playlistPhotos.applyStorageKey(id, value as String?);
        case 'watchingDay':
          if (value == null) {
            settings.videoPlayback.watchingDays.remove(id);
          } else if (value is Map<String, dynamic>) {
            settings.videoPlayback.watchingDays[id] = value;
          }
        case 'credential':
          // Ciphertext is stored only in the sync document.
          break;
        default:
          _update(
            settings.portableMedia.putIfAbsent(domain, () => {}),
            id,
            value,
          );
      }
    }
    if (videoChanged) {
      video.addAll(changes);
      settings.videoPlayback.applyPortablePreferences(
        VideoPlaybackData.fromJson(video),
      );
    }
    if (visualizerChanged) settings.applyPortableVisualizer(visualizer);
  }

  static void _update(Map<String, dynamic> target, String id, Object? value) {
    if (value == null) {
      target.remove(id);
    } else {
      target[id] = value;
    }
  }
}
