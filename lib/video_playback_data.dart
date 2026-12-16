import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

import 'models.dart';
import 'native/library_queue.dart';
import 'listening.dart' show listeningDate;
import 'video_episode_title.dart';
import 'video_gesture_options.dart';

export 'video_gesture_options.dart';

class VideoSource {
  const VideoSource.telegram(Track track)
    : telegram = track,
      device = null,
      uri = null,
      name = null,
      runtime = Duration.zero;
  const VideoSource.file(this.uri, this.name, {this.runtime = Duration.zero})
    : telegram = null, device = null;
  VideoSource.device(Track track)
    : telegram = null, device = track, uri = track.localUri,
      name = track.title, runtime = track.duration;

  final Track? telegram;
  final Track? device;
  Track? get _indexedTrack => telegram ?? device;
  final Uri? uri;
  final String? name;
  final Duration runtime;

  String get title => telegram?.title ?? name ?? 'Video';
  String displayTitle({String? series}) =>
      formatVideoTitle(title, series: series, channel: telegram?.source);
  Duration get duration => telegram?.duration ?? runtime;
  bool get canPlay => device != null
      ? uri != null && _isLocalVideoUri(uri!, title)
      : telegram != null && telegram!.localUri == null;
  bool get _validHistorySource =>
      canPlay || (uri != null && _isLocalVideoUri(uri!, title));
  String get id => telegram != null
      ? 'telegram:${telegram!.id}'
      : 'file:${sha256.convert(utf8.encode(uri.toString()))}';

  String? get channelId {
    final message = telegram?.id;
    return message != null && TelegramVideoActivity.isMessage(message)
        ? message.split(':').first
        : null;
  }

  Map<String, Object?> toJson() => {
    'title': title,
    if (telegram case final Track track) ...{
      'message': track.id,
      'channel': track.source,
      if (track.originalFilename != null) 'filename': track.originalFilename,
    },
    if (uri case final Uri uri) 'uri': uri.toString(),
  };

  static VideoSource? restore(Object? raw) {
    if (raw is! Map || raw['title'] is! String) return null;
    final title = raw['title'] as String;
    if (raw['message'] case final String id
        when RegExp(r'^-?\d+:\d+$').hasMatch(id)) {
      return VideoSource.telegram(
        Track(
          id: id,
          title: title,
          artist: '',
          source: raw['channel'] is String
              ? raw['channel'] as String
              : 'Telegram',
          originalFilename: raw['filename'] is String
              ? raw['filename'] as String
              : null,
        ),
      );
    }
    if (raw['uri'] case final String value when value.length <= 8192) {
      final uri = Uri.tryParse(value);
      if (uri != null && _isLocalVideoUri(uri, title)) {
        return VideoSource.file(uri, title);
      }
    }
    return null;
  }

  static bool _isLocalVideoUri(Uri uri, String title) {
    final playlist = RegExp(r'\.m3u8?$', caseSensitive: false);
    if (uri.userInfo.isNotEmpty ||
        playlist.hasMatch(uri.path) ||
        playlist.hasMatch(title)) {
      return false;
    }
    return switch (uri.scheme) {
      'file' =>
        uri.path.isNotEmpty && (uri.host.isEmpty || uri.host == 'localhost'),
      'content' => uri.host.isNotEmpty,
      _ => false,
    };
  }
}

/// Freezes track references and order before Library changes its live maps.
class VideoTrackQueue extends ListBase<VideoSource> {
  VideoTrackQueue(
    Iterable<Track> tracks, {
    this.onDevice = false,
    this.followsLibraryOrder = false,
  }) : tracks = tracks is RepositoryQueue ? tracks : List.unmodifiable(tracks);

  final List<Track> tracks;
  final bool onDevice;
  final bool followsLibraryOrder;
  RepositoryQueue? get repository =>
      tracks is RepositoryQueue ? tracks as RepositoryQueue : null;

  @override
  int get length => tracks.length;

  @override
  VideoSource operator [](int index) => onDevice
      ? VideoSource.device(tracks[index])
      : VideoSource.telegram(tracks[index]);

  @override
  set length(int value) => throw UnsupportedError('Fixed playback snapshot.');

  @override
  void operator []=(int index, VideoSource value) =>
      throw UnsupportedError('Fixed playback snapshot.');
}

/// File-reference refreshes touch only the changed entries. The mutable
/// queue needed for explicit reorder and removal is created on the first edit.
class VideoSessionQueue {
  VideoSessionQueue(List<VideoSource> sources) {
    reset(sources);
  }

  late List<VideoSource> _sources;
  late bool _usesTrackIdentity;
  final _replacements = <int, VideoSource>{};

  int get length => _sources.length;
  VideoSource operator [](int index) => _replacements[index] ?? _sources[index];

  void operator []=(int index, VideoSource source) {
    RangeError.checkValidIndex(index, _sources);
    if (_native case final queue?) {
      if (source._indexedTrack case final track?) queue[index] = track;
    } else if (_sources is VideoTrackQueue) {
      _replacements[index] = source;
    } else {
      _sources[index] = source;
    }
  }

  void reset(List<VideoSource> sources) {
    _usesTrackIdentity = sources is VideoTrackQueue;
    _sources = _usesTrackIdentity ? sources : List<VideoSource>.of(sources);
    _replacements.clear();
  }

  List<VideoSource> _editable() {
    if (_sources is VideoTrackQueue) {
      _sources = List<VideoSource>.generate(length, (index) => this[index]);
      _replacements.clear();
    }
    return _sources;
  }

  RepositoryQueue? get _native => switch (_sources) {
    VideoTrackQueue queue => queue.repository,
    _ => null,
  };

  int? applyLibraryOrder(List<Track> tracks, int selected) {
    final sources = _sources;
    final queue = _native;
    if (sources is! VideoTrackQueue ||
        !sources.followsLibraryOrder ||
        queue == null) {
      return null;
    }
    if (!queue.change('queue_select', {
      'position': selected,
    }, invalidate: false)) {
      return null;
    }
    return queue.change('queue_order_ids', {
          'ids': [for (final track in tracks) track.id],
        })
        ? queue.selected
        : null;
  }

  bool get hasNativeOrder => _native != null;

  int indexWhere(bool Function(VideoSource) match) {
    for (var i = 0; i < length; i++) {
      if (match(this[i])) return i;
    }
    return -1;
  }

  int indexOf(VideoSource source) {
    if (_native case final queue?) {
      final id = source._indexedTrack?.id;
      if (id == null) return -1;
      return queue.command('queue_find', {'id': id})?['position'] as int? ?? -1;
    }
    if (_sources is! VideoTrackQueue) {
      final index = _sources.indexOf(source);
      if (index >= 0 || !_usesTrackIdentity) return index;
    }
    if (_sources case final VideoTrackQueue original
        when _replacements.isEmpty && source.telegram != null) {
      return original.tracks.indexOf(source.telegram!);
    }
    return indexWhere(
      (entry) =>
          identical(entry, source) ||
          (source.telegram != null &&
              identical(entry.telegram, source.telegram)),
    );
  }

  bool any(bool Function(VideoSource) match) => indexWhere(match) != -1;
  void sort(int Function(VideoSource, VideoSource) compare) =>
      _editable().sort(compare);
  bool move(int from, int to) {
    if (_native case final queue?) {
      return queue.change('queue_move', {'from': from, 'to': to});
    }
    final entries = _editable();
    entries.insert(to, entries.removeAt(from));
    return true;
  }

  bool removeByPosition(int index) {
    if (_native case final queue?) {
      return queue.change('queue_remove', {'position': index});
    }
    _editable().removeAt(index);
    return true;
  }

  VideoSource removeAt(int index) {
    final source = this[index];
    if (!removeByPosition(index)) throw StateError('Could not remove video.');
    return source;
  }

  void insert(int index, VideoSource source) {
    if (_native case final queue?) {
      final track = source._indexedTrack;
      if (track == null ||
          !queue.change('queue_insert', {
            'position': index,
            'track': RepositoryQueue.record(track),
          })) {
        throw StateError('Could not insert video.');
      }
    } else {
      _editable().insert(index, source);
    }
  }

  void remove(VideoSource source) {
    final index = indexOf(source);
    if (index >= 0) removeByPosition(index);
  }


}

class VideoHistoryEntry {
  const VideoHistoryEntry(this.source, this.playedAt);
  final VideoSource source;
  final DateTime playedAt;
}

class VideoWatchingStats {
  static const key = 'videoWatching';
  static const sources = ['telegram', 'local'];
  static const maxCounter = 1 << 42;
  static final _id = RegExp(r'^[a-f0-9]{32}$');

  static bool isId(Object? value) => value is String && _id.hasMatch(value);

  static bool isCounter(Object? value) {
    bool valid(Object? n) => n is int && n >= 0 && n <= maxCounter;
    return value is Map &&
        value.length == 3 &&
        sources.contains(value['source']) &&
        valid(value['milliseconds']) &&
        valid(value['plays']);
  }

  static String newId() {
    final random = math.Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }
}

class TelegramVideoActivity {
  static const key = 'videoActivity';
  static const recentLimit = 300;
  static const watchedLimit = 50000;
  static final _message = RegExp(r'^-?\d{1,19}:\d{1,19}$');

  static bool isMessage(Object? id) => id is String && _message.hasMatch(id);

  static bool isRecent(Object? value) =>
      value is Map &&
      value.length == 4 &&
      value['title'] is String &&
      (value['title'] as String).length <= 512 &&
      value['channel'] is String &&
      (value['channel'] as String).length <= 256 &&
      value['openedAt'] is int &&
      (value['openedAt'] as int) >= 0 &&
      (value['openedAt'] as int) <= 8640000000000000 &&
      value['position'] is int &&
      (value['position'] as int) >= 0 &&
      (value['position'] as int) <= 31536000000;

  static void validate(Object? value) {
    if (value is! Map || value.length != 2) {
      throw const FormatException('Invalid video activity.');
    }
    final recent = value['recent'];
    final watched = value['watched'];
    if (recent is! Map ||
        recent.length > recentLimit ||
        recent.entries.any(
          (entry) => !isMessage(entry.key) || !isRecent(entry.value),
        ) ||
        watched is! List ||
        watched.length > watchedLimit ||
        watched.any((id) => !isMessage(id)) ||
        watched.toSet().length != watched.length) {
      throw const FormatException('Invalid video activity.');
    }
  }
}

class VideoBookmark {
  const VideoBookmark(this.position, this.name);
  final Duration position;
  final String name;
}

class VideoSkipSegment {
  const VideoSkipSegment(this.start, this.end, this.label);

  final Duration start, end;
  final String label;

  bool contains(Duration position) => position >= start && position < end;

  String get buttonLabel {
    final name = videoSkipChapterLabel(label) ?? label.trim();
    return 'Skip ${name.isEmpty ? 'segment' : name}';
  }
}

/// Recognize named sections, never guess timings from a file name or length.
/// Word boundaries keep OP/ED from matching Operation, Education, etc.
String? videoSkipChapterLabel(String name) {
  var title = name.trim();
  title = title.replaceFirst(
    RegExp(r'^(?:chapter\s+)?\d{1,3}\s*[.:\-–—]\s*', caseSensitive: false),
    '',
  );
  title = title.replaceFirst(RegExp(r'^[\[(]\s*'), '');
  const boundary = r'(?:$|[\s:;.,_/\-–—()\[\]])';
  bool starts(String pattern) =>
      RegExp('^(?:$pattern)$boundary', caseSensitive: false).hasMatch(title);
  if (starts(r'(?:nc)?op(?:\s*#?\d{1,2})?|opening|オープニング')) {
    return 'Opening';
  }
  if (starts(r'(?:nc)?ed(?:\s*#?\d{1,2})?|ending|end|エンディング')) {
    return 'Ending';
  }
  if (starts(r'intro(?:duction)?')) return 'Intro';
  if (starts(r'outro|outtro') ||
      RegExp(
        r'^outer(?:$|[\]\):\-–—]|\s+credits?\b)',
        caseSensitive: false,
      ).hasMatch(title)) {
    return 'Outro';
  }
  if (starts(r'recap|previously\s+on')) return 'Recap';
  if (starts(r'credits?')) return 'Credits';
  if (starts(r'(?:next\s+episode\s+)?preview')) return 'Preview';
  return null;
}

List<VideoSkipSegment> videoChapterSegments(
  List<VideoBookmark> chapters,
  Duration duration,
) {
  if (duration <= Duration.zero) return const [];
  final byTime = <Duration, List<VideoBookmark>>{};
  for (final chapter in chapters) {
    if (chapter.position >= Duration.zero && chapter.position <= duration) {
      byTime.putIfAbsent(chapter.position, () => []).add(chapter);
    }
  }
  final times = byTime.keys.toList()..sort();
  return [
    for (var i = 0; i < times.length; i++)
      // Conflicting names at the same timestamp are not reliable skip metadata.
      if (times[i] < duration &&
          videoSkipChapterLabel(byTime[times[i]]!.first.name) != null &&
          byTime[times[i]]!.every(
            (chapter) =>
                videoSkipChapterLabel(chapter.name) ==
                videoSkipChapterLabel(byTime[times[i]]!.first.name),
          ))
        VideoSkipSegment(
          times[i],
          i + 1 < times.length ? times[i + 1] : duration,
          byTime[times[i]]!.first.name.trim(),
        ),
  ];
}

/// Saved/manual/AniSkip ranges take precedence over derived chapter ranges.
/// Return the existing object so hidden HUDs only rebuild on segment changes.
VideoSkipSegment? videoActiveSkipSegment(
  List<VideoSkipSegment> saved,
  List<VideoSkipSegment> chapters,
  Duration position,
  Duration duration,
) {
  if (duration <= Duration.zero || position < Duration.zero) return null;
  bool valid(VideoSkipSegment segment) =>
      segment.start >= Duration.zero &&
      segment.end > segment.start &&
      segment.end <= duration;
  for (final source in [saved, chapters]) {
    for (final segment in source.reversed) {
      if (valid(segment) &&
          segment.contains(position) &&
          (identical(source, saved) ||
              !saved.any(
                (override) =>
                    valid(override) &&
                    override.start < segment.end &&
                    segment.start < override.end,
              ))) {
        return segment;
      }
    }
  }
  return null;
}

class VideoCommand {
  const VideoCommand(this.label, this.args);

  final String label;
  final List<String> args;

  static List<String> parse(String input) {
    final value = jsonDecode(input);
    if (value is! List ||
        value.isEmpty ||
        value.length > 32 ||
        value.any(
          (arg) =>
              arg is! String ||
              arg.length > 2048 ||
              arg.contains(String.fromCharCode(0)),
        )) {
      throw const FormatException('Enter a JSON array of command arguments.');
    }
    final args = value.cast<String>();
    if (args.first.trim().isEmpty ||
        const {
          'quit',
          'quit-watch-later',
          'loadfile',
          'loadlist',
          'audio-add',
          'stop',
        }.contains(args.first) ||
        args.first.startsWith('playlist-')) {
      throw const FormatException(
        'Use the player queue to open or close videos.',
      );
    }
    return args;
  }
}

enum VideoControl {
  decoder('Decoder'),
  audio('Audio tracks'),
  subtitles('Subtitles'),
  lock('Lock controls'),
  orientation('Orientation'),
  speed('Playback speed'),
  queue('Now playing queue'),
  zoom('Video size and zoom'),
  screenshot('Save video frame'),
  fullscreen('Fullscreen'),
  pip('Picture in picture'),
  skipBack('Seek backward'),
  skipForward('Seek forward'),
  stats('Playback information'),
  skipSegments('Skip segments'),
  customOne('Custom button 1'),
  customTwo('Custom button 2'),
  customThree('Custom button 3');

  const VideoControl(this.label);
  final String label;
}

enum VideoControlZone {
  topStart('Top left', [], []),
  topEnd(
    'Top right',
    [VideoControl.decoder, VideoControl.audio, VideoControl.subtitles],
    [VideoControl.decoder, VideoControl.audio, VideoControl.subtitles],
  ),
  bottomStart(
    'Bottom left',
    [VideoControl.lock, VideoControl.orientation, VideoControl.speed],
    [VideoControl.lock, VideoControl.orientation, VideoControl.speed],
  ),
  bottomEnd(
    'Bottom right',
    [VideoControl.queue, VideoControl.zoom, VideoControl.fullscreen],
    [
      VideoControl.queue,
      VideoControl.zoom,
      VideoControl.screenshot,
      VideoControl.fullscreen,
    ],
  );

  const VideoControlZone(this.label, this.portrait, this.landscape);
  final String label;
  final List<VideoControl> portrait, landscape;
  int get limit => this == topStart || this == topEnd ? 3 : 5;
}

enum VideoControlAnimation {
  standard('Default'),
  elastic('Elastic bounce'),
  scale('Cinematic scale'),
  slide('Slide up'),
  fade('Minimal fade');

  const VideoControlAnimation(this.label);
  final String label;
}

enum VideoHdrProfile {
  off('Automatic / Off'),
  pq('BT.2100 PQ'),
  hlg('BT.2100 HLG'),
  gamut('BT.2020 gamut mapping'),
  linear('Linear HDR');

  const VideoHdrProfile(this.label);
  final String label;
}

class VideoTrackChoice {
  const VideoTrackChoice(this.id, this.title, this.language);

  final String id;
  final String? title, language;

  static VideoTrackChoice? fromJson(Object? json) {
    if (json is! Map || json['id'] is! String) return null;
    final id = json['id'] as String;
    if (id != 'no' && int.tryParse(id) == null) return null;
    String? label(Object? value) =>
        value is String && value.length <= 512 ? value : null;
    return VideoTrackChoice(id, label(json['title']), label(json['language']));
  }

  Map<String, Object?> toJson() => {
    'id': id,
    if (title != null) 'title': title,
    if (language != null) 'language': language,
  };
}

class VideoChannelSettings {
  VideoTrackChoice? audio, subtitles;
  double? volume, brightness, pictureBrightness;

  static VideoChannelSettings? fromJson(Object? json) {
    if (json is! Map) return null;
    double? level(Object? value, num min, num max) =>
        value is num && value.isFinite && value >= min && value <= max
        ? value.toDouble()
        : null;
    return VideoChannelSettings()
      ..audio = VideoTrackChoice.fromJson(json['audio'])
      ..subtitles = VideoTrackChoice.fromJson(json['subtitles'])
      ..volume = level(json['volume'], 0, 130)
      ..brightness = level(json['brightness'], .01, 1)
      ..pictureBrightness = level(json['pictureBrightness'], -100, 100);
  }

  Map<String, Object?> toJson() => {
    if (audio != null) 'audio': audio!.toJson(),
    if (subtitles != null) 'subtitles': subtitles!.toJson(),
    if (volume != null) 'volume': volume,
    if (brightness != null) 'brightness': brightness,
    if (pictureBrightness != null) 'pictureBrightness': pictureBrightness,
  };
}

class _PlaybackPositions extends MapBase<String, Duration> {
  _PlaybackPositions(this.changed);

  final void Function(String?) changed;
  final _values = <String, Duration>{};

  @override
  Iterable<String> get keys => _values.keys;

  @override
  bool containsKey(Object? key) => _values.containsKey(key);

  @override
  Duration? operator [](Object? key) => _values[key];

  @override
  void operator []=(String key, Duration value) {
    final previous = _values[key];
    _values[key] = value;
    if (previous != value && key.startsWith('telegram:')) {
      changed(key.substring('telegram:'.length));
    }
  }

  @override
  Duration? remove(Object? key) {
    final removed = _values.remove(key);
    if (removed != null && key is String && key.startsWith('telegram:')) {
      changed(key.substring('telegram:'.length));
    }
    return removed;
  }

  @override
  void clear() {
    if (_values.keys.any((key) => key.startsWith('telegram:'))) changed(null);
    _values.clear();
  }
}

class VideoPlaybackData {
  LibrarySort librarySort = LibrarySort.title;
  final history = <String, VideoHistoryEntry>{};
  final _watched = <String>{};
  final _watchedFiles = <String>{};
  final _watchingOrigins = <String, String>{};
  final _watching = <String, Map<String, dynamic>>{};
  final watchingDays = <String, Map<String, dynamic>>{};
  static final _localVideoId = RegExp(r'^file:[a-f0-9]{64}$');
  final channels = <String, VideoChannelSettings>{};
  final subtitleStyle = <String, String>{};
  bool snapshotSubtitles = true;
  String ambientMode = 'off';
  int _catalogueRevision = 0;
  int get catalogueRevision => _catalogueRevision;

  // A bounded journal lets a warm catalogue request just the media changed
  // since its last page. Bulk replacement tells readers to seed again.
  final _catalogueChanges = <String, int>{};
  int _catalogueFloor = 0;

  void _recordCatalogueChange(String? id) {
    final revision = ++_catalogueRevision;
    if (id == null) {
      _catalogueChanges.clear();
      _catalogueFloor = revision;
      return;
    }
    _catalogueChanges.remove(id);
    _catalogueChanges[id] = revision;
    if (_catalogueChanges.length > 512) {
      final oldest = _catalogueChanges.keys.first;
      _catalogueFloor = _catalogueChanges.remove(oldest)!;
    }
  }

  Iterable<String>? catalogueChangesSince(int revision) =>
      revision < _catalogueFloor || revision > _catalogueRevision
      ? null
      : _catalogueChanges.entries
            .where((entry) => entry.value > revision)
            .map((entry) => entry.key);

  late final Map<String, Duration> positions = _PlaybackPositions(
    _recordCatalogueChange,
  );
  Map<String, String> localMediaLinks = {};
  Map<String, Map<String, dynamic>> portableMedia = {};

  Duration? resumePosition(String id) {
    final fingerprint = localMediaLinks[id];
    final remote = portableMedia['localVideo']?['$fingerprint:position'];
    return remote is int ? Duration(milliseconds: remote) : positions[id];
  }

  void bindLocalMedia(String id, String fingerprint) {
    localMediaLinks[id] = fingerprint;
    final records = portableMedia.putIfAbsent('localVideo', () => {});
    if (positions[id] case final Duration local) {
      records.putIfAbsent('$fingerprint:position', () => local.inMilliseconds);
    }
    if (_watchedFiles.contains(id)) {
      records.putIfAbsent('$fingerprint:watched', () => true);
    }
  }

  final _runtimes = <String, (int, Duration)>{};
  final bookmarks = <String, List<VideoBookmark>>{};
  final skipSegments = <String, List<VideoSkipSegment>>{};
  final orientations = <String, String>{};
  final commands = <VideoControl, VideoCommand>{};
  final _controlLayouts = <String, List<VideoControl>>{};
  VideoControlAnimation animation = VideoControlAnimation.standard;
  bool transparentControls = false;

  String _zoneKey(VideoControlZone zone, bool wide) =>
      '${wide ? 'landscape' : 'portrait'}:${zone.name}';

  List<VideoControl> controls(VideoControlZone zone, {required bool wide}) =>
      _controlLayouts[_zoneKey(zone, wide)] ??
      (wide ? zone.landscape : zone.portrait);

  void setControls(
    VideoControlZone zone, {
    required bool wide,
    List<VideoControl>? controls,
  }) {
    final key = _zoneKey(zone, wide);
    if (controls == null) {
      _controlLayouts.remove(key);
    } else {
      _controlLayouts[key] = controls.toSet().take(zone.limit).toList();
    }
  }

  int seekSeconds = 10;
  bool gestures = true, strictDoubleTap = false;
  VideoGestureOptions gestureOptions = VideoGestureOptions();
  bool autoAdvance = true, background = false, autoPip = false;
  bool volumeBoost = false, autoplay = true;
  bool audioPitchCorrection = true;
  double defaultVideoSpeed = 1;
  bool autoSkip = false;
  bool gpuNext = false;
  bool matchRefreshRate = false;
  VideoHdrProfile hdrProfile = VideoHdrProfile.off;
  String mpvConfig = '', inputConfig = '';

  static const _limit = 300;

  static bool isSubtitleStyle(String name, String value) {
    final range = switch (name) {
      'sub-scale' || 'secondary-sub-scale' => (.4, 2.5),
      'sub-pos' || 'secondary-sub-pos' => (0.0, 100.0),
      'sub-border-size' => (0.0, 10.0),
      'sub-shadow-offset' => (0.0, 8.0),
      _ => null,
    };
    if (range != null) {
      final number = double.tryParse(value);
      return number != null && number >= range.$1 && number <= range.$2;
    }
    return switch (name) {
      'sub-ass-override' => const {'yes', 'force'}.contains(value),
      'sub-bold' || 'sub-italic' => const {'yes', 'no'}.contains(value),
      _ => false,
    };
  }

  void recordVideo(VideoSource source, {DateTime? at}) {
    if (!source._validHistorySource) return;
    history.remove(source.id);
    history[source.id] = VideoHistoryEntry(source, at ?? DateTime.now());
    final sameKind = history.values.where(
      (entry) => (entry.source.telegram != null) == (source.telegram != null),
    );
    if (source.telegram == null && sameKind.length > _limit) {
      history.remove(sameKind.first.source.id);
    }
  }

  int _watchingTotal(String field, {String? source}) => _watching.values
      .where((value) => source == null || value['source'] == source)
      .fold<int>(
        0,
        (total, value) => math.min(1 << 52, total + (value[field] as int)),
      );
  Duration get watchTime =>
      Duration(milliseconds: _watchingTotal('milliseconds'));
  int get videoPlays => _watchingTotal('plays');
  int get watchedCount {
    final portable = portableMedia['localVideo'] ?? const {};
    final shared = portable.entries
        .where((entry) => entry.key.endsWith(':watched') && entry.value == true)
        .length;
    final local = _watchedFiles
        .where((id) => !portable.containsKey('${localMediaLinks[id]}:watched'))
        .length;
    return _watched.length + shared + local;
  }

  ({int milliseconds, int plays}) watchingTotals({
    required bool telegram,
    String? fromDay,
  }) {
    final source = telegram ? 'telegram' : 'local';
    if (fromDay != null) {
      var milliseconds = 0, plays = 0;
      for (final entry in watchingDays.entries) {
        if (entry.key.substring(0, 10).compareTo(fromDay) < 0 ||
            entry.value['source'] != source) {
          continue;
        }
        milliseconds += entry.value['milliseconds'] as int;
        plays += entry.value['plays'] as int;
      }
      return (milliseconds: milliseconds, plays: plays);
    }
    return (
      milliseconds: _watchingTotal('milliseconds', source: source),
      plays: _watchingTotal('plays', source: source),
    );
  }

  void recordWatching(
    VideoSource source,
    Duration time, {
    required bool newPlay,
    DateTime? at,
  }) {
    final kind = source.telegram != null ? 'telegram' : 'local';
    final ms = time.inMilliseconds;
    _addWatching(kind, ms, newPlay ? 1 : 0);
    final id = _watchingOrigins[kind];
    if (id == null || (ms <= 0 && !newPlay)) return;
    final end = (at ?? DateTime.now()).toUtc();
    void add(DateTime date, int amount, int plays) {
      final key = '${listeningDate(date)}:$id';
      final value = watchingDays.putIfAbsent(
        key,
        () => {'source': kind, 'milliseconds': 0, 'plays': 0},
      );
      value['milliseconds'] = (value['milliseconds'] as int) + amount;
      value['plays'] = (value['plays'] as int) + plays;
    }

    var cursor = end.subtract(time);
    while (cursor.isBefore(end)) {
      final midnight = DateTime.utc(cursor.year, cursor.month, cursor.day + 1);
      final stop = midnight.isBefore(end) ? midnight : end;
      add(cursor, stop.difference(cursor).inMilliseconds, 0);
      cursor = stop;
    }
    if (newPlay) add(end, 0, 1);
  }

  void _addWatching(String source, int milliseconds, int plays) {
    if (milliseconds <= 0 && plays <= 0) return;
    final id = _watchingOrigins.putIfAbsent(source, VideoWatchingStats.newId);
    final previous = _watching[id];
    _watching[id] = {
      'source': source,
      'milliseconds': math.min(
        VideoWatchingStats.maxCounter,
        (previous?['milliseconds'] as int? ?? 0) + milliseconds,
      ),
      'plays': math.min(
        VideoWatchingStats.maxCounter,
        (previous?['plays'] as int? ?? 0) + plays,
      ),
    };
  }

  Map<String, dynamic> watchingStats() => {
    for (final entry in _watching.entries) entry.key: {...entry.value},
  };

  void applyWatchingStats(Object? value) {
    if (value is! Map) return;
    _watching.clear();
    for (final entry in value.entries) {
      if (VideoWatchingStats.isId(entry.key) &&
          VideoWatchingStats.isCounter(entry.value)) {
        _watching[entry.key as String] = Map<String, dynamic>.from(
          entry.value as Map,
        );
      }
    }
  }

  bool isWatched(VideoSource source) => source.telegram == null
      ? (portableMedia['localVideo']?['${localMediaLinks[source.id]}:watched']
                as bool? ??
            _watchedFiles.contains(source.id))
      : _watched.contains(source.telegram!.id);

  bool setWatched(VideoSource source, bool watched) {
    if (source.telegram case final Track track) {
      if (!TelegramVideoActivity.isMessage(track.id)) return false;
      return _setTelegramWatched(track.id, watched);
    }
    if (!source._validHistorySource) return false;
    final id = source.id;
    final old = isWatched(source);
    if (localMediaLinks[id] case final String fingerprint) {
      portableMedia.putIfAbsent(
        'localVideo',
        () => {},
      )['$fingerprint:watched'] = watched;
    }
    if (!watched) {
      _watchedFiles.remove(id);
      return old;
    }
    final added = _watchedFiles.add(id);
    if (_watchedFiles.length > _limit) {
      _watchedFiles.remove(_watchedFiles.first);
    }
    return added || !old;
  }

  Map<String, dynamic> telegramActivity() => {
    'recent': {
      for (final entry in history.values)
        if (entry.source.telegram case final Track track
            when TelegramVideoActivity.isMessage(track.id))
          track.id: {
            'title': String.fromCharCodes(track.title.runes.take(256)),
            'channel': String.fromCharCodes(track.source.runes.take(128)),
            'openedAt': entry.playedAt.millisecondsSinceEpoch.clamp(
              0,
              8640000000000000,
            ),
            'position': (positions[entry.source.id]?.inMilliseconds ?? 0).clamp(
              0,
              31536000000,
            ),
          },
    },
    'watched': _watched.toList()..sort(),
  };

  void applyTelegramActivity(Object? value) {
    if (value is! Map || value['recent'] is! Map || value['watched'] is! List) {
      return;
    }
    final old = Map<String, VideoHistoryEntry>.of(history);
    history.removeWhere((_, entry) => entry.source.telegram != null);
    positions.removeWhere(
      (id, _) => id.startsWith('telegram:') && old.containsKey(id),
    );
    _recordCatalogueChange(null);
    _watched
      ..clear()
      ..addAll(
        (value['watched'] as List).whereType<String>().where(
          TelegramVideoActivity.isMessage,
        ),
      );
    final entries =
        (value['recent'] as Map).entries
            .where(
              (entry) =>
                  TelegramVideoActivity.isMessage(entry.key) &&
                  TelegramVideoActivity.isRecent(entry.value),
            )
            .toList()
          ..sort(
            (a, b) => ((a.value as Map)['openedAt'] as int).compareTo(
              (b.value as Map)['openedAt'] as int,
            ),
          );
    for (final entry in entries) {
      final id = entry.key as String;
      final record = entry.value as Map;
      final saved = old['telegram:$id']?.source;
      final source =
          saved != null &&
              String.fromCharCodes(saved.title.runes.take(256)) ==
                  record['title'] &&
              String.fromCharCodes(saved.telegram!.source.runes.take(128)) ==
                  record['channel']
          ? saved
          : VideoSource.telegram(
              Track(
                id: id,
                title: record['title'] as String,
                artist: '',
                source: record['channel'] as String,
              ),
            );
      recordVideo(
        source,
        at: DateTime.fromMillisecondsSinceEpoch(
          record['openedAt'] as int,
          isUtc: true,
        ),
      );
      final ms = record['position'] as int;
      if (ms > 0) {
        _storePosition(source.id, Duration(milliseconds: ms));
      } else {
        positions.remove(source.id);
      }
    }
  }

  void beginWatchingSync() => _watchingOrigins.clear();

  void mergeSyncCounter(String id, Map<String, dynamic> value) {
    _watching[id] = Map.of(value);
  }

  bool _setTelegramWatched(String id, bool watched) {
    final changed = watched ? _watched.add(id) : _watched.remove(id);
    if (changed) _recordCatalogueChange(id);
    return changed;
  }

  void applySyncWatched(String id, bool watched) {
    _setTelegramWatched(id, watched);
  }

  void applySyncRecent(String message, Map<String, dynamic>? raw) {
    final id = 'telegram:$message';
    if (raw == null) {
      history.remove(id);
      positions.remove(id);
      return;
    }
    final old = history[id]?.source;
    final source =
        old != null &&
            String.fromCharCodes(old.title.runes.take(256)) == raw['title'] &&
            String.fromCharCodes(old.telegram!.source.runes.take(128)) ==
                raw['channel']
        ? old
        : VideoSource.telegram(
            Track(
              id: message,
              title: raw['title'] as String,
              artist: '',
              source: raw['channel'] as String,
            ),
          );
    history[id] = VideoHistoryEntry(
      source,
      DateTime.fromMillisecondsSinceEpoch(raw['openedAt'] as int, isUtc: true),
    );
    final position = raw['position'] as int;
    if (position == 0) {
      positions.remove(id);
    } else {
      positions[id] = Duration(milliseconds: position);
    }
  }

  void Function(String)? onRemoveSyncHistory;

  void removeHistory(String id) {
    onRemoveSyncHistory?.call(id);
    history.remove(id);
    positions.remove(id);
    if (localMediaLinks[id] case final String fingerprint) {
      portableMedia.putIfAbsent(
        'localVideo',
        () => {},
      )['$fingerprint:position'] = 0;
    }
  }

  void clearHistory() {
    final remove = onRemoveSyncHistory;
    if (remove != null) {
      for (final id in history.keys) {
        remove(id);
      }
    }
    portableMedia['localVideo']?.updateAll(
      (key, value) => key.endsWith(':position') ? 0 : value,
    );
    history.clear();
    positions.clear();
  }

  Map<String, List<int>> libraryDurationOverrides(int channel) {
    final prefix = 'telegram:$channel:';
    return {
      for (final MapEntry(:key, :value) in _runtimes.entries)
        if (key.startsWith(prefix))
          key.substring('telegram:'.length): [
            value.$1,
            value.$2.inMilliseconds,
          ],
    };
  }

  Duration durationOf(VideoSource source) {
    final saved = _runtimes[source.id];
    final size = source.telegram?.size ?? 0;
    if (saved != null && (size == 0 || saved.$1 == 0 || size == saved.$1)) {
      return saved.$2;
    }
    return source.duration;
  }

  List<String> catalogueWatched(Map<String, Track> tracks) => [
    for (final id in _watched)
      if (tracks.containsKey(id)) id,
  ];

  (double, bool)? catalogueActivity(String id, Track? track) {
    if (track == null) return null;
    if (_watched.contains(id)) return (1, true);
    final position = positions['telegram:$id'];
    if (position == null) return null;
    final duration = durationOf(VideoSource.telegram(track)).inMilliseconds;
    if (duration <= 0) return null;
    return ((position.inMilliseconds / duration).clamp(0.0, 1.0), false);
  }

  /// Sparse progress values for catalogue ordering, keyed by Telegram track ID.
  Map<String, double> catalogueProgress(Map<String, Track> tracks) {
    final progress = <String, double>{
      for (final id in _watched)
        if (tracks.containsKey(id)) id: 1,
    };
    for (final entry in positions.entries) {
      if (!entry.key.startsWith('telegram:')) continue;
      final id = entry.key.substring('telegram:'.length);
      final track = tracks[id];
      if (track == null || progress.containsKey(id)) continue;
      final duration = durationOf(VideoSource.telegram(track)).inMilliseconds;
      if (duration > 0) {
        progress[id] = (entry.value.inMilliseconds / duration).clamp(0.0, 1.0);
      }
    }
    return progress;
  }

  bool rememberDuration(VideoSource source, Duration duration) {
    if (duration <= Duration.zero || duration > const Duration(days: 365)) {
      return false;
    }
    final id = source.id;
    final entry = (source.telegram?.size ?? 0, duration);
    if (_runtimes[id] == entry) return false;
    _runtimes.remove(id);
    _runtimes[id] = entry;
    if (_runtimes.length > 4096) {
      final oldest = _runtimes.keys.first;
      _runtimes.remove(oldest);
      if (oldest.startsWith('telegram:')) {
        _recordCatalogueChange(oldest.substring('telegram:'.length));
      }
    }
    if (id.startsWith('telegram:')) {
      _recordCatalogueChange(id.substring('telegram:'.length));
    }
    return true;
  }

  void remember(String id, Duration position, Duration duration) {
    positions.remove(id);
    if (localMediaLinks[id] case final String fingerprint) {
      portableMedia.putIfAbsent(
        'localVideo',
        () => {},
      )['$fingerprint:position'] = position.inMilliseconds.clamp(
        0,
        31536000000,
      );
    }
    if (position > Duration.zero) {
      _storePosition(
        id,
        duration > Duration.zero && position > duration ? duration : position,
      );
    }
  }

  void _storePosition(String id, Duration position) {
    positions[id] = position;
    if (positions.length <= _limit) return;
    // History has separate limits for local files and Telegram videos.
    final telegram = id.startsWith('telegram:');
    final sameKind = positions.keys.where(
      (key) => key.startsWith('telegram:') == telegram,
    );
    if (sameKind.length > _limit) positions.remove(sameKind.first);
  }

  void setOrientation(String id, String value) {
    orientations.remove(id);
    if (value == 'video') return;
    orientations[id] = value;
    if (orientations.length > _limit) {
      orientations.remove(orientations.keys.first);
    }
  }

  void clearTelegram({bool keepActivity = false}) {
    channels.clear();
    if (keepActivity) {
      // TDLib file IDs and previews belong to the old Telegram session.
      history.updateAll((_, entry) {
        final track = entry.source.telegram;
        if (track == null) return entry;
        return VideoHistoryEntry(
          VideoSource.telegram(
            Track(
              id: track.id,
              title: track.title,
              artist: '',
              source: track.source,
            ),
          ),
          entry.playedAt,
        );
      });
    } else {
      _watching.removeWhere((_, counter) => counter['source'] == 'telegram');
      _watchingOrigins.remove('telegram');
      watchingDays.removeWhere((_, counter) => counter['source'] == 'telegram');
      _recordCatalogueChange(null);
      _watched.clear();
      history.removeWhere((_, entry) => entry.source.telegram != null);
      positions.removeWhere((id, _) => id.startsWith('telegram:'));
      _runtimes.removeWhere((id, _) => id.startsWith('telegram:'));
    }
    bookmarks.removeWhere((id, _) => id.startsWith('telegram:'));
    skipSegments.removeWhere((id, _) => id.startsWith('telegram:'));
    orientations.removeWhere((id, _) => id.startsWith('telegram:'));
  }

  void setSkipSegments(String id, List<VideoSkipSegment> segments) {
    skipSegments.remove(id);
    if (segments.isEmpty) return;
    skipSegments[id] =
        (segments.toList()..sort((a, b) => a.start.compareTo(b.start)))
            .take(30)
            .toList();
    if (skipSegments.length > _limit) {
      skipSegments.remove(skipSegments.keys.first);
    }
  }

  void setBookmarks(String id, List<VideoBookmark> points) {
    bookmarks.remove(id);
    if (points.isEmpty) return;
    bookmarks[id] =
        (points.toList()..sort((a, b) => a.position.compareTo(b.position)))
            .take(100)
            .toList();
    if (bookmarks.length > _limit) bookmarks.remove(bookmarks.keys.first);
  }

  static Duration? _duration(Object? value) =>
      value is int &&
          value >= 0 &&
          value <= const Duration(days: 365).inMilliseconds
      ? Duration(milliseconds: value)
      : null;

  factory VideoPlaybackData.fromJson(Object? json) {
    final data = VideoPlaybackData();
    if (json is! Map) return data;
    if (json['watchingOrigins'] case final Map origins) {
      for (final source in VideoWatchingStats.sources) {
        if (VideoWatchingStats.isId(origins[source])) {
          data._watchingOrigins[source] = origins[source] as String;
        }
      }
    }
    if (json[VideoWatchingStats.key] case final Map watching) {
      data.applyWatchingStats(watching);
    } else if (json['watching'] case final Map legacy) {
      for (final source in VideoWatchingStats.sources) {
        final raw = legacy[source];
        if (raw is List && raw.length == 2) {
          final counter = {
            'source': source,
            'milliseconds': raw[0],
            'plays': raw[1],
          };
          if (VideoWatchingStats.isCounter(counter)) {
            final id = sha256
                .convert(utf8.encode(jsonEncode(['legacy-watch', source, raw])))
                .toString()
                .substring(0, 32);
            data._watching[id] = counter;
          }
        }
      }
    }
    if (json['watchingDays'] case final Map days) {
      for (final entry in days.entries) {
        if (validWatchingDay(entry.key, entry.value)) {
          data.watchingDays[entry.key as String] = Map<String, dynamic>.from(
            entry.value as Map,
          );
        }
      }
    }
    if (json['channelSettings'] case final Map channels) {
      for (final entry in channels.entries) {
        if (entry.key case final String id
            when TelegramVideoActivity.isMessage('$id:0')) {
          if (VideoChannelSettings.fromJson(entry.value) case final settings?) {
            data.channels[id] = settings;
          }
        }
      }
    }
    data.librarySort = LibrarySort.videoValues.firstWhere(
      (sort) => sort.name == json['librarySort'],
      orElse: () => data.librarySort,
    );
    if (json['watched'] case final List watched) {
      data._watched.addAll(
        watched.whereType<String>().where(TelegramVideoActivity.isMessage),
      );
    }
    if (json['watchedFiles'] case final List watched) {
      data._watchedFiles.addAll(
        watched.whereType<String>().where(_localVideoId.hasMatch).take(_limit),
      );
    }
    data.snapshotSubtitles = json['snapshotSubtitles'] != false;
    if (json['ambientMode'] case final String mode when mode.length <= 32) {
      data.ambientMode = mode;
    }
    if (json['subtitleStyle'] case final Map style) {
      for (final entry in style.entries.take(16)) {
        if (entry.key is String &&
            entry.value is String &&
            isSubtitleStyle(entry.key as String, entry.value as String)) {
          data.subtitleStyle[entry.key as String] = entry.value as String;
        }
      }
    }
    if (json['history'] case final List entries) {
      for (final entry in entries.whereType<Map>().take(_limit * 2)) {
        final source = VideoSource.restore(entry['source']);
        final at = entry['at'];
        if (source != null && at is String) {
          final date = DateTime.tryParse(at);
          if (date != null) data.recordVideo(source, at: date);
        }
      }
    }
    final seek = json['seekSeconds'];
    data.gestureOptions = VideoGestureOptions.fromJson(json['gestureOptions']);
    if (seek is int) data.seekSeconds = math.max(1, math.min(60, seek));
    final speed = json['defaultVideoSpeed'];
    if (speed is num && speed.isFinite && speed >= .25 && speed <= 4) {
      data.defaultVideoSpeed = speed.toDouble();
    }
    data
      ..audioPitchCorrection = json['audioPitchCorrection'] != false
      ..gestures = json['gestures'] != false
      ..strictDoubleTap = json['strictDoubleTap'] == true
      ..autoAdvance = json['autoAdvance'] != false
      ..background = json['background'] == true
      ..autoPip = json['autoPip'] == true
      ..volumeBoost = json['volumeBoost'] == true
      ..autoSkip = json['autoSkip'] == true
      ..gpuNext = json['gpuNext'] == true
      ..matchRefreshRate = json['matchRefreshRate'] == true
      ..hdrProfile = VideoHdrProfile.values.firstWhere(
        (profile) => profile.name == json['hdrProfile'],
        orElse: () => VideoHdrProfile.off,
      )
      ..mpvConfig = _configText(json['mpvConfig'])
      ..inputConfig = _configText(json['inputConfig'])
      ..autoplay = json['autoplay'] != false
      ..transparentControls = json['transparentControls'] == true
      ..animation = VideoControlAnimation.values.firstWhere(
        (style) => style.name == json['animation'],
        orElse: () => VideoControlAnimation.standard,
      );
    if (json['controlLayouts'] case final Map layouts) {
      for (final wide in [false, true]) {
        for (final zone in VideoControlZone.values) {
          final raw = layouts[data._zoneKey(zone, wide)];
          if (raw is! List) continue;
          final controls = <VideoControl>[
            for (final item in raw.take(20))
              if (VideoControl.values
                      .where((control) => control.name == item)
                      .firstOrNull
                  case final VideoControl control)
                control,
          ];
          data.setControls(zone, wide: wide, controls: controls);
        }
      }
    }
    if (json['videoDurations'] case final Map runtimes) {
      for (final entry in runtimes.entries.take(4096)) {
        final id = entry.key;
        final value = entry.value;
        if (id is! String ||
            !(_localVideoId.hasMatch(id) ||
                id.startsWith('telegram:') &&
                    TelegramVideoActivity.isMessage(id.substring(9))) ||
            value is! List ||
            value.length != 2 ||
            value[0] is! int ||
            (value[0] as int) < 0) {
          continue;
        }
        if (_duration(value[1]) case final duration?
            when duration > Duration.zero) {
          data._runtimes[id] = (value[0] as int, duration);
        }
      }
    }
    if (json['positions'] case final Map positions) {
      for (final entry in positions.entries.take(_limit * 2)) {
        if (entry.key is! String) continue;
        if (_duration(entry.value) case final Duration value) {
          data._storePosition(entry.key as String, value);
        }
      }
    }
    if (json['bookmarks'] case final Map groups) {
      for (final entry in groups.entries.take(_limit)) {
        if (entry.key is! String || entry.value is! List) continue;
        data.setBookmarks(entry.key as String, [
          for (final point in (entry.value as List).whereType<Map>().take(100))
            if (point['name'] case final String name)
              if (_duration(point['position']) case final Duration position)
                VideoBookmark(position, name),
        ]);
      }
    }
    if (json['orientations'] case final Map orientations) {
      for (final entry in orientations.entries.take(_limit)) {
        if (entry.key is String && entry.value is String) {
          data.orientations[entry.key as String] = entry.value as String;
        }
      }
    }
    if (json['skipSegments'] case final Map groups) {
      for (final entry in groups.entries.take(_limit)) {
        if (entry.key is! String || entry.value is! List) continue;
        data.setSkipSegments(entry.key as String, [
          for (final segment in (entry.value as List).whereType<Map>().take(30))
            if (segment['label'] case final String label)
              if (_duration(segment['start']) case final Duration start)
                if (_duration(segment['end']) case final Duration end
                    when end > start)
                  VideoSkipSegment(start, end, label),
        ]);
      }
    }
    if (json['commands'] case final Map commands) {
      for (final slot in const [
        VideoControl.customOne,
        VideoControl.customTwo,
        VideoControl.customThree,
      ]) {
        final raw = commands[slot.name];
        if (raw is! Map || raw['label'] is! String) continue;
        try {
          data.commands[slot] = VideoCommand(
            raw['label'] as String,
            VideoCommand.parse(jsonEncode(raw['args'])),
          );
        } on FormatException {
          // Ignore corrupt or unavailable commands.
        }
      }
    }
    return data;
  }

  VideoPlaybackData();

  static String _configText(Object? value) =>
      value is String && value.length <= 32768 ? value : '';

  static bool validWatchingDay(Object? id, Object? value) =>
      id is String &&
      RegExp(r'^\d{4}-\d{2}-\d{2}:[a-f0-9]{32}$').hasMatch(id) &&
      VideoWatchingStats.isCounter(value);

  void applyPortablePreferences(VideoPlaybackData other) {
    librarySort = other.librarySort;
    ambientMode = other.ambientMode;
    snapshotSubtitles = other.snapshotSubtitles;
    seekSeconds = other.seekSeconds;
    gestures = other.gestures;
    gestureOptions = other.gestureOptions;
    strictDoubleTap = other.strictDoubleTap;
    autoAdvance = other.autoAdvance;
    background = other.background;
    autoPip = other.autoPip;
    volumeBoost = other.volumeBoost;
    defaultVideoSpeed = other.defaultVideoSpeed;
    audioPitchCorrection = other.audioPitchCorrection;
    autoSkip = other.autoSkip;
    autoplay = other.autoplay;
    transparentControls = other.transparentControls;
    animation = other.animation;
    channels
      ..clear()
      ..addAll(other.channels);
    subtitleStyle
      ..clear()
      ..addAll(other.subtitleStyle);
    void mergeTelegram<T>(Map<String, T> local, Map<String, T> shared) {
      local.removeWhere((id, _) => id.startsWith('telegram:'));
      local.addEntries(
        shared.entries.where((entry) => entry.key.startsWith('telegram:')),
      );
    }

    mergeTelegram(positions, other.positions);
    mergeTelegram(_runtimes, other._runtimes);
    _recordCatalogueChange(null);
    mergeTelegram(bookmarks, other.bookmarks);
    mergeTelegram(orientations, other.orientations);
    mergeTelegram(skipSegments, other.skipSegments);
    _controlLayouts
      ..clear()
      ..addAll(other._controlLayouts);
  }

  Map<String, dynamic> toJson() => {
    'librarySort': librarySort.name,
    'channelSettings': {
      for (final entry in channels.entries) entry.key: entry.value.toJson(),
    },
    'watched': _watched.toList(),
    'watchedFiles': _watchedFiles.toList(),
    VideoWatchingStats.key: watchingStats(),
    'watchingOrigins': {..._watchingOrigins},
    'watchingDays': watchingDays,
    'ambientMode': ambientMode,
    'snapshotSubtitles': snapshotSubtitles,
    'subtitleStyle': subtitleStyle,
    'history': [
      for (final entry in history.values)
        {
          'source': entry.source.toJson(),
          'at': entry.playedAt.toIso8601String(),
        },
    ],
    'seekSeconds': seekSeconds,
    'gestures': gestures,
    'gestureOptions': gestureOptions.toJson(),
    'strictDoubleTap': strictDoubleTap,
    'autoAdvance': autoAdvance,
    'background': background,
    'autoPip': autoPip,
    'volumeBoost': volumeBoost,
    'defaultVideoSpeed': defaultVideoSpeed,
    'audioPitchCorrection': audioPitchCorrection,
    'autoSkip': autoSkip,
    'gpuNext': gpuNext,
    'matchRefreshRate': matchRefreshRate,
    'hdrProfile': hdrProfile.name,
    'mpvConfig': mpvConfig,
    'inputConfig': inputConfig,
    'autoplay': autoplay,
    'transparentControls': transparentControls,
    'animation': animation.name,
    'controlLayouts': {
      for (final entry in _controlLayouts.entries)
        entry.key: entry.value.map((control) => control.name).toList(),
    },
    'videoDurations': {
      for (final entry in _runtimes.entries)
        entry.key: [entry.value.$1, entry.value.$2.inMilliseconds],
    },
    'positions': {
      for (final entry in positions.entries)
        entry.key: entry.value.inMilliseconds,
    },
    'bookmarks': {
      for (final entry in bookmarks.entries)
        entry.key: [
          for (final point in entry.value)
            {'position': point.position.inMilliseconds, 'name': point.name},
        ],
    },
    'orientations': orientations,
    'skipSegments': {
      for (final entry in skipSegments.entries)
        entry.key: [
          for (final segment in entry.value)
            {
              'start': segment.start.inMilliseconds,
              'end': segment.end.inMilliseconds,
              'label': segment.label,
            },
        ],
    },
    'commands': {
      for (final entry in commands.entries)
        entry.key.name: {'label': entry.value.label, 'args': entry.value.args},
    },
  };
}
