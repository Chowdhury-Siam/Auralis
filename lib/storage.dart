import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'video_playback_data.dart';
import 'models.dart';
import 'listening.dart';
import 'native/core.dart' show NativeApplication;
import 'playlist_photo_data.dart';
import 'music_visualizer_data.dart';
import 'json_processing.dart';

final class _Blob extends Struct {
  @Uint32()
  external int length;
  external Pointer<Uint8> data;
}

typedef _CryptNative = Int32 Function(
  Pointer<_Blob>,
  Pointer<Void>,
  Pointer<Void>,
  Pointer<Void>,
  Pointer<Void>,
  Uint32,
  Pointer<_Blob>,
);
typedef _CryptDart = int Function(
  Pointer<_Blob>,
  Pointer<Void>,
  Pointer<Void>,
  Pointer<Void>,
  Pointer<Void>,
  int,
  Pointer<_Blob>,
);

/// DPAPI binds encrypted secrets to the current Windows user and machine.
class WindowsProtector {
  Uint8List transform(List<int> bytes, {required bool encrypt}) {
    if (!Platform.isWindows) throw UnsupportedError('Windows DPAPI required');
    final crypt = DynamicLibrary.open('crypt32.dll')
        .lookupFunction<_CryptNative, _CryptDart>(
          encrypt ? 'CryptProtectData' : 'CryptUnprotectData',
        );
    final free = DynamicLibrary.open('kernel32.dll')
        .lookupFunction<
          Pointer<Void> Function(Pointer<Void>),
          Pointer<Void> Function(Pointer<Void>)
        >('LocalFree');
    final input = calloc<_Blob>();
    final output = calloc<_Blob>();
    input.ref.length = bytes.length;
    input.ref.data = calloc<Uint8>(max(1, bytes.length));
    input.ref.data.asTypedList(bytes.length).setAll(0, bytes);
    try {
      // CRYPTPROTECT_UI_FORBIDDEN: never allow an OS credential prompt here.
      if (crypt(input, nullptr, nullptr, nullptr, nullptr, 1, output) == 0) {
        throw const FileSystemException(
          'Windows could not unlock the credential vault',
        );
      }
      return Uint8List.fromList(output.ref.data.asTypedList(output.ref.length));
    } finally {
      input.ref.data.asTypedList(bytes.length).fillRange(0, bytes.length, 0);
      calloc.free(input.ref.data);
      if (output.ref.data != nullptr) free(output.ref.data.cast());
      calloc.free(input);
      calloc.free(output);
    }
  }
}

class SecretVault {
  SecretVault(this.file, [WindowsProtector? protector])
    : protector = protector ?? WindowsProtector();
  final File file;
  final WindowsProtector protector;

  Future<Map<String, dynamic>> read() async {
    if (!await file.exists()) return {};
    final plain = await transform(await file.readAsBytes(), encrypt: false);
    try {
      return jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  /// The packaged mobile runners can open the existing vault directly.
  /// A null response signals an older runner or an unrelated vault.
  Future<Uint8List?> readNativeTelegramVault() async => null;

  Future<bool> retireNativeTelegramVault(String account, String scope) async => false;

  Future<void> write(Map<String, dynamic> secrets) async {
    final bytes = utf8.encode(jsonEncode(secrets));
    try {
      await atomicWrite(file, await transform(bytes, encrypt: true));
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Future<Uint8List> transform(List<int> bytes, {required bool encrypt}) async =>
      protector.transform(bytes, encrypt: encrypt);

  // Called only after the user chooses a fresh sign-in for an unreadable vault.
  Future<void> resetProtection() async {}

  static String newDatabaseKey() =>
      base64Encode(List.generate(32, (_) => Random.secure().nextInt(256)));
}

Future<void> atomicWrite(File file, List<int> data) async {
  final parent = file.absolute.parent;
  await parent.create(recursive: true);
  // A previous interrupted write or another writer must never share the temp file.
  final staging = await parent.createTemp('.auralis-write-');
  try {
    final temporary = File(p.join(staging.path, 'pending'));
    await temporary.writeAsBytes(data, flush: true);
    await temporary.rename(file.absolute.path);
  } finally {
    try {
      await staging.delete(recursive: true);
    } on FileSystemException {
      // Cleanup must preserve the result of the write or rename.
    }
  }
}

class AppSettings {
  AppSettings(this.file, {this.application}) {
    videoPlayback = _videoPlayback;
  }
  final File file;
  final NativeApplication? application;
  static const backupVideo = '_videoPlayback';
  static const backupVisualizer = '_musicVisualizer';
  static const backupHiddenMusicChannels = '_hiddenMusicChannelIds';
  static const backupHiddenVideoChannels = '_hiddenVideoChannelIds';
  // Retain the previous state for existing local storage scopes and upgrades.
  Map<String, dynamic> syncState = {};
  void Function(Map<String, dynamic>)? captureSync;
  void Function()? Function()? prepareSyncCheckpoint;
  void Function(String, String)? renameSyncPlaylist;
  final portableMedia = <String, Map<String, dynamic>>{};
  int catalogueEditsRevision = 0;
  int syncedQueueRevision = 0;
  final localMediaLinks = <String, String>{};

  void applyPortableVisualizer(Map<String, dynamic> visualizer) {
    final updated = MusicVisualizerSettings.fromJson(visualizer);
    musicVisualizer
      ..spectrum = updated.spectrum
      ..palette = updated.palette
      ..preset = updated.preset
      ..cycle = updated.cycle
      ..songMotion = updated.songMotion
      ..fps = updated.fps
      ..cycleSeconds = updated.cycleSeconds;
  }

  String? lastSeenRelease;
  bool setupComplete = false;
  AppInterface defaultInterface = AppInterface.music;
  int? videoChannelId;
  final hiddenMusicChannelIds = <int>{};
  final hiddenVideoChannelIds = <int>{};
  VideoPlaybackData _videoPlayback = VideoPlaybackData();
  VideoPlaybackData get videoPlayback => _videoPlayback;
  set videoPlayback(VideoPlaybackData value) {
    _videoPlayback = value
      ..localMediaLinks = localMediaLinks
      ..portableMedia = portableMedia;
  }

  MusicVisualizerSettings musicVisualizer = MusicVisualizerSettings();
  bool reducedMotion = false;
  bool preloadNextVideo = true;
  bool automaticUpdates = true;
  double volume = 70;
  bool automaticLyrics = true, automaticTranslation = true;
  bool autoMix = false;
  AppNavigationStyle navigationStyle = AppNavigationStyle.fullWidth;
  double navigationRadius = 28;
  LyricsSource lyricsFirst = LyricsSource.lrclib;
  LyricsSource? lyricsFallback = LyricsSource.lyricsOvh;
  TranslationSource translationFirst = TranslationSource.google;
  TranslationSource? translationFallback = TranslationSource.myMemory;
  TranslationDirection translationDirection =
      TranslationDirection.japaneseEnglish;
  static const defaultLibrarySort = LibrarySort.title;
  LibrarySort librarySort = defaultLibrarySort;
  LibraryScrollDirection libraryScrollDirection = LibraryScrollDirection.vertical;
  List<MusicChat> selectedChannels = [];
  Iterable<MusicChat> get musicChannels => selectedChannels.where(
    (channel) => !hiddenMusicChannelIds.contains(channel.id),
  );
  String? nativeMusicCollectionScope, nativeMusicCollectionMirror;
  Set<String> favoriteIds = {};
  Map<String, List<String>> playlists = {};
  final playlistPhotos = PlaylistPhotos();
  String get musicPhotoScope =>
      syncState['scope'] is String ? syncState['scope'] as String : 'local';
  List<String> recentIds = [];
  PlaybackRepeat repeatMode = PlaybackRepeat.off;
  ListeningStats listening = ListeningStats();

  static List<String> _ids(Object? value, int limit) => value is List
      ? value
            .whereType<String>()
            .where((id) => id.isNotEmpty && id.length <= 200)
            .toSet()
            .take(limit)
            .toList()
      : [];

  Future<void> _saving = Future.value();
  String? _writtenDigest;

  Future<void> load() async {
    _writtenDigest = null;
    if (!await file.exists()) {
      _adoptPreferences(null);
      return;
    }
    final json =
        await decodeJsonBytes(await file.readAsBytes()) as Map<String, dynamic>;
    final collectionScope = json['_nativeMusicCollectionScope'];
    final collectionMirror = json['_nativeMusicCollectionMirror'];
    nativeMusicCollectionScope = collectionScope is String ? collectionScope : null;
    nativeMusicCollectionMirror = collectionMirror is String ? collectionMirror : null;
    musicVisualizer = MusicVisualizerSettings.fromJson(
      json['_musicVisualizer'],
    );
    videoPlayback = VideoPlaybackData.fromJson(json['_videoPlayback']);
    playlistPhotos.load(json['_playlistPhotos']);
    applyJson(json);
    reducedMotion = json['_reduceAnimations'] == true;
    preloadNextVideo = json['_preloadNextVideo'] != false;
    final hiddenMusicChannels = json['_hiddenMusicChannelIds'];
    hiddenMusicChannelIds.clear();
    if (hiddenMusicChannels is List) {
      hiddenMusicChannelIds.addAll(hiddenMusicChannels.whereType<int>());
    }
    final hiddenChannels = json['_hiddenVideoChannelIds'];
    hiddenVideoChannelIds.clear();
    if (hiddenChannels is List) {
      hiddenVideoChannelIds.addAll(hiddenChannels.whereType<int>());
    }
    syncState = json['_sync'] is Map<String, dynamic>
        ? json['_sync'] as Map<String, dynamic>
        : {};
    if (json['_localMediaLinks'] case final Map links) {
      for (final entry in links.entries) {
        if (entry.key is String && entry.value is String) {
          localMediaLinks[entry.key as String] = entry.value as String;
        }
      }
    }
    if (json['_portableMedia'] case final Map<String, dynamic> entries) {
      portableMedia.addAll({
        for (final entry in entries.entries)
          if (entry.value is Map<String, dynamic>)
            entry.key: entry.value as Map<String, dynamic>,
      });
    }
    lastSeenRelease = json['_lastSeenRelease'] as String?;
    // Existing installations keep their library; only a fresh install starts setup.
    setupComplete = json['_setupComplete'] != false;
    _adoptPreferences(json);
  }

  Map<String, dynamic> _diskJson(Map<String, dynamic> snapshot) => {
    if (nativeMusicCollectionScope != null)
      '_nativeMusicCollectionScope': nativeMusicCollectionScope,
    if (nativeMusicCollectionMirror != null)
      '_nativeMusicCollectionMirror': nativeMusicCollectionMirror,
    ...snapshot,
    '_sync': syncState,
    '_portableMedia': portableMedia,
    '_localMediaLinks': localMediaLinks,
    '_hiddenMusicChannelIds': hiddenMusicChannelIds.toList(),
    '_hiddenVideoChannelIds': hiddenVideoChannelIds.toList(),
    '_videoPlayback': videoPlayback.toJson(),
    '_musicVisualizer': musicVisualizer.toJson(),
    '_playlistPhotos': playlistPhotos.toJson(),
    '_lastSeenRelease': lastSeenRelease,
    '_setupComplete': setupComplete,
    '_reduceAnimations': reducedMotion,
    '_preloadNextVideo': preloadNextVideo,
  };

  void applyJson(Map<String, dynamic> json, {Set<String>? syncFields}) {
    bool apply(String field) =>
        syncFields == null || syncFields.contains(field);
    if (syncFields == null) {
      videoPlayback.applyTelegramActivity(json[TelegramVideoActivity.key]);
      videoPlayback.applyWatchingStats(json[VideoWatchingStats.key]);
    }
    if (apply('listening')) {
      listening = ListeningStats.fromJson(json['listening']);
    }
    automaticUpdates = json['automaticUpdates'] != false;
    volume = (json['volume'] as num? ?? 70).toDouble().clamp(0, 100);
    automaticLyrics = json['automaticLyrics'] != false;
    autoMix = json['autoMix'] == true;
    automaticTranslation = json['automaticTranslation'] != false;
    defaultInterface = AppInterface.values.firstWhere(
      (mode) => mode.name == json['defaultInterface'],
      orElse: () => AppInterface.music,
    );
    videoChannelId = json['videoChannelId'] is int
        ? json['videoChannelId'] as int
        : null;
    navigationStyle = AppNavigationStyle.values.firstWhere(
      (v) => v.name == json['navigationStyle'],
      orElse: () => AppNavigationStyle.fullWidth,
    );
    final radius = json['navigationRadius'];
    navigationRadius = radius is num && radius.isFinite
        ? radius.toDouble().clamp(0, 40)
        : 28;
    lyricsFirst = LyricsSource.values.firstWhere(
      (v) => v.name == json['lyricsFirst'],
      orElse: () => LyricsSource.lrclib,
    );
    lyricsFallback =
        json.containsKey('lyricsFallback') && json['lyricsFallback'] == null
        ? null
        : LyricsSource.values.firstWhere(
            (v) => v.name == json['lyricsFallback'],
            orElse: () => LyricsSource.lyricsOvh,
          );
    if (lyricsFallback == lyricsFirst) lyricsFallback = null;
    translationFirst = TranslationSource.values.firstWhere(
      (v) => v.name == json['translationFirst'],
      orElse: () => TranslationSource.google,
    );
    translationFallback =
        json.containsKey('translationFallback') &&
            json['translationFallback'] == null
        ? null
        : TranslationSource.values.firstWhere(
            (v) => v.name == json['translationFallback'],
            orElse: () => TranslationSource.myMemory,
          );
    if (translationFallback == translationFirst) translationFallback = null;
    translationDirection =
        TranslationDirection.fromName(json['translationDirection']) ??
        TranslationDirection.japaneseEnglish;
    librarySort = LibrarySort.values.firstWhere(
      (value) => value.name == json['librarySort'],
      orElse: () => defaultLibrarySort,
    );
    libraryScrollDirection = json['libraryScrollDirection'] == 'horizontal'
        ? LibraryScrollDirection.horizontal
        : LibraryScrollDirection.vertical;
    if (apply('favoriteIds')) {
      favoriteIds = _ids(
        json['favoriteIds'],
        json['favoriteIds'] is List ? (json['favoriteIds'] as List).length : 0,
      ).toSet();
    }
    if (apply('recentIds')) recentIds = _ids(json['recentIds'], 100);
    repeatMode = PlaybackRepeat.values.firstWhere(
      (value) => value.name == json['repeatMode'],
      orElse: () => PlaybackRepeat.off,
    );
    if (apply('playlists')) {
      final previousPlaylists = playlists;
      playlists = {};
      final saved = json['playlists'];
      if (saved is Map) {
        final names = <String>{};
        for (final entry in saved.entries) {
          final name = entry.key;
          if (name is String &&
              name.trim().isNotEmpty &&
              name.length <= 60 &&
              names.add(name.trim().toLowerCase())) {
            final key = name.trim();
            final ids = _ids(
              entry.value,
              entry.value is List ? (entry.value as List).length : 0,
            );
            final previous = previousPlaylists[key];
            // An unchanged sync snapshot must not invalidate a pending photo edit.
            playlists[key] =
                previous != null &&
                    previous.length == ids.length &&
                    Iterable<int>.generate(ids.length)
                        .every((index) => previous[index] == ids[index])
                ? previous
                : ids;
          }
        }
      }
    }
    if (apply('selectedChannels')) {
      selectedChannels = [
        for (final entry in (json['selectedChannels'] as List? ?? []))
          if (entry is Map && entry['id'] is int && entry['title'] is String)
            MusicChat(entry['id'] as int, entry['title'] as String),
      ];
    }
  }

  Map<String, dynamic> toJson() => {
    // Keep the legacy backup field. Animation settings are device-specific.
    'reducedMotion': false,
    'automaticUpdates': automaticUpdates,
    'volume': volume,
    'automaticLyrics': automaticLyrics,
    'autoMix': autoMix,
    'automaticTranslation': automaticTranslation,
    'lyricsFirst': lyricsFirst.name,
    'lyricsFallback': lyricsFallback?.name,
    'translationFirst': translationFirst.name,
    'translationFallback': translationFallback?.name,
    'translationDirection': translationDirection.name,
    'defaultInterface': defaultInterface.name,
    'videoChannelId': videoChannelId,
    'navigationStyle': navigationStyle.name,
    'navigationRadius': navigationRadius,
    'librarySort': librarySort.name,
    'libraryScrollDirection': libraryScrollDirection.name,
    'favoriteIds': favoriteIds.toList(),
    'playlists': playlists,
    'recentIds': recentIds,
    TelegramVideoActivity.key: videoPlayback.telegramActivity(),
    VideoWatchingStats.key: videoPlayback.watchingStats(),
    'repeatMode': repeatMode.name,
    'listening': listening.toJson(),
    'selectedChannels': [
      for (final channel in selectedChannels)
        {'id': channel.id, 'title': channel.title},
    ],
  };

  Future<void> replaceSnapshot(
    Map<String, dynamic> snapshot,
    List<int> recovery,
  ) {
    final next = _saving.then((_) async {
      final disk = _diskJson(snapshot);
      final video = snapshot[backupVideo];
      if (video is Map<String, dynamic>) {
        disk[backupVideo] = {...videoPlayback.toJson(), ...video};
      }
      for (final key in [
        backupVisualizer,
        backupHiddenMusicChannels,
        backupHiddenVideoChannels,
      ]) {
        if (snapshot.containsKey(key)) disk[key] = snapshot[key];
      }
      await atomicWrite(
        File('${file.parent.path}/auralis-before-restore.json'),
        recovery,
      );
      await atomicWrite(file, utf8.encode(jsonEncode(disk)));
      _writtenDigest = null;
      if (video is Map<String, dynamic>) {
        final onRemoveHistory = videoPlayback.onRemoveSyncHistory;
        videoPlayback = VideoPlaybackData.fromJson(disk[backupVideo])
          ..onRemoveSyncHistory = onRemoveHistory;
      }
      if (snapshot.containsKey(backupVisualizer)) {
        musicVisualizer = MusicVisualizerSettings.fromJson(
          disk[backupVisualizer],
        );
      }
      if (snapshot[backupHiddenMusicChannels] case final List ids) {
        hiddenMusicChannelIds
          ..clear()
          ..addAll(ids.whereType<int>());
      }
      if (snapshot[backupHiddenVideoChannels] case final List ids) {
        hiddenVideoChannelIds
          ..clear()
          ..addAll(ids.whereType<int>());
      }
      applyJson(snapshot);
      _publishPreferences();
    });
    _saving = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<void> save() => _save(captureChanges: true);

  Future<void> saveSyncCommit() => _save(captureChanges: false);

  static const _preferenceKeys = <String, String>{
    'volume': 'volume',
    'repeat': 'repeatMode',
    'automatic_lyrics': 'automaticLyrics',
    'automatic_translation': 'automaticTranslation',
    'preload_video': '_preloadNextVideo',
    'reduced_motion': '_reduceAnimations',
    'automatic_updates': 'automaticUpdates',
    'auto_mix': 'autoMix',
    'lyrics_first': 'lyricsFirst',
    'lyrics_fallback': 'lyricsFallback',
    'translation_first': 'translationFirst',
    'translation_fallback': 'translationFallback',
    'translation_direction': 'translationDirection',
    'default_interface': 'defaultInterface',
    'navigation_style': 'navigationStyle',
    'navigation_radius': 'navigationRadius',
    'library_sort': 'librarySort',
    'library_scroll_direction': 'libraryScrollDirection',
    'video_channel_id': 'videoChannelId',
  };
  static const _preferenceMirrorKey = '_rustPreferenceMirror';

  Map<String, Object?> _nativePreferences() => {
    'volume': volume,
    'repeat': repeatMode.name,
    'automatic_lyrics': automaticLyrics,
    'automatic_translation': automaticTranslation,
    'preload_video': preloadNextVideo,
    'reduced_motion': reducedMotion,
    'automatic_updates': automaticUpdates,
    'auto_mix': autoMix,
    'lyrics_first': lyricsFirst.name,
    'lyrics_fallback': lyricsFallback?.name,
    'translation_first': translationFirst.name,
    'translation_fallback': translationFallback?.name,
    'translation_direction': translationDirection.name,
    'default_interface': defaultInterface.name,
    'navigation_style': navigationStyle.name,
    'navigation_radius': navigationRadius,
    'library_sort': librarySort.name,
    'library_scroll_direction': libraryScrollDirection.name,
    'video_channel_id': videoChannelId,
  };

  void _adoptPreferences(Map<String, dynamic>? legacy) {
    final core = application;
    if (core == null) return;
    if (!core.supportsProduction) {
      _publishPreferences();
      return;
    }
    final restored = core.command({
      'op': 'adopt_preferences',
      'legacy': legacy == null ? null : _nativePreferences(),
      'mirror': legacy?[_preferenceMirrorKey] is String
          ? legacy![_preferenceMirrorKey]
          : null,
    });
    if (restored == null) return;
    applyJson({
      for (final entry in _preferenceKeys.entries)
        entry.value: restored[entry.key],
    }, syncFields: {});
    reducedMotion = restored['reduced_motion'] == true;
    preloadNextVideo = restored['preload_video'] != false;
  }

  Map<String, dynamic>? _publishPreferences() => application?.command({
    'op': 'set_preferences',
    'preferences': _nativePreferences(),
  });

  double applyVolume(double value) {
    final next = application?.command({'op': 'set_volume', 'volume': value});
    volume = (next?['volume'] as num?)?.toDouble() ?? value.clamp(0.0, 100.0);
    return volume;
  }

  Future<void> _save({required bool captureChanges}) {
    final shared = _publishPreferences();
    final snapshot = toJson();
    if (captureChanges) captureSync?.call(snapshot);
    final checkpoint = prepareSyncCheckpoint?.call();
    final payload = _diskJson(snapshot);
    final receipt = shared == null
        ? null
        : application?.query({'op': 'preference_mirror'})?['mirror'];
    if (receipt case final String mirror) {
      payload[_preferenceMirrorKey] = mirror;
    }
    // Sending an isolate message copies the snapshot before returning to the
    // caller. Large histories encode and hash away from Flutter's UI isolate.
    final large =
        listening.tracks.length +
            listening.days.length +
            playlists.values.fold<int>(0, (n, ids) => n + ids.length) +
            (syncState['records'] is Map
                ? (syncState['records'] as Map).length
                : 0) +
            ((syncState['mergeJournalV1'] as Map?)?['records'] is Map
                ? (((syncState['mergeJournalV1'] as Map)['records']) as Map)
                      .length
                : 0) +
            videoPlayback.history.length +
            videoPlayback.positions.length >=
        200;
    final encoding = large
        ? _encodeLargeSettings(payload)
        : Future.value(_encodeSettings(payload));
    // Observe failures immediately even when an earlier write is still pending.
    final encoded = encoding.then<_EncodingResult>(
      (value) => (value, null),
      onError: (Object error, StackTrace stack) => (null, (error, stack)),
    );
    // Preserve every distinct snapshot and the existing save/flush ordering.
    final next = _saving.then((_) async {
      final (value, failure) = await encoded;
      if (failure != null) Error.throwWithStackTrace(failure.$1, failure.$2);
      final (data, digest) = value!;
      if (digest != _writtenDigest || !await file.exists()) {
        await atomicWrite(file, data);
        _writtenDigest = digest;
      }
      checkpoint?.call();
    });
    _saving = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }
}

typedef _EncodedSettings = (Uint8List, String);
typedef _EncodingResult = (_EncodedSettings?, (Object, StackTrace)?);

_EncodedSettings _encodeSettings(Map<String, dynamic> payload) {
  final bytes = Uint8List.fromList(utf8.encode(jsonEncode(payload)));
  return (bytes, sha256.convert(bytes).toString());
}

// Keep the spawn closure outside AppSettings so it cannot capture the instance,
// queued futures, hooks or native credential buffers through a shared context.
Future<_EncodedSettings> _encodeLargeSettings(Map<String, dynamic> payload) =>
    Isolate.run(() => _encodeSettings(payload));
