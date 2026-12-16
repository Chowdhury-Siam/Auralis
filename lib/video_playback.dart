import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui' as ui;

import 'package:audio_session/audio_session.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' as mpv;
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';

import 'app_motion.dart';
import 'app_popups.dart';
import 'discovery_widgets.dart';
import 'models.dart';
import 'local_media_identity.dart';
import 'library_content.dart';
import 'player.dart';
import 'telegram/stream_proxy.dart';
import 'telegram/telegram_service.dart';
import 'video_files.dart' show storeVideoSnapshot;
import 'video_playback_data.dart';
import 'video_settings.dart';
import 'video_library.dart';
import 'video_track_preferences.dart';

part 'video_playback_controls.dart';
part 'video_playback_panels.dart';
part 'video_playback_popup.dart';
part 'video_playback_processing.dart';
part 'video_playback_tools.dart';
part 'video_playback_lookup.dart';
part 'video_playback_config.dart';
part 'video_playback_hdr.dart';
part 'video_playback_tracks.dart';

const _videoWindow = MethodChannel('app.auralis/video');
final _desktopVideo =
    Platform.isWindows || Platform.isLinux || Platform.isMacOS;

Future<({Uint8List bytes, String? path})?> _pickVideoDocument(
  String label,
  List<String> extensions, {
  int maxBytes = 1024 * 1024,
}) async {
  if (Platform.isAndroid) {
    const storage = MethodChannel('app.auralis/platform');
    final uri = await storage.invokeMethod<String>('openDocument');
    if (uri == null) return null;
    final bytes = await storage.invokeMethod<Uint8List>('readDocument', {
      'uri': uri,
      'maxBytes': maxBytes,
    });
    return bytes == null ? null : (bytes: bytes, path: null);
  }
  final file = await openFile(
    acceptedTypeGroups: [XTypeGroup(label: label, extensions: extensions)],
  );
  if (file == null) return null;
  final length = await file.length();
  if (length > maxBytes) throw const FormatException('The file is too large.');
  return (bytes: await file.readAsBytes(), path: file.path);
}

class VideoPlayback extends StatefulWidget {
  const VideoPlayback({
    super.key,
    required this.sources,
    required this.initialIndex,
    required this.telegram,
    required this.music,
    required this.proxy,
    required this.onOpened,
    this.displayTitle,
    this.episodeArtwork,
    this.episodeChanges,
    this.onWatched,
    this.minimized = false,
    this.miniBottomInset = 0,
    this.browsingChannelId,
    this.selectionRevision = 0,
    this.libraryOrder,
    this.onBack,
    this.onMinimize,
    this.onExpand,
    this.onClose,
    this.onRelease,
    this.createController,
    this.watchElapsed,
  });

  final List<VideoSource> sources;
  final int initialIndex;
  final TelegramService telegram;
  final PlayerController music;
  final TelegramStreamProxy proxy;
  final ValueChanged<VideoSource> onOpened;
  final String Function(VideoSource)? displayTitle;
  final Widget Function(VideoSource, {int? decodeSize})? episodeArtwork;
  final Listenable? episodeChanges;
  final VoidCallback? onWatched;
  final bool minimized;
  final double miniBottomInset;
  final int? browsingChannelId;
  final int selectionRevision;
  final List<Track>? libraryOrder;
  final VoidCallback? onBack, onMinimize, onExpand, onClose;
  final ValueChanged<Future<void>>? onRelease;
  @visibleForTesting
  final VideoController Function()? createController;
  @visibleForTesting
  final Duration Function()? watchElapsed;

  @override
  State<VideoPlayback> createState() => _VideoPlaybackState();
}

enum _Orientation {
  free('Free', []),
  video('Match video', []),
  portrait('Portrait', [DeviceOrientation.portraitUp]),
  reversePortrait('Reverse portrait', [DeviceOrientation.portraitDown]),
  sensorPortrait('Sensor portrait', [
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]),
  landscape('Landscape', [DeviceOrientation.landscapeLeft]),
  reverseLandscape('Reverse landscape', [DeviceOrientation.landscapeRight]),
  sensorLandscape('Sensor landscape', [
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);

  const _Orientation(this.label, this.orientations);
  final String label;
  final List<DeviceOrientation> orientations;
}

enum _VideoFit {
  fit('Fit', BoxFit.contain),
  crop('Crop', BoxFit.cover),
  stretch('Stretch', BoxFit.fill);

  const _VideoFit(this.label, this.boxFit);
  final String label;
  final BoxFit boxFit;
}

class _VideoPlaybackState extends State<VideoPlayback>
    with WidgetsBindingObserver {
  final _subscriptions = <StreamSubscription<dynamic>>[];
  final _changes = ValueNotifier(0);
  final _log = <String>[];
  Completer<Null>? _cancelSourceLookup;
  Future<void>? _openingTask, _releaseTask;
  late final _queue = VideoSessionQueue(widget.sources);
  late int _index = widget.initialIndex;
  int? _shuffleNext;
  String? _preloadCandidate;
  int _preloadGeneration = 0;
  bool _preloadBrowsingBlocked = false, _refreshedReference = false;
  bool _usingOfflineVideo = false;
  bool _queueGrid = false;
  String _audioChannels = 'auto-safe';
  final _activeAudioFilters = <String>{};
  VideoSource get _source => _queue[_index];
  late final _nativeContent = PortableContent(widget.music.settings);

  String _displayTitle(VideoSource source) {
    final metadata = _nativeContent.localMetadata(_data.localMediaLinks[source.id], video: true);
    return metadata.title ?? widget.displayTitle?.call(source) ?? source.displayTitle();
  }
  VideoPlaybackData get _data => widget.music.settings.videoPlayback;

  mpv.Player? _player;
  VideoController? _video;
  AudioSession? _session;
  Timer? _checkpoint, _sleepTimer, _thermalTimer;
  final _watchClock = Stopwatch()..start();
  (Duration, Duration)? _watchSample;
  bool _countedVideoPlay = false, _watchingDirty = false;
  Timer? _startupTimeout, _foregroundCheck, _episodePreviewDelay;
  Future<void>? _lifecyclePause;
  bool _resumePlaying = false, _recovering = false, _openingShouldPlay = false;
  bool _waitingForVideo = true;
  Duration? _interruptedPosition;
  DateTime? _sleepAt;
  String? _error;
  bool _loading = true,
      _opening = false,
      _closed = false,
      _surfaceDetached = false,
      _positionReady = false;
  bool _invalidated = false, _pip = false, _locked = false, _shuffle = false;
  bool _awaitingControlsTap = true;
  int _controlsRevision = 0;
  bool _mirror = false, _flip = false, _repeatVideo = false;
  bool _reachedWatchedThreshold = false;
  bool _appInBackground = false, _selectingFile = false;
  bool _acceptVideoParams = false;
  bool _automaticAudio = true, _automaticSubtitles = true;
  int _trackGeneration = 0;
  Future<void> _trackUpdates = Future<void>.value();
  List<DeviceOrientation>? _requestedOrientations;
  bool _hasHistoryRecord = false;
  bool _probingCrop = false, _cropped = false;
  String _decoder = 'auto-safe';
  String _secondarySubtitle = 'no';
  double? _brightness;
  double? _localBrightness;
  bool _brightnessChanged = false;
  double _defaultVolume = 100;
  double? _localVolume;
  String _defaultPictureBrightness = '0';
  double? _localPictureBrightness;
  bool _pictureBrightnessChanged = false;
  Timer? _channelSettingsSave;
  double _zoom = 0, _panX = 0, _panY = 0;
  Duration? _skipStart;
  Duration? _autoSkipEnd;
  Directory? _scripts;
  bool _customKeysLoaded = false;
  List<VideoBookmark> _chapters = const [];
  List<VideoSkipSegment> _chapterSegments = const [];
  int _chapterReadGeneration = 0;
  _VideoFit _fit = _VideoFit.fit;
  late _Ambient _ambient = _Ambient.values.firstWhere(
    (mode) => mode.name == _data.ambientMode,
    orElse: () => _Ambient.off,
  );
  List<String> _activeShaders = const [];
  final _previousHdrOptions = <String, String>{};
  VideoHdrProfile _activeHdr = VideoHdrProfile.off;
  Future<void> _shaderUpdates = Future<void>.value();
  bool _thermalLimit = false;

  _Orientation get _orientation => _Orientation.values.firstWhere(
    (value) => value.name == _data.orientations[_source.id],
    orElse: () => _Orientation.video,
  );

  bool get _canPlay =>
      mounted &&
      !_closed &&
      !_invalidated &&
      _source.canPlay &&
      (_source.device != null ||
          widget.telegram.ready ||
          _usingOfflineVideo ||
          widget.telegram.offline.contains(_source.telegram!.id, video: true));
  mpv.NativePlayer get _native => _player!.platform as mpv.NativePlayer;
  Duration get _position => _player?.state.position ?? Duration.zero;
  Duration get _duration {
    final duration = _player?.state.duration ?? Duration.zero;
    return duration > Duration.zero ? duration : _data.durationOf(_source);
  }

  (String, Object?, VideoPlaybackData)? _nativeTimelineCache;

  ({List<VideoBookmark> bookmarks, List<VideoSkipSegment> segments}) _nativeTimeline() {
    final id = _source.id;
    final fingerprint = _data.localMediaLinks[id];
    final value = fingerprint == null ? null : _nativeContent.nativeRecord(
      'nativeLocalVideoTimeline', fingerprint, limit: 256 * 1024,
    );
    if (value is! Map) return (bookmarks: const [], segments: const []);
    final previous = _nativeTimelineCache;
    final data = previous != null && previous.$1 == id && identical(previous.$2, value)
        ? previous.$3
        : VideoPlaybackData.fromJson({
            'bookmarks': {id: value['bookmarks']},
            'skipSegments': {id: value['skipSegments']},
          });
    _nativeTimelineCache = (id, value, data);
    return (bookmarks: data.bookmarks[id] ?? const [], segments: data.skipSegments[id] ?? const []);
  }

  List<VideoBookmark> get _bookmarks => _data.bookmarks[_source.id] ?? _nativeTimeline().bookmarks;
  List<VideoSkipSegment> get _segments =>
      _data.skipSegments[_source.id] ?? _nativeTimeline().segments;
  VideoSkipSegment? get _currentSegment => _segments
      .where(
        (segment) => segment.end <= _duration && segment.contains(_position),
      )
      .lastOrNull;
  VideoSkipSegment? get _skipButtonSegment =>
      videoActiveSkipSegment(_segments, _chapterSegments, _position, _duration);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.telegram.addListener(_authorizationChanged);
    widget.music.viewChanges.addListener(_musicChanged);
    widget.music.releaseVideo = _releaseForExit;
    if (Platform.isAndroid) {
      _videoWindow.setMethodCallHandler(_windowEvent);
      unawaited(_setVideoImmersive(!widget.minimized));
    }
    _checkpoint = Timer.periodic(
      const Duration(seconds: 15),
      (_) => _saveProgress(),
    );
    if (Platform.isAndroid) {
      _thermalTimer = Timer.periodic(
        const Duration(seconds: 10),
        (_) => unawaited(_refreshThermal()),
      );
    }
    unawaited(_open());
  }

  void _changed() {
    if (mounted && !_closed) _changes.value++;
  }

  Future<void> _windowEvent(MethodCall call) async {
    if (_closed) return;
    if (call.method == 'togglePlayback') {
      await _togglePlayback();
      return;
    }
    if (call.method != 'pipChanged') return;
    _pip = call.arguments == true;
    _changed();
    if (!_pip && _appInBackground && !_data.background) {
      await _pauseForBackground();
    }
  }

  Future<void> _setVideoImmersive(bool enabled) async {
    if (!Platform.isAndroid) return;
    try {
      await _videoWindow.invokeMethod<void>('immersiveMode', enabled);
    } on PlatformException {
      // The video remains usable if the window cannot hide its system bars.
    } on MissingPluginException {
      // Widget tests do not have an Android window.
    }
  }

  Future<void> _updatePip() async {
    if (!Platform.isAndroid || _closed) return;
    try {
      final state = _player?.state;
      await _videoWindow.invokeMethod<void>('autoPip', {
        'auto': _data.autoPip && !_selectingFile && !widget.minimized,
        'playing': state?.playing == true,
        'width': state?.videoParams.dw ?? state?.width,
        'height': state?.videoParams.dh ?? state?.height,
      });
    } on PlatformException {
      // Playback stays usable on devices that disable picture in picture.
    } on MissingPluginException {
      // Platform implementation is unavailable in widget tests.
    }
  }

  void _authorizationChanged() {
    if (widget.telegram.ready) return;
    _cancelNextPreload();
    if (_source.telegram == null ||
        _usingOfflineVideo ||
        _invalidated ||
        widget.telegram.offline.contains(_source.telegram!.id, video: true)) {
      return;
    }
    _saveProgress();
    _invalidated = true;
    unawaited(_player?.stop());
    unawaited(widget.proxy.stop());
    _error = 'The Telegram session changed. Return to the video browser.';
    _changed();
  }

  void _musicChanged() {
    if (widget.music.audio.playing && _player?.state.playing == true) {
      _foregroundCheck?.cancel();
      unawaited(_player?.pause());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && !_appInBackground) {
      _appInBackground = true;
      _foregroundCheck?.cancel();
      _startupTimeout?.cancel();
      _flushChannelSettings();
      _saveProgress();
      unawaited(widget.proxy.pausePreload(true));
      _resumePlaying =
          _player?.state.playing == true || (_opening && _openingShouldPlay);
      _interruptedPosition = _position > Duration.zero ? _position : null;
      if (!_pip && !_data.background) unawaited(_pauseOutsidePip());
    } else if (state == AppLifecycleState.resumed && _appInBackground) {
      _appInBackground = false;
      _restoreForegroundPlayback();
    }
  }

  Future<void> _pauseOutsidePip() async {
    // Android can deliver onPause immediately before entering picture in picture.
    if (Platform.isAndroid) {
      await Future<void>.delayed(const Duration(milliseconds: 240));
    }
    if (_canPlay && _appInBackground && !_pip && !_data.background) {
      await _pauseForBackground();
    }
  }

  Future<void> _pauseForBackground() async {
    final player = _player;
    if (player == null) return;
    await (_lifecyclePause ??= _releaseStep(
      player.pause,
      'pause in background',
    ).whenComplete(() => _lifecyclePause = null));
  }

  void _restoreForegroundPlayback() {
    if (!_canPlay) return;
    if (Platform.isAndroid && !_pip) {
      unawaited(_setVideoImmersive(!widget.minimized));
    }
    if (_player?.state.completed == true && _error == null) return;
    final play = _resumePlaying && !widget.music.audio.playing;
    final position = _position > Duration.zero
        ? _position
        : _interruptedPosition;
    if (_error != null) {
      unawaited(_retry(position: position, play: play));
      return;
    }
    _updateNextPreload();
    if ((Platform.isAndroid && _waitingForVideo) || _opening || play) {
      final opening = _openingTask;
      final initialPosition = _position;
      _foregroundCheck = Timer(const Duration(seconds: 12), () {
        final player = _player;
        if (!_canPlay ||
            _appInBackground ||
            opening != _openingTask ||
            player?.state.completed == true) {
          return;
        }
        final stalled =
            _opening ||
            (Platform.isAndroid && _waitingForVideo) ||
            _error != null ||
            (play &&
                !widget.music.audio.playing &&
                _position == initialPosition);
        if (stalled) {
          unawaited(
            _retry(
              position: _position > Duration.zero ? _position : position,
              play: play && !widget.music.audio.playing,
            ),
          );
        }
      });
    }
    if (play && !_pip && !_data.background) {
      final pause = _lifecyclePause;
      unawaited(_continueForegroundPlayback(_openingTask, pause));
    }
  }

  Future<void> _continueForegroundPlayback(
    Future<void>? opening,
    Future<void>? pause,
  ) async {
    await pause;
    await opening;
    final player = _player;
    if (!_canPlay ||
        _appInBackground ||
        _recovering ||
        opening != _openingTask ||
        _error != null ||
        player == null ||
        player.state.completed ||
        player.state.playing ||
        widget.music.audio.playing) {
      return;
    }
    try {
      await _takeAudioFocus();
      if (_canPlay && !_appInBackground && opening == _openingTask) {
        await player.play();
      }
    } catch (_) {
      _setError('Could not resume the video.');
    }
  }

  Future<void> _retry({
    Duration? position,
    bool? play,
    bool refreshReference = false,
  }) async {
    if (!_canPlay || _recovering) return;
    _recovering = true;
    _changed();
    try {
      // Closing the old loopback socket unblocks mpv even if its current range
      // was left waiting for data when Android suspended the app.
      if (_source.telegram != null) await widget.proxy.interrupt();
      await _openingTask?.timeout(const Duration(seconds: 12));
      if (_canPlay && !_appInBackground) {
        unawaited(
          _open(
            position: position,
            play: play,
            refreshReference: refreshReference,
          ),
        );
      }
    } catch (_) {
      _setError('Could not reopen the video. Try again.');
    } finally {
      _recovering = false;
      _changed();
    }
  }

  void _refreshExpiredReference(Track track) {
    if (!_canPlay || _source.telegram?.fileId != track.fileId) return;
    final play = _opening ? _openingShouldPlay : _player?.state.playing;
    _setError('Telegram could not load the video.');
    if (_refreshedReference || _appInBackground) return;
    _refreshedReference = true;
    unawaited(_retry(play: play, refreshReference: true));
  }

  void _setError(String message) {
    if (!_canPlay || _error != null) return;
    _saveProgress();
    _startupTimeout?.cancel();
    _episodePreviewDelay?.cancel();
    _waitingForVideo = false;
    _error = message;
    _loading = false;
    unawaited(widget.proxy.pausePreload(true));
    setState(() {});
    _changed();
  }

  VideoController _createController() {
    mpv.MediaKit.ensureInitialized();
    return VideoController(
      mpv.Player(
        configuration: const mpv.PlayerConfiguration(
          title: 'Auralis Video',
          libass: true,
          libassAndroidFont: 'assets/fonts/DejaVuSans.ttf',
          libassAndroidFontName: 'DejaVu Sans',
          bufferSize: 32 * 1024 * 1024,
        ),
      ),
      configuration: VideoControllerConfiguration(
        vo: Platform.isAndroid && _data.gpuNext ? 'gpu-next,gpu' : null,
        androidAttachSurfaceAfterVideoParameters: true,
      ),
    );
  }

  Future<void> _open({
    bool resume = true,
    Duration? position,
    bool? play,
    bool refreshReference = false,
    bool switchingEpisode = false,
    bool hideControlsUntilTap = false,
  }) {
    if (!_source.canPlay) {
      _error = 'Choose a video from Telegram.';
      _loading = _waitingForVideo = false;
      _changed();
      return Future<void>.value();
    }
    if (_opening || !_canPlay) return Future<void>.value();
    if (hideControlsUntilTap) {
      _awaitingControlsTap = true;
      _controlsRevision++;
    }
    _foregroundCheck?.cancel();
    return _openingTask = _openVideo(
      resume: resume,
      position: position,
      play: play ?? _data.autoplay,
      refreshReference: refreshReference,
      switchingEpisode: switchingEpisode,
    );
  }

  Future<void> _openVideo({
    required bool resume,
    required Duration? position,
    required bool play,
    required bool refreshReference,
    required bool switchingEpisode,
  }) async {
    _opening = _loading = true;
    _watchSample = null;
    _openingShouldPlay = play;
    _acceptVideoParams = false;
    _trackGeneration++;
    _preloadGeneration++;
    _preloadCandidate = null;
    final fileId = _source.telegram?.fileId;
    if (fileId == null || !widget.proxy.isPreloading(fileId)) {
      unawaited(widget.proxy.preload(null));
    }
    _automaticAudio = _automaticSubtitles = true;
    _positionReady = false;
    _reachedWatchedThreshold = false;
    var savedPosition = resume ? _data.resumePosition(_source.id) : null;
    _error = null;
    _chapters = const [];
    _chapterSegments = const [];
    _chapterReadGeneration++;
    _skipStart = _autoSkipEnd = null;
    _secondarySubtitle = 'no';
    _waitingForVideo = true;
    _episodePreviewDelay?.cancel();
    _episodePreviewDelay = switchingEpisode
        ? Timer(const Duration(milliseconds: 900), _changed)
        : null;
    _armVideoStartupTimeout();
    _changed();
    unawaited(_applyOrientation());
    try {
      await _trackUpdates;
      if (!_canPlay) return;
      final initialSource = _source;
      if (initialSource.telegram == null &&
          initialSource.uri != null &&
          !_data.localMediaLinks.containsKey(initialSource.id)) {
        final identity = await localMediaIdentity(initialSource.uri!);
        if (!_canPlay || !identical(initialSource, _source)) return;
        if (identity != null) {
          _data.bindLocalMedia(initialSource.id, identity);
          if (resume) savedPosition = _data.resumePosition(initialSource.id);
          unawaited(widget.music.settings.save().catchError((_) {}));
        }
      }
      if (_player == null) {
        final video = _video =
            widget.createController?.call() ?? _createController();
        final player = _player = video.player;
        setState(() {});
        _subscriptions.addAll([
          // libmpv also logs recoverable decoder and network errors during
          // playback. Show Retry only when the active file actually aborts.
          _native.playbackErrors.listen((_) {
            if (_acceptVideoParams) _setError('The video could not be played.');
          }),
          _native.playbackStarts.listen((_) {
            if (_acceptVideoParams && _canPlay) _videoStarted();
          }),
          widget.proxy.errors.listen((_) {
            if (_source.telegram != null) {
              _setError('Telegram could not load the video.');
            }
          }),
          widget.proxy.expiredReferences.listen(_refreshExpiredReference),
          player.stream.log.listen((entry) {
            // The backend can log local paths, URL credentials and Telegram capability URLs.
            final text = entry.text.replaceAll(
              RegExp(r'(?:https?|file|fd|content)://\S+', caseSensitive: false),
              '[media source]',
            );
            if (_log.length >= 80) _log.removeAt(0);
            _log.add('${entry.prefix}: $text');
          }),
          player.stream.width.listen((_) => unawaited(_updateHdrProcessing())),
          player.stream.height.listen((_) => unawaited(_updateHdrProcessing())),
          player.stream.tracks.listen((_) {
            if (_acceptVideoParams && _canPlay) {
              unawaited(_preferVideoTracks());
            }
          }),
          if (Platform.isAndroid)
            player.stream.videoParams.listen((_) {
              if (!_acceptVideoParams || !_canPlay) return;
              unawaited(_applyOrientation());
            }),
          player.stream.duration.listen((duration) {
            if (duration > Duration.zero && _canPlay && _acceptVideoParams) {
              if (_data.rememberDuration(_source, duration)) _saveSettings();
              unawaited(_readChapters());
            }
          }),
          player.stream.position.listen((position) {
            _recordWatching(position);
            if (position > Duration.zero &&
                !_opening &&
                player.state.playing &&
                !player.state.buffering) {
              _updateNextPreload();
            }
            if (position > Duration.zero && !_opening && !_positionReady) {
              _positionReady = true;
              if (_data.hdrProfile != _activeHdr) {
                unawaited(_updateHdrProcessing());
              }
              unawaited(_updateRefreshRate());
            }
            if (!_reachedWatchedThreshold &&
                _positionReady &&
                !_opening &&
                _canPlay &&
                _error == null &&
                player.state.playing &&
                _duration > Duration.zero &&
                position.inMicroseconds * 100 >=
                    _duration.inMicroseconds * 85) {
              _reachedWatchedThreshold = true;
              if (!_data.isWatched(_source)) {
                _saveProgress();
                _markWatched();
              }
            }
            if (_autoSkipEnd case final Duration end when position >= end) {
              _autoSkipEnd = null;
            }
            final segment = _data.autoSkip ? _currentSegment : null;
            if (_data.autoSkip &&
                player.state.playing &&
                _autoSkipEnd == null &&
                !_opening &&
                _canPlay &&
                segment != null) {
              _autoSkipEnd = segment.end;
              unawaited(
                _seek(segment.end).catchError((Object _) {
                  _autoSkipEnd = null;
                }),
              );
            }
          }),
          player.stream.completed.listen((completed) {
            if (completed && !_opening && _error == null && _canPlay) {
              _saveProgress();
              _countedVideoPlay = false;
              _positionReady = false;
              _markWatched();
              if (!_repeatVideo) unawaited(_advanceOrResumeMusic());
            }
          }),
          player.stream.playing.listen((playing) {
            if (_closed) return;
            _watchSample = null;
            if (!playing && !_opening && !player.state.completed) {
              _saveProgress();
            }
            _updateNextPreload();
            unawaited(_updatePip());
          }),
          player.stream.buffering.listen((buffering) {
            if (buffering) {
              _watchSample = null;
              if (!_opening) unawaited(widget.proxy.pausePreload(true));
            } else {
              _updateNextPreload();
            }
          }),
        ]);
        await video.platform.future;
        if (!_canPlay) return;
        await _native.setProperty('network-timeout', '60');
        await _native.setProperty('alang', 'ja,jpn,jp,japan,japanese');
        await _native.setProperty('slang', 'en,eng,english');
        if (!_data.audioPitchCorrection) {
          await _native.setProperty('audio-pitch-correction', 'no');
        }
        if (_data.defaultVideoSpeed != 1) {
          await player.setRate(_data.defaultVideoSpeed);
        }
        await _applySavedConfigurations();
        _defaultVolume = _player!.state.volume;
        try {
          final brightness = await _native.getProperty('brightness');
          if (double.tryParse(brightness)?.isFinite == true) {
            _defaultPictureBrightness = brightness;
          }
        } catch (_) {
          // Picture controls are optional on some video outputs.
        }
        for (final entry in _data.subtitleStyle.entries.toList()) {
          if (!_canPlay) return;
          await _setOption(entry.key, entry.value);
        }
      } else {
        // The native open stops the old video on an episode switch.
        if (!switchingEpisode) {
          widget.proxy.endVideoReads();
          await _player!.stop();
        }
        if (_cropped) {
          await _native.command(['vf', 'remove', '@auralis-crop']);
          _cropped = false;
        }
      }
      if (!_canPlay) return;
      await _native.setProperty('secondary-sid', 'no');
      if (!_canPlay) return;
      if (Platform.isAndroid && _session == null) {
        final session = await AudioSession.instance;
        if (!_canPlay) return;
        _session = session;
        _subscriptions.add(
          session.interruptionEventStream.listen((event) {
            if (event.begin && widget.music.videoOwnsAudio) {
              unawaited(_player?.pause());
            }
          }),
        );
      }
      var source = _source;
      final start = position ?? savedPosition;
      final Uri uri;
      if (source.device != null) {
        _usingOfflineVideo = true;
        await widget.proxy.stop();
        uri = source.uri!;
      } else {
        final reference = source.telegram!;
        final offline = widget.telegram.offline.availableUri(
          reference.id,
          video: true,
        );
        if (!_canPlay) return;
        _usingOfflineVideo = offline != null;
        if (offline == null && !widget.telegram.ready) {
          throw const FormatException('The offline copy is unavailable.');
        }
        if (offline == null && (reference.fileId == null || refreshReference)) {
          final restored = await _resolveSource(
            () => widget.telegram.restoreVideo(reference),
          );
          if (!_canPlay) return;
          if (restored == null || restored.localUri != null) {
            throw const FormatException('This Telegram video is unavailable.');
          }
          _queue[_index] = source = VideoSource.telegram(restored);
          _changed();
        }
        if (offline != null) await widget.proxy.stop();
        uri = offline ?? await widget.proxy.uri(
          source.telegram!,
          warmStart: switchingEpisode && play && !_appInBackground &&
              (start ?? Duration.zero) == Duration.zero,
        );
      }
      if (!_canPlay || _error != null) return;
      if (play) await _takeAudioFocus();
      if (!_canPlay) return;
      // Manual track IDs (including Off) belong to the previous video only.
      await _player!.setAudioTrack(mpv.AudioTrack.auto());
      await _player!.setSubtitleTrack(mpv.SubtitleTrack.auto());
      await _native.setProperty('start', 'none');
      await _restorePlaybackLevels(source);
      if (!_canPlay || _error != null) return;
      _acceptVideoParams = true;
      await _player!.open(
        mpv.Media(uri.toString(), start: start),
        play: play && !(_appInBackground && !_pip && !_data.background),
      );
      if (!_canPlay || _error != null) return;
      await _preferVideoTracks();
      if (!_canPlay || _error != null) return;
      // Some containers expose chapters after the first duration event. Refresh
      // once after opening as well, without delaying playback.
      unawaited(_readChapters());
      widget.onOpened(source);
      _hasHistoryRecord = _data.history.containsKey(source.id);
      await _applyOrientation();
      unawaited(_updateRefreshRate());
    } catch (failure) {
      if (_canPlay) {
        unawaited(widget.proxy.stop());
        _setError(
          failure is FormatException
              ? failure.message
              : 'Could not start the video.',
        );
        await _releaseStep(_resumeMusic, 'restore music playback');
      }
    } finally {
      _opening = _loading = false;
      _updateNextPreload();
      _changed();
    }
  }

  // Source lookups can outlive the route, for example when a file provider
  // stalls. Release must not wait for work that owns no decoder or stream.
  Future<T?> _resolveSource<T>(Future<T?> Function() lookup) async {
    final canceled = _cancelSourceLookup = Completer<Null>();
    try {
      return await Future.any<T?>([lookup(), canceled.future]);
    } finally {
      if (identical(_cancelSourceLookup, canceled)) _cancelSourceLookup = null;
    }
  }

  void _videoStarted() {
    if (!_waitingForVideo) return;
    _waitingForVideo = false;
    _startupTimeout?.cancel();
    _episodePreviewDelay?.cancel();
    _updateNextPreload();
    _changed();
    unawaited(_applyOrientation());
  }

  void _armVideoStartupTimeout() {
    _startupTimeout?.cancel();
    if (!Platform.isAndroid) return;
    if (_appInBackground && !_pip && !_data.background) return;
    _startupTimeout = Timer(const Duration(seconds: 45), () {
      _setError('The video took too long to start. Try again.');
      if (_source.telegram != null) {
        unawaited(
          _releaseStep(widget.proxy.interrupt, 'interrupt video reads'),
        );
      }
    });
  }

  Future<void> _readChapters() async {
    if (!_canPlay || _player == null) return;
    final id = _source.id;
    final generation = ++_chapterReadGeneration;
    final native = _native;
    try {
      final count =
          (int.tryParse(await native.getProperty('chapter-list/count')) ?? 0)
              .clamp(0, 500);
      final result = <VideoBookmark>[];
      for (
        var i = 0;
        i < count &&
            _canPlay &&
            id == _source.id &&
            generation == _chapterReadGeneration;
        i++
      ) {
        final seconds = double.tryParse(
          await native.getProperty('chapter-list/$i/time'),
        );
        if (seconds == null ||
            !seconds.isFinite ||
            seconds < 0 ||
            seconds > 31536000) {
          continue;
        }
        final title = await native.getProperty('chapter-list/$i/title');
        result.add(
          VideoBookmark(
            Duration(milliseconds: (seconds * 1000).round()),
            title.isEmpty ? 'Chapter ${i + 1}' : title,
          ),
        );
      }
      if (!_canPlay ||
          id != _source.id ||
          generation != _chapterReadGeneration) {
        return;
      }
      _chapters = result;
      _chapterSegments = videoChapterSegments(result, _duration);
      _changed();
    } catch (_) {
      // Chapter metadata is optional.
    }
  }

  void _saveSettings() =>
      unawaited(widget.music.settings.save().catchError((Object _) {}));

  void _markWatched() {
    if (!_data.setWatched(_source, true)) return;
    _saveSettings();
    widget.onWatched?.call();
  }

  void _recordWatching(Duration position) {
    final state = _player!.state;
    if (!_canPlay ||
        _opening ||
        _error != null ||
        !state.playing ||
        state.buffering ||
        state.completed) {
      _watchSample = null;
      return;
    }
    final now = widget.watchElapsed?.call() ?? _watchClock.elapsed;
    final previous = _watchSample;
    _watchSample = (now, position);
    if (previous == null || !state.rate.isFinite || state.rate <= 0) return;

    final elapsed = now - previous.$1;
    final advanced = position - previous.$2;
    if (elapsed <= Duration.zero ||
        elapsed > const Duration(seconds: 5) ||
        advanced <= Duration.zero) {
      return;
    }
    final playbackMilliseconds = advanced.inMicroseconds / (1000 * state.rate);
    // Allow for position event jitter, and reject seek-sized jumps.
    if (playbackMilliseconds > elapsed.inMilliseconds + 500) return;
    final amount = math.min(
      elapsed.inMilliseconds,
      playbackMilliseconds.round(),
    );
    if (amount == 0) return;
    _data.recordWatching(
      _source,
      Duration(milliseconds: amount),
      newPlay: !_countedVideoPlay,
    );
    _countedVideoPlay = _watchingDirty = true;
  }

  void _saveProgress() {
    var changed = _watchingDirty;
    _watchingDirty = false;
    if (_positionReady &&
        !_closed &&
        !_invalidated &&
        !_opening &&
        _error == null) {
      final id = _source.id;
      if (!_hasHistoryRecord || _data.history.containsKey(id)) {
        final old = _data.positions[id];
        if (old != _position) {
          _data.remember(id, _position, _duration);
          changed = changed || old != _data.positions[id];
        }
      }
    }
    if (changed) _saveSettings();
  }

  Future<void> _switchTo(int index, {bool automatic = false}) async {
    if (_opening ||
        _recovering ||
        index < 0 ||
        index >= _queue.length ||
        index == _index) {
      return;
    }
    final next = _queue[index];
    final track = next.telegram;
    if (!next.canPlay) return;
    if (track != null && !widget.telegram.ready &&
        !widget.telegram.offline.contains(track.id, video: true)) {
      _notice('Reconnect Telegram to play this video.');
      return;
    }
    _saveProgress();
    final switchingEpisode =
        !_waitingForVideo && _error == null && _source.canPlay;
    _index = index;
    _refreshedReference = false;
    _countedVideoPlay = false;
    _usingOfflineVideo = false;
    _preloadCandidate = null;
    _shuffleNext = null;
    await _open(
      switchingEpisode: switchingEpisode,
      hideControlsUntilTap: automatic,
    );
  }

  int get _nextIndex {
    if (!_shuffle || _queue.length < 2) return _index + 1;
    return _shuffleNext ??= () {
      final pick = math.Random().nextInt(_queue.length - 1);
      return pick >= _index ? pick + 1 : pick;
    }();
  }

  Future<void> _step(int direction) =>
      _switchTo(direction > 0 ? _nextIndex : _index + direction);

  void _queueChanged() {
    _shuffleNext = null;
    _updateNextPreload();
    _changed();
  }

  void _cancelNextPreload() {
    _preloadGeneration++;
    _preloadCandidate = null;
    unawaited(widget.proxy.preload(null));
  }

  void _updateNextPreload() {
    if (!_canPlay || _opening || _waitingForVideo || _error != null) return;
    if (!widget.music.settings.preloadNextVideo) {
      if (_preloadCandidate != null || widget.proxy.hasPreload) {
        _cancelNextPreload();
      }
      return;
    }
    final next = _nextIndex;
    final reference =
        !_preloadBrowsingBlocked &&
            widget.telegram.ready &&
            next < _queue.length
        ? _queue[next].telegram
        : null;
    final candidate =
        reference != null &&
            reference.id != _source.telegram?.id &&
            (reference.fileId == null ||
                reference.fileId != _source.telegram?.fileId) &&
            !widget.telegram.offline.contains(reference.id, video: true) &&
            !widget.telegram.offline.saving(reference.id, video: true)
        ? reference
        : null;
    if (candidate?.id != _preloadCandidate) _cancelNextPreload();
    final state = _player?.state;
    if (candidate == null ||
        _appInBackground ||
        state == null ||
        state.buffering ||
        state.completed) {
      return;
    }
    unawaited(widget.proxy.pausePreload(false));
    if (_preloadCandidate == candidate.id) return;
    _preloadCandidate = candidate.id;
    unawaited(_preloadNextVideo(candidate, ++_preloadGeneration));
  }

  Future<void> _preloadNextVideo(Track reference, int generation) async {
    try {
      final track = reference.fileId == null
          ? await widget.telegram.restoreVideo(reference)
          : reference;
      if (track == null ||
          !_canPlay ||
          !widget.telegram.ready ||
          generation != _preloadGeneration ||
          _preloadCandidate != reference.id ||
          widget.telegram.offline.contains(reference.id, video: true) ||
          widget.telegram.offline.saving(reference.id, video: true)) {
        return;
      }
      final source = VideoSource.telegram(track);
      final next = _nextIndex;
      if (next >= _queue.length || _queue[next].id != source.id) return;
      _queue[next] = source;
      await widget.proxy.preload(track, duration: _data.durationOf(source));
    } catch (_) {
      // The next video can still open through the foreground reader.
    }
  }

  Future<void> _advanceOrResumeMusic() async {
    if (_data.autoAdvance &&
        (_index + 1 < _queue.length || _shuffle && _queue.length > 1)) {
      await _switchTo(_nextIndex, automatic: true);
    }
    if (_canPlay && _player?.state.completed == true) await _resumeMusic();
  }

  Future<void> _takeAudioFocus() async {
    await widget.music.pauseForVideo();
    if (_canPlay && await _session?.setActive(true) == false) {
      throw StateError('Audio focus unavailable');
    }
  }

  Future<void> _resumeMusic() => widget.music.finishVideo(_releaseAudioFocus);

  Future<void> _releaseAudioFocus() async {
    await _session?.setActive(false);
  }

  Future<void> _seek(Duration target) async {
    if (!_canPlay ||
        _player == null ||
        _opening ||
        _duration <= Duration.zero) {
      return;
    }
    final position = Duration(
      milliseconds: target.inMilliseconds.clamp(0, _duration.inMilliseconds),
    );
    _watchSample = null;
    await _player!.seek(position);
    _positionReady = true;
    if (_player?.state.playing == false) _saveProgress();
  }

  Future<void> _togglePlayback() async {
    if (!_canPlay || _opening || _player == null) return;
    _foregroundCheck?.cancel();
    final player = _player!;
    if (player.state.playing) {
      await player.pause();
      _saveProgress();
      return;
    }
    if (player.state.completed) {
      await _seek(Duration.zero);
    }
    if (!_canPlay) return;
    try {
      await _takeAudioFocus();
      if (_canPlay) await player.play();
    } catch (_) {
      await _releaseStep(_resumeMusic, 'restore music playback');
      rethrow;
    }
  }

  Future<void> _setZoom(double zoom, {double? x, double? y}) async {
    if (!_canPlay || _player == null) return;
    _zoom = zoom.clamp(-1, 2);
    _panX = (x ?? _panX).clamp(-1, 1);
    _panY = (y ?? _panY).clamp(-1, 1);
    await _native.setProperty('video-zoom', _zoom.toStringAsFixed(3));
    if (!_canPlay) return;
    await _native.setProperty('video-pan-x', _panX.toStringAsFixed(3));
    if (!_canPlay) return;
    await _native.setProperty('video-pan-y', _panY.toStringAsFixed(3));
  }

  Future<void> _applyOrientation() async {
    if (!Platform.isAndroid || _closed) return;
    final orientation = widget.minimized ? _Orientation.free : _orientation;
    // Keep startup in landscape. After it starts, use the decoder's display
    // dimensions, which already account for rotation metadata.
    final state = _acceptVideoParams && _startupTimeout?.isActive != true
        ? _player?.state
        : null;
    final width = state?.width ?? 0;
    final height = state?.height ?? 0;
    final allowed = switch (orientation) {
      _Orientation.video when width > 0 && height > width =>
        _Orientation.sensorPortrait.orientations,
      _Orientation.video => _Orientation.sensorLandscape.orientations,
      _ => orientation.orientations,
    };
    if (listEquals(allowed, _requestedOrientations)) return;
    _requestedOrientations = allowed;
    await _releaseStep(
      () => SystemChrome.setPreferredOrientations(allowed),
      'set video orientation',
    );
  }

  Future<T> _withFilePicker<T>(Future<T> Function() pick) async {
    _selectingFile = true;
    await _updatePip();
    try {
      return await pick();
    } finally {
      _selectingFile = false;
      await _updatePip();
    }
  }

  Future<void> _pictureInPicture() async {
    if (!Platform.isAndroid || !_canPlay) return;
    try {
      await _updatePip();
      if (!_canPlay) return;
      final entered = await _videoWindow.invokeMethod<bool>('pictureInPicture');
      if (entered != true && mounted) {
        _notice('Picture in picture is unavailable on this device.');
      }
    } on PlatformException {
      if (mounted) _notice('Picture in picture is unavailable on this device.');
    }
  }

  @override
  void didUpdateWidget(covariant VideoPlayback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selectionRevision != oldWidget.selectionRevision) {
      final sources = widget.sources, index = widget.initialIndex;
      unawaited(Future<void>.microtask(() => _selectVideo(sources, index)));
    } else if (widget.browsingChannelId != oldWidget.browsingChannelId ||
        !identical(widget.libraryOrder, oldWidget.libraryOrder)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_canPlay) return;
        if (widget.browsingChannelId != oldWidget.browsingChannelId) {
          _preloadBrowsingBlocked =
              widget.browsingChannelId?.toString() != _source.channelId;
          if (_preloadBrowsingBlocked) _cancelNextPreload();
        }
        if (!identical(widget.libraryOrder, oldWidget.libraryOrder)) {
          _applyLibraryOrder();
        }
        _updateNextPreload();
      });
    }
    if (widget.minimized != oldWidget.minimized) {
      if (!_closed) unawaited(_setVideoImmersive(!widget.minimized));
      unawaited(_applyOrientation());
      unawaited(_updatePip());
      unawaited(_updateRefreshRate());
    }
  }

  Future<void> _selectVideo(List<VideoSource> sources, int index) async {
    while (_opening && !_closed) {
      await _openingTask;
    }
    if (_closed || !mounted || !identical(widget.sources, sources)) return;
    final current = _source;
    final selected = sources[index];
    final same =
        current.id == selected.id &&
        (current.telegram?.fileId == selected.telegram?.fileId ||
            selected.telegram?.fileId == null);
    if (!same || _invalidated) {
      _saveProgress();
      _positionReady = false;
      _refreshedReference = _invalidated = false;
      _countedVideoPlay = _usingOfflineVideo = false;
    }
    _queue.reset(sources);
    _index = index;
    if (same) _queue[index] = current;
    _preloadBrowsingBlocked = false;
    _shuffleNext = null;
    if (same && _error == null) {
      _updateNextPreload();
      _changed();
    } else {
      await _open(
        refreshReference: same && _refreshedReference,
        hideControlsUntilTap: !same,
      );
    }
  }

  void _applyLibraryOrder() {
    final order = widget.libraryOrder;
    if (order == null || _queue.length < 2) return;
    if (_queue.hasNativeOrder) {
      if (_queue.applyLibraryOrder(order, _index) case final position?) {
        _index = position;
        _queueChanged();
      }
      return;
    }
    final ranks = {for (var i = 0; i < order.length; i++) order[i].id: i};
    if (_queue.any((entry) => !ranks.containsKey(entry.telegram?.id))) return;
    final current = _source;
    _queue.sort(
      (a, b) => ranks[a.telegram!.id]!.compareTo(ranks[b.telegram!.id]!),
    );
    _index = _queue.indexOf(current);
    _queueChanged();
  }

  void _rememberChannelSettings(void Function(VideoChannelSettings) edit) {
    final channel = _source.channelId;
    if (channel == null) return;
    edit(_data.channels.putIfAbsent(channel, VideoChannelSettings.new));
    _channelSettingsSave?.cancel();
    _channelSettingsSave = Timer(
      const Duration(milliseconds: 300),
      _flushChannelSettings,
    );
  }

  void _flushChannelSettings() {
    final pending = _channelSettingsSave;
    if (pending == null) return;
    pending.cancel();
    _channelSettingsSave = null;
    _saveSettings();
  }

  Future<void> _restorePlaybackLevels(VideoSource source) async {
    if (!_canPlay) return;
    final channelId = source.channelId;
    final settings = _data.channels[channelId];
    final player = _player!;
    final volume =
        (channelId == null ? _localVolume : settings?.volume) ?? _defaultVolume;
    final level = volume.clamp(0, _data.volumeBoost ? 130 : 100).toDouble();
    if (player.state.volume != level) await player.setVolume(level);
    if (!_canPlay) return;
    final picture = channelId == null
        ? _localPictureBrightness
        : settings?.pictureBrightness;
    if (picture != null || _pictureBrightnessChanged) {
      try {
        await _native.setProperty(
          'brightness',
          picture?.toString() ?? _defaultPictureBrightness,
        );
        _pictureBrightnessChanged = picture != null;
      } catch (_) {
        // Picture controls are optional on some video outputs.
      }
    }
    if (_canPlay && Platform.isAndroid) {
      await _applyWindowBrightness(
        channelId == null ? _localBrightness : settings?.brightness,
      );
    }
  }

  Future<void> _setVideoVolume(double volume) async {
    if (!_canPlay || _opening) return;
    if (_source.channelId == null) _localVolume = volume;
    _rememberChannelSettings((settings) => settings.volume = volume);
    await _player!.setVolume(volume);
  }

  bool get _supportsBrightnessGestures =>
      defaultTargetPlatform == TargetPlatform.android;

  Future<void> _setBrightness(double value) async {
    if (!_canPlay || _opening || !_supportsBrightnessGestures) return;
    final level = value.clamp(.01, 1.0);
    if (_source.channelId == null) _localBrightness = level;
    _rememberChannelSettings((settings) => settings.brightness = level);
    await _applyWindowBrightness(level);
  }

  Future<void> _applyWindowBrightness(double? value) async {
    try {
      if (value != null || _brightnessChanged) {
        await _videoWindow.invokeMethod<void>('brightness', value);
        _brightnessChanged = value != null;
      }
      _brightness =
          value ?? await _videoWindow.invokeMethod<double>('getBrightness');
    } on PlatformException {
      // Ignore devices that do not expose per-window brightness.
    } on MissingPluginException {
      // Widget tests do not have an Android window.
    }
  }

  void _notice(String text) {
    if (!mounted || _closed) return;
    showAuralisNotice(context, text, replace: true);
  }

  Future<void> _releaseStep(Future<void> Function() action, String step) async {
    try {
      await action();
    } catch (_) {
      debugPrint('Video shutdown: could not $step.');
    }
  }

  Future<void> _release(
    VideoPlayback playback, {
    required bool detachSurface,
  }) async {
    if (!detachSurface ||
        _opening ||
        Platform.isAndroid ||
        _player?.state.buffering == true) {
      // Close active HTTP sockets so mpv can abort a read during shutdown.
      // Keep the Telegram file buffer until the decoder has stopped.
      await _releaseStep(playback.proxy.interrupt, 'interrupt video reads');
    }
    await _releaseStep(() async {
      await _openingTask;
    }, 'finish opening media');
    for (final subscription in _subscriptions) {
      await _releaseStep(subscription.cancel, 'detach playback listener');
    }
    await _releaseStep(() => _shaderUpdates, 'finish video filter changes');
    await _releaseStep(() => _trackUpdates, 'finish track changes');
    if (Platform.isWindows) {
      // Unload playback while the Windows renderer can still consume its last
      // update. Disposing the player also tears down the native texture.
      await _releaseStep(() async {
        await _player?.stop();
      }, 'stop Windows video playback');
    }
    if (detachSurface && mounted && _video != null) {
      setState(() => _surfaceDetached = true);
      if (WidgetsBinding.instance.framesEnabled) {
        await WidgetsBinding.instance.endOfFrame;
      }
    }
    await _releaseStep(() async {
      await _player?.dispose();
    }, 'release the decoder');
    // The decoder may still be reading the proxy while it stops.
    await _releaseStep(
      () => playback.proxy.stop(keepPreload: detachSurface && _error == null),
      'close the Telegram video stream',
    );
    if (_scripts case final Directory scripts) {
      await _releaseStep(() async {
        await scripts.delete(recursive: true);
      }, 'remove script cache');
    }
    await _releaseStep(
      () => playback.music.finishVideo(_releaseAudioFocus),
      'release audio focus',
    );
    if (Platform.isAndroid) {
      await _releaseStep(_resetAndroidWindow, 'reset the Android video window');
    }
    if (playback.music.releaseVideo == _releaseForExit) {
      playback.music.releaseVideo = null;
    }
  }

  Future<void> _resetAndroidWindow() async {
    try {
      await SystemChrome.setPreferredOrientations([]);
      await _videoWindow.invokeMethod<void>('autoPip', {
        'auto': false,
        'playing': false,
      });
      if (_brightnessChanged) {
        await _videoWindow.invokeMethod<void>('brightness');
      }
      await _videoWindow.invokeMethod<void>('matchRefreshRate');
    } on PlatformException {
      // Window may have closed before the route.
    } on MissingPluginException {
      // Widget tests do not have an Android window.
    }
  }

  Future<void> _releaseForExit() => _beginRelease(detachSurface: true);

  Future<void> _beginRelease({required bool detachSurface}) {
    if (_releaseTask case final Future<void> release) return release;
    _saveProgress();
    _flushChannelSettings();
    _closed = true;
    if (_cancelSourceLookup case final lookup? when !lookup.isCompleted) {
      lookup.complete(null);
    }
    _checkpoint?.cancel();
    _foregroundCheck?.cancel();
    _startupTimeout?.cancel();
    _episodePreviewDelay?.cancel();
    _sleepTimer?.cancel();
    _thermalTimer?.cancel();
    widget.music.viewChanges.removeListener(_musicChanged);
    widget.telegram.removeListener(_authorizationChanged);
    WidgetsBinding.instance.removeObserver(this);
    if (Platform.isAndroid) {
      unawaited(_setVideoImmersive(false));
      _videoWindow.setMethodCallHandler(null);
    }
    final playback = widget;
    final release = _releaseTask = Future<void>.microtask(
      () => _release(playback, detachSurface: detachSurface),
    );
    widget.onRelease?.call(release);
    return release;
  }

  @override
  void dispose() {
    unawaited(_beginRelease(detachSurface: false));
    _changes.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_surfaceDetached) {
      return const PopScope(canPop: false, child: SizedBox.shrink());
    }
    final video = _video;
    final surface = Scaffold(
      backgroundColor: Colors.black,
      body: video == null
          ? ListenableBuilder(
              listenable: _changes,
              builder: (context, _) => Stack(
                fit: StackFit.expand,
                children: [
                  _openingPreview(),
                  SafeArea(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Center(
                          child: _error == null
                              ? const CircularProgressIndicator(
                                  semanticsLabel: 'Opening video',
                                )
                              : _failure(),
                        ),
                        PositionedDirectional(
                          start: 12,
                          top: 6,
                          child: IconButton.filledTonal(
                            onPressed:
                                widget.onBack ??
                                () => Navigator.maybePop(context),
                            tooltip: MaterialLocalizations.of(context)
                                .backButtonTooltip,
                            icon: const Icon(Icons.arrow_back_rounded),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            )
          : Video(
              controller: video,
              fit: _fit.boxFit,
              subtitleViewConfiguration: const SubtitleViewConfiguration(
                visible: false,
              ),
              pauseUponEnteringBackgroundMode: false,
              resumeUponEnteringForegroundMode: false,
              controls: (state) => _VideoHud(this, state),
            ),
    );
    if (widget.onBack == null) return surface;
    return PopScope(
      canPop: widget.minimized || video != null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !widget.minimized && video == null) {
          widget.onBack?.call();
        }
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          Offstage(
            offstage: widget.minimized,
            child: ExcludeFocus(
              excluding: widget.minimized,
              child: TickerMode(enabled: !widget.minimized, child: surface),
            ),
          ),
          if (widget.minimized && MediaQuery.viewInsetsOf(context).bottom == 0)
            Positioned(
              left: 12,
              right: 12,
              bottom:
                  widget.miniBottomInset +
                  MediaQuery.paddingOf(context).bottom +
                  8,
              child: Align(
                alignment: widget.miniBottomInset == 0
                    ? AlignmentDirectional.bottomEnd
                    : Alignment.bottomCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: _miniPlayer(context),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _episodeArtwork(VideoSource source, {required int decodeSize}) =>
      widget.episodeArtwork?.call(source, decodeSize: decodeSize) ??
      const VideoEpisodePlaceholder();

  Widget _openingPreview() {
    if (!_waitingForVideo ||
        _error != null ||
        _episodePreviewDelay?.isActive == true) {
      return const SizedBox.shrink();
    }
    return IgnorePointer(
      key: const ValueKey('video-opening-preview'),
      child: _episodeArtwork(_source, decodeSize: 480),
    );
  }

  Widget _miniPlayer(BuildContext context) {
    return ListenableBuilder(
      listenable: _changes,
      builder: (context, _) => StreamBuilder<bool>(
        stream: _player?.stream.playing,
        builder: (context, _) {
          final playing = _player?.state.playing == true;
          return AuralisOverlayCard(
            key: const ValueKey('video-mini-player'),
            child: Row(
              children: [
                Expanded(
                  child: ListTile(
                    minTileHeight: 58,
                    contentPadding: const EdgeInsetsDirectional.only(
                      start: 8,
                      end: 4,
                    ),
                    horizontalTitleGap: 8,
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: SizedBox.square(
                        dimension: 38,
                        child: _episodeArtwork(
                          _source,
                          decodeSize: videoRowDecodeSize(context),
                        ),
                      ),
                    ),
                    title: Text(
                      _displayTitle(_source),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    subtitle: Text(
                      _error == null ? 'Video playback' : 'Playback error',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: widget.onExpand,
                  ),
                ),
                IconButton.filledTonal(
                  tooltip: playing ? 'Pause video' : 'Play video',
                  onPressed: _loading || _error != null
                      ? null
                      : _togglePlayback,
                  icon: Icon(
                    playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  ),
                ),
                IconButton(
                  tooltip: 'Close video',
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _failure() => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(16, 54, 16, 12),
    child: MediaStatusCard(
      icon: Icons.error_outline_rounded,
      title: _error ?? 'Playback error',
      actions: [
        if (_canPlay)
          FilledButton.tonalIcon(
            onPressed: _recovering
                ? null
                : () => _retry(
                    position: _position > Duration.zero ? _position : null,
                  ),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Retry'),
          ),
      ],
    ),
  );
}
