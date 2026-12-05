import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:audio_session/audio_session.dart';
import 'package:media_kit/media_kit.dart' hide Track;

import 'models.dart';
import 'storage.dart';
import 'data_backup.dart';
import 'telegram/stream_proxy.dart';

typedef RoomPlaybackChange = Map<String, dynamic> Function(
  Map<String, dynamic> state,
);

abstract class AudioBackend extends ChangeNotifier {
  bool playing = false, buffering = false;
  Duration position = Duration.zero,
      duration = Duration.zero,
      buffered = Duration.zero;
  String? error;
  bool get starting => false;
  bool get completed => false;
  Future<int?> visualizerSessionId() async => null;
  VoidCallback? onCompleted;
  Future<void> open(String uri, {bool play = true, Duration? start});
  Future<void> toggle();
  Future<void> setPlaying(bool value, {bool keepFocus = false}) async {
    if (playing != value) await toggle();
  }

  Future<void> seek(Duration value);
  Future<void> volume(double value);
  Future<void> stop();
  Future<void> shutdown();
}

class MpvBackend extends AudioBackend {
  MpvBackend({this.session}) {
    MediaKit.ensureInitialized();
    _player = _newPlayer();
    _bindPlayer();
  }

  Player _newPlayer() => Player(
    configuration: const PlayerConfiguration(
      title: 'Auralis',
      bufferSize: 8 * 1024 * 1024,
    ),
  );

  void _bindPlayer() {
    final player = _player;
    _subscriptions.addAll([
      player.stream.playing.listen((v) {
        if (!identical(player, _player)) return;
        if (playing == v) return;
        playing = v;
        notifyListeners();
      }),
      player.stream.buffering.listen((v) {
        if (!identical(player, _player)) return;
        if (buffering == v) return;
        buffering = v;
        notifyListeners();
      }),
      player.stream.position.listen((v) {
        if (!identical(player, _player)) return;
        if (v > Duration.zero) _starting = false;
        position = v;
        notifyListeners();
      }),
      player.stream.duration.listen((v) {
        if (!identical(player, _player)) return;
        if (duration == v) return;
        duration = v;
        notifyListeners();
      }),
      player.stream.buffer.listen((v) {
        if (!identical(player, _player)) return;
        if (buffered == v) return;
        buffered = v;
        notifyListeners();
      }),
      player.stream.error.listen((_) {
        if (!identical(player, _player)) return;
        _starting = false;
        error = 'Audio could not be decoded or the source is unavailable.';
        notifyListeners();
      }),
      player.stream.completed.listen((v) {
        if (!identical(player, _player)) return;
        if (v && player.state.completed) onCompleted?.call();
      }),
    ]);
  }
  late Player _player;
  late final Future<void> _configuration = _configure();
  final AudioSession? session;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  bool _starting = false;
  int? _androidMusicSession;

  @override
  bool get starting => _starting && playing;
  @override
  bool get completed => _player.state.completed;

  Future<void> _configure([Player? player]) async {
    final native = (player ?? _player).platform as NativePlayer;
    // media_kit defaults to five seconds. An uncached Telegram seek can need
    // longer before the loopback proxy receives its first bytes.
    await native.setProperty('network-timeout', '60');
    // Music artwork is handled by the app, so mpv only needs the audio track.
    await native.setProperty('vid', 'no');
    // Give a cold Telegram stream enough lead time to survive its first refill.
    await native.setProperty('cache-pause-wait', '3');
    await native.setProperty('cache-pause-initial', 'yes');
    if (Platform.isAndroid) {
      try {
        const visualizer = MethodChannel('app.auralis/visualizer');
        final id = await visualizer.invokeMethod<int>('prepareMusicSession');
        if (id == null || id <= 0) return;
        await native.setProperty('audiotrack-session-id', '$id');
        if (await native.getProperty('options/audiotrack-session-id') !=
            '$id') {
          return;
        }
        // Only Music uses this session. Keep OpenSL ES available if this
        // device or its current output route cannot open an AudioTrack.
        await native.setProperty('ao', 'audiotrack,opensles');
        _androidMusicSession = id;
      } on PlatformException {
        // The optional visualizer bridge cannot prevent music playback.
      } on MissingPluginException {
        // Headless/test engines may omit the capture plugin.
      }
    }
  }

  ({String uri, Player player})? _preparedMix;
  Future<void> _mixPreparation = Future.value();
  Future<bool>? _mixFade;
  int _mixRevision = 0;
  double _outputVolume = 100;

  Future<void> prepareMix(String? uri) {
    final revision = ++_mixRevision;
    final previous = _mixPreparation, fade = _mixFade;
    final task = () async {
      await previous;
      await fade;
      if (revision != _mixRevision) return;
      final old = _preparedMix;
      _preparedMix = null;
      try {
        await old?.player.dispose();
        if (uri == null || revision != _mixRevision) return;
        final prepared = _newPlayer();
        try {
          await _configure(prepared);
          await prepared.setVolume(0);
          await prepared.open(Media(uri), play: false);
          if (revision == _mixRevision) {
            _preparedMix = (uri: uri, player: prepared);
            return;
          }
        } catch (_) {
          // The normal single-player path can still open the next item.
        }
        await prepared.dispose();
      } catch (_) {
        // Preloading is optional and may finish during shutdown.
      }
    }();
    return _mixPreparation = task;
  }

  Future<void> _cancelMix() async {
    if (_mixFade == null && _preparedMix == null) {
      ++_mixRevision;
      return;
    }
    await prepareMix(null);
  }

  Future<double?> _bpm(Player player) async {
    try {
      final native = player.platform as NativePlayer;
      for (final field in ['BPM', 'TBPM']) {
        final value = await native.getProperty('metadata/by-key/$field').timeout(
          const Duration(milliseconds: 200),
          onTimeout: () => '',
        );
        final bpm = double.tryParse(value);
        if (bpm != null && bpm >= 55 && bpm <= 200) return bpm;
      }
    } catch (_) {
      // Many music files have no tempo tag.
    }
    return null;
  }

  Future<bool> fadeToMix(String uri, bool Function() active) async {
    final prepared = _preparedMix;
    if (prepared == null ||
        prepared.uri != uri ||
        _mixFade != null ||
        prepared.player.state.duration < const Duration(seconds: 10)) {
      return false;
    }
    final task = _fadeTo(prepared.player, _mixRevision, active);
    _mixFade = task;
    try {
      return await task;
    } finally {
      if (identical(_mixFade, task)) _mixFade = null;
    }
  }

  Future<bool> _fadeTo(Player incoming, int revision, bool Function() active) async {
    final outgoing = _player;
    bool current() => revision == _mixRevision && active();
    var transferred = false;
    try {
      final bpm = await _bpm(outgoing);
      final nextBpm = await _bpm(incoming);
      if (!current() ||
          (bpm != null && nextBpm != null && (nextBpm - bpm).abs() / bpm > .16)) {
        return false;
      }
      final beatLength = bpm == null ? null : 60000 / bpm;
      final requested = beatLength == null ? 1600 : (beatLength * (bpm! < 100 ? 2 : 4)).round();
      final remaining = (duration - position).inMilliseconds - 200;
      final span = min(remaining, requested).clamp(0, 2400);
      if (span < 550) return false;

      await incoming.play();
      final ready = Stopwatch()..start();
      while (current() && ready.elapsedMilliseconds < 200 &&
          (incoming.state.position == Duration.zero || incoming.state.buffering)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      if (!current() ||
          incoming.state.position == Duration.zero ||
          incoming.state.buffering) {
        return false;
      }

      final fade = Stopwatch()..start();
      while (current() && !incoming.state.buffering) {
        final progress = min(1.0, fade.elapsedMilliseconds / span);
        final radians = progress * pi / 2;
        await Future.wait([
          outgoing.setVolume(_outputVolume * pow(cos(radians), 1 / 3).toDouble()),
          incoming.setVolume(_outputVolume * pow(sin(radians), 1 / 3).toDouble()),
        ]);
        if (progress >= 1) break;
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      if (!current() || incoming.state.buffering) return false;

      final subscriptions = _subscriptions.toList();
      _subscriptions.clear();
      _preparedMix = null;
      _player = incoming;
      transferred = true;
      _starting = false;
      error = null;
      final state = incoming.state;
      playing = state.playing;
      buffering = state.buffering;
      position = state.position;
      duration = state.duration;
      buffered = state.buffer;
      _bindPlayer();
      notifyListeners();
      unawaited(() async {
        try {
          for (final subscription in subscriptions) {
            await subscription.cancel();
          }
          await outgoing.dispose();
        } catch (_) {
          // The next player is already supplying audio.
        }
      }());
      return true;
    } catch (_) {
      return transferred;
    } finally {
      if (!transferred) {
        try {
          await outgoing.setVolume(_outputVolume);
          await incoming.setVolume(0);
          await incoming.pause();
          await incoming.seek(Duration.zero);
        } catch (_) {
          // Cancellation must not turn a prepared player into a second source.
        }
      }
    }
  }

  @override
  Future<int?> visualizerSessionId() async {
    if (_androidMusicSession == null) return null;
    final native = _player.platform as NativePlayer;
    return await native.getProperty('current-ao') == 'audiotrack'
        ? _androidMusicSession
        : null;
  }

  @override
  Future<void> open(String uri, {bool play = true, Duration? start}) async {
    await _configuration;
    await _cancelMix();
    if (play) await _focus();
    error = null;
    position = start ?? Duration.zero;
    duration = Duration.zero;
    _starting = true;
    try {
      await _player.open(Media(uri, start: start), play: play);
    } catch (_) {
      _starting = false;
      rethrow;
    }
  }

  @override
  Future<void> toggle() => setPlaying(!_player.state.playing);

  @override
  Future<void> setPlaying(bool value, {bool keepFocus = false}) async {
    try {
      error = null;
      if (value) {
        if (!keepFocus) await _focus();
        await _player.play();
      } else {
        await _cancelMix();
        await _player.pause();
        if (!keepFocus) await session?.setActive(false);
      }
    } catch (_) {
      error =
          'Could not change playback. Check audio availability and try again.';
      notifyListeners();
    }
  }

  Future<void> _focus() async {
    if (session != null && !await session!.setActive(true)) {
      throw StateError('Audio focus is unavailable.');
    }
  }

  @override
  Future<void> seek(Duration value) async {
    await _cancelMix();
    await _player.seek(value);
    position = value;
    notifyListeners();
  }

  @override
  Future<void> volume(double value) async {
    _outputVolume = defaultTargetPlatform == TargetPlatform.android ? 100 : value;
    if (_mixFade == null) await _player.setVolume(_outputVolume);
  }
  @override
  Future<void> stop() async {
    await _cancelMix();
    _starting = false;
    await _player.stop();
    await session?.setActive(false);
  }

  @override
  Future<void> shutdown() async {
    await prepareMix(null);
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    await session?.setActive(false);
    await _player.dispose();
    dispose();
  }
}

class PlayerController extends ChangeNotifier {
  PlayerController(
    this.audio,
    this.proxy,
    this.settings, {
    DateTime Function()? now,
    Duration Function()? elapsed,
    this.offlineUri,
    this.restoreTrack,
  }) : _now = now ?? DateTime.now,
       _elapsedOverride = elapsed {
    _restoreQueue();
    _lastViewState = _audioViewState;
    audio.addListener(_audioChanged);
    audio.onCompleted = () => unawaited(_completed());
    _proxyErrors = proxy.errors.listen((value) {
      error = value;
      notifyListeners();
    });
  }
  final Uri? Function(Track)? offlineUri;
  final Future<Track?> Function(Track)? restoreTrack;
  final DateTime Function() _now;
  final Duration Function()? _elapsedOverride;
  final _watch = Stopwatch()..start();
  Duration get _elapsed => _elapsedOverride?.call() ?? _watch.elapsed;
  Track? _listeningTrack;
  Duration _sampleElapsed = Duration.zero,
      _samplePosition = Duration.zero,
      _lastStatsSave = Duration.zero;
  bool _samplePlaying = false, _qualifiedPlay = false;
  int _sessionListened = 0, _statsRevision = 0, _savedStatsRevision = 0;
  bool restoringData = false;
  int _playCountRevision = 0;
  int get playCountRevision => _playCountRevision;
  Future<void> Function()? releaseVideo;
  final _viewChanges = ChangeNotifier();
  final _statsChanges = ChangeNotifier();
  int? _lastStatsSecond;
  late Object _lastViewState;

  /// Structural UI updates, without high-frequency position/buffer ticks.
  /// Existing listeners still receive every event for lyrics, seeking, stats,
  /// sync and integrations; the playback backend and event timing are unchanged.
  Listenable get viewChanges => _viewChanges;

  /// Statistics labels display whole seconds; they do not need native buffer
  /// events or every subsecond position sample to recompute the whole history.
  Listenable get statsChanges => _statsChanges;
  Object get _audioViewState => (
    audio.playing,
    audio.buffering,
    audio.starting,
    audio.completed,
    audio.duration,
    audio.error,
    loading,
    restoringData,
    _qualifiedPlay,
  );

  @override
  void notifyListeners() {
    _lastViewState = _audioViewState;
    super.notifyListeners();
    _viewChanges.notifyListeners();
    _statsChanges.notifyListeners();
  }

  void _audioChanged() {
    _recordListening();
    if (_closed) return;
    _updateAutoMix();
    final state = _audioViewState;
    final changed = state != _lastViewState;
    _lastViewState = state;
    super.notifyListeners();
    if (changed) _viewChanges.notifyListeners();
    final second = audio.position.inSeconds;
    if (changed || second != _lastStatsSecond) {
      _lastStatsSecond = second;
      _statsChanges.notifyListeners();
    }
  }

  @override
  void dispose() {
    _viewChanges.dispose();
    _statsChanges.dispose();
    super.dispose();
  }

  void _recordListening() {
    final elapsed = _elapsed;
    final gap = elapsed - _sampleElapsed;
    final advancement = audio.position - _samplePosition;
    final wasPlaying = _samplePlaying;
    final track = _listeningTrack;
    _samplePlaying =
        !_closed &&
        !restoringData &&
        !loading &&
        track != null &&
        audio.playing &&
        !audio.buffering &&
        audio.error == null;
    _sampleElapsed = elapsed;
    _samplePosition = audio.position;
    // Count only observed playback advancement, bounded by monotonic active time.
    // Long gaps (e.g. suspended PC) and seeks cannot inflate listening totals.
    var playbackCheckpoint = false;
    if (wasPlaying &&
        track != null &&
        gap > Duration.zero &&
        gap <= const Duration(seconds: 5) &&
        advancement > Duration.zero) {
      final amount = min(gap.inMilliseconds, advancement.inMilliseconds);
      if (amount > 0) {
        final firstSample = _sessionListened == 0;
        _sessionListened += amount;
        final duration = audio.duration > Duration.zero
            ? audio.duration
            : track.duration;
        final threshold = duration > Duration.zero
            ? max(1, min(30000, duration.inMilliseconds ~/ 2))
            : 30000;
        final play = !_qualifiedPlay && _sessionListened >= threshold;
        if (play) {
          _qualifiedPlay = true;
          _playCountRevision++;
        }
        playbackCheckpoint = firstSample || play;
        settings.listening.record(track, amount, play ? 1 : 0, _now());
        _statsRevision++;
      }
    }
    if (_statsRevision != _savedStatsRevision &&
        (playbackCheckpoint ||
            !_samplePlaying && wasPlaying ||
            elapsed - _lastStatsSave >= const Duration(seconds: 5))) {
      _rememberMusicPosition();
      _lastStatsSave = elapsed;
      unawaited(_saveListening());
    }
  }

  Future<void> _saveListening({bool failOnError = false}) async {
    if (_statsRevision == _savedStatsRevision) return;
    final revision = _statsRevision;
    try {
      await _saveSettings();
      _savedStatsRevision = max(_savedStatsRevision, revision);
    } catch (_) {
      if (failOnError) rethrow;
    }
  }

  Future<void> flushListeningStats({bool failOnError = false}) async {
    _recordListening();
    final progress = _rememberMusicPosition();
    if (progress && _statsRevision == _savedStatsRevision) {
      await _persist();
    }
    await _saveListening(failOnError: failOnError);
  }

  int _visualizerSeek = 0;
  bool _seekingForVisualizer = false;
  bool get seekingForVisualizer => _seekingForVisualizer;

  Future<void> seek(Duration position, {bool fromRoom = false}) async {
    if (roomPlaybackControl case final control? when !fromRoom) {
      await control((state) => {
        ...state,
        'position': position.inMilliseconds.clamp(0, 86400000),
      });
      return;
    }
    if (followingRoom && !fromRoom) return;
    final seek = ++_visualizerSeek;
    _seekingForVisualizer = true;
    _viewChanges.notifyListeners();
    _recordListening();
    _samplePlaying = false;
    try {
      await audio.seek(position);
    } finally {
      _sampleElapsed = _elapsed;
      _samplePosition = audio.position;
      _samplePlaying =
          !_closed &&
          !loading &&
          _listeningTrack != null &&
          audio.playing &&
          !audio.buffering &&
          audio.error == null;
      if (seek == _visualizerSeek && !_closed) {
        _seekingForVisualizer = false;
        _viewChanges.notifyListeners();
      }
      if (_rememberMusicPosition()) await _persist();
    }
  }

  Future<void> restoreBackup(DataBackup backup) async {
    if (restoringData) throw StateError('A restore is already running.');
    // Revalidate a detached copy before stopping playback or touching settings.
    final checked = DataBackup.parse(backup.encode());
    restoringData = true;
    try {
      await flushListeningStats(failOnError: true);
      await clear();
      final previous = DataBackup.create(settings, _now());
      final snapshot = checked.isPartial
          ? {...previous.snapshot, ...checked.snapshot}
          : checked.snapshot;
      await settings.replaceSnapshot(snapshot, utf8.encode(previous.encode()));
      _savedStatsRevision = _statsRevision;
      error = null;
      if (!_closed) await setVolume(settings.volume, persist: false);
    } finally {
      restoringData = false;
      if (!_closed) notifyListeners();
    }
  }

  final AudioBackend audio;
  final TelegramStreamProxy proxy;
  final AppSettings settings;

  void refreshSettings() {
    if (_closed) return;
    _restoreQueue();
    _playCountRevision++;
    notifyListeners();
  }

  late final StreamSubscription<String> _proxyErrors;
  Future<void>? _openingAudio, _clearing;
  final List<Track> queue = [];
  int index = -1, _generation = 0;
  int _playbackRevision = 0;
  int get playbackRevision => _playbackRevision;
  bool loading = false, _closed = false, _pauseAfterOpen = false;
  bool _focusInterrupted = false,
      _videoInterrupted = false,
      _resumeAfterInterruption = false;
  Future<void>? _pausingForInterruption;
  bool get videoOwnsAudio => _videoInterrupted;
  bool get _startingTrack => loading || audio.starting;

  Future<void> togglePlayback() => setPlayback(!audio.playing);

  Future<void> setPlayback(bool play) async {
    if (followingRoom && roomPlaybackControl == null) return;
    if (play &&
        current == null &&
        queue.isNotEmpty &&
        !_closed &&
        !restoringData) {
      final previous =
          (settings.portableMedia['musicSession']?['queue']
              as Map?)?['current'];
      final resume = queue.indexWhere((track) => track.id == previous);
      await playAt(resume < 0 ? 0 : resume);
      return;
    }
    if (roomPlaybackControl case final control?) {
      final finished = play && audio.duration > Duration.zero &&
          (audio.completed || audio.position >= audio.duration)
          ? current?.id
          : null;
      await control((state) {
        final selected = state['index'] as int;
        final tracks = state['queue'] as List;
        return {
          ...state,
          'playing': play,
          if (finished != null && selected >= 0 && tracks[selected] == finished)
            'position': 0,
        };
      });
      return;
    }
    if (_closed || (play && (restoringData || loading || current == null))) {
      return;
    }
    final generation = _generation;
    _resumeAfterInterruption = false;
    _pauseAfterOpen = loading && !play;
    if (play && _focusInterrupted) {
      _resumeAfterInterruption = true;
      return;
    }
    _focusInterrupted = false;
    if (play) _videoInterrupted = false;
    if (!play && _openingAudio != null) return;
    await _pausingForInterruption;
    if (_closed || generation != _generation) return;
    await audio.setPlaying(play, keepFocus: _videoInterrupted);
    if (!play) await flushListeningStats();
  }

  Future<void> handleAudioInterruption(AudioInterruptionEvent event) async {
    if (_closed) return;
    if (event.begin) {
      if (event.type == AudioInterruptionType.unknown) {
        if (followingRoom) {
          _focusInterrupted = true;
          await pauseRoomPlayback();
        } else {
          await setPlayback(false);
        }
      } else {
        _focusInterrupted = true;
        await _pauseForInterruption();
      }
    } else {
      _focusInterrupted = false;
      await _resumeInterruptedPlayback();
    }
  }

  Future<void>? _videoAudioTransition;

  Future<void> _transitionVideoAudio(Future<void> Function() transition) {
    // A replay or a new video can request audio while the previous video is
    // still resuming music. Finish that change before the next takeover.
    final previous = _videoAudioTransition;
    final operation = previous == null
        ? Future<void>.microtask(transition)
        : previous.then((_) => transition());
    late final Future<void> pending;
    void clear() {
      if (_videoAudioTransition == pending) _videoAudioTransition = null;
    }

    pending = operation.then<void>(
      (_) => clear(),
      onError: (Object _) => clear(),
    );
    _videoAudioTransition = pending;
    return operation;
  }

  Future<void> pauseForVideo() => _transitionVideoAudio(() async {
    if (_closed) return;
    _videoInterrupted = true;
    await _pauseForInterruption();
    if (_openingAudio case final pending?) {
      await pending;
      if (_videoInterrupted && audio.playing) {
        await audio.setPlaying(false, keepFocus: true);
      }
    }
  });

  Future<void> finishVideo(Future<void> Function() releaseFocus) =>
      _transitionVideoAudio(() async {
        if (!_videoInterrupted) return;
        _videoInterrupted = false;
        if (!_focusInterrupted && !_resumeAfterInterruption && !audio.playing) {
          await releaseFocus();
        }
        await _resumeInterruptedPlayback();
      });

  Future<void> _pauseForInterruption() async {
    if (_closed || restoringData || current == null) return;
    if (!_pauseAfterOpen && (audio.playing || loading)) {
      _resumeAfterInterruption = true;
    }
    if (audio.playing && _openingAudio == null) {
      await (_pausingForInterruption ??= audio
          .setPlaying(false, keepFocus: true)
          .whenComplete(() => _pausingForInterruption = null));
    }
  }

  Future<void> _resumeInterruptedPlayback() async {
    await _pausingForInterruption;
    if (_closed ||
        restoringData ||
        loading ||
        current == null ||
        _focusInterrupted ||
        _videoInterrupted ||
        !_resumeAfterInterruption) {
      return;
    }
    _resumeAfterInterruption = false;
    if (!audio.playing) await audio.setPlaying(true);
  }

  bool shuffleEnabled = false;
  List<Track> _shuffleOrder = [];
  Timer? _sleepTimer;
  DateTime? sleepUntil;
  bool sleepAfterTrack = false;
  PlaybackRepeat get repeatMode => settings.repeatMode;
  bool get repeat => repeatMode != PlaybackRepeat.off;
  bool get sleepActive => sleepUntil != null || sleepAfterTrack;

  String? error;
  Track? get current =>
      index >= 0 && index < queue.length ? queue[index] : null;

  final _sharedTrackPattern = RegExp(r'^-?\d{1,19}:\d{1,19}$');
  bool _sharedTrack(Track track) =>
      track.localUri == null && _sharedTrackPattern.hasMatch(track.id);

  ({List<Track> queue, bool shuffle, List<Track> originalOrder})? _beforeRoom;
  bool get followingRoom => _beforeRoom != null;
  bool hostingRoom = false;
  bool _roomCanControlPlayback = false;
  Future<void> Function(RoomPlaybackChange)? roomPlaybackControl;
  bool get roomPlaybackReadOnly =>
      (followingRoom || roomPlaybackControl != null) && !_roomCanControlPlayback;
  set roomCanControlPlayback(bool value) {
    if (_roomCanControlPlayback == value) return;
    _roomCanControlPlayback = value;
    if (!_closed) notifyListeners();
  }
  bool _autoMixing = false;
  (String, String?, int?)? _nextMix;

  void _updateAutoMix() {
    if (_closed || loading || _autoMixing) return;
    final remaining = audio.duration - audio.position;
    final nextIndex = index + 1 < queue.length ? index + 1 :
        repeatMode == PlaybackRepeat.all && queue.length > 1 ? 0 : -1;
    final active = settings.autoMix && !followingRoom && !hostingRoom &&
        !restoringData && !videoOwnsAudio && !sleepAfterTrack &&
        !seekingForVisualizer && audio.playing && !audio.buffering &&
        repeatMode != PlaybackRepeat.one && current != null && nextIndex >= 0 &&
        audio.duration > const Duration(seconds: 20) && remaining > Duration.zero &&
        remaining < const Duration(seconds: 24);
    final backend = audio;
    if (!active) {
      if (_nextMix != null && !audio.completed) {
        _nextMix = null;
        unawaited(proxy.preload(null));
        if (backend is MpvBackend) unawaited(backend.prepareMix(null));
      }
      return;
    }
    final next = queue[nextIndex];
    if (next.localUri != null) return;
    final uri = offlineUri?.call(next)?.toString();
    final candidate = (next.id, uri, next.fileId);
    if (_nextMix != candidate) {
      _nextMix = candidate;
      unawaited(proxy.preload(uri == null && next.fileId != current?.fileId ? next : null));
      if (backend is MpvBackend) unawaited(backend.prepareMix(uri));
    }
    if (backend is MpvBackend && uri != null &&
        remaining <= const Duration(milliseconds: 2800) &&
        remaining >= const Duration(milliseconds: 850) &&
        _lastMixAttempt != (_generation, candidate)) {
      _lastMixAttempt = (_generation, candidate);
      unawaited(_finishAutoMix(backend, next, nextIndex, uri));
    }
  }

  (int, (String, String?, int?))? _lastMixAttempt;

  Future<void> _finishAutoMix(MpvBackend backend, Track next, int target, String uri) async {
    final generation = _generation;
    bool active() => !_closed && generation == _generation &&
        !videoOwnsAudio && !_focusInterrupted && !seekingForVisualizer &&
        !hostingRoom && !followingRoom && !sleepAfterTrack &&
        settings.autoMix && audio.playing && !audio.buffering &&
        target < queue.length && identical(queue[target], next);
    _autoMixing = true;
    try {
      if (!await backend.fadeToMix(uri, active) || generation != _generation || _closed) return;
      final oldStats = flushListeningStats();
      ++_generation;
      ++_playbackRevision;
      index = target;
      _listeningTrack = next;
      _sessionListened = 0;
      _qualifiedPlay = false;
      _sampleElapsed = _elapsed;
      _samplePosition = audio.position;
      _samplePlaying = audio.playing;
      _nextMix = null;
      unawaited(proxy.stop().catchError((Object _) {}));
      settings.recentIds = [
        next.id,
        ...settings.recentIds.where((id) => id != next.id),
      ].take(100).toList();
      _saveQueue();
      await oldStats;
      await _persist();
      if (!_closed) notifyListeners();
    } catch (_) {
      // The adopted native player keeps playing if the library cannot save.
    } finally {
      _autoMixing = false;
      if (!_closed && audio.completed && generation == _generation) unawaited(_completed());
    }
  }

  Future<void> pauseRoomPlayback() async {
    if (followingRoom && audio.playing) await audio.setPlaying(false);
  }

  Map<String, dynamic> _roomQueue(List<Track> tracks, int activeIndex) {
    final available = [
      for (final (offset, track) in tracks.indexed)
        if (_sharedTrack(track)) (offset: offset, id: track.id),
    ];
    final selected = available.indexWhere((item) => item.offset == activeIndex);
    final first = selected < 65 ? 0 : selected - 60;
    return {
      'queue': available.skip(first).take(70).map((item) => item.id).toList(),
      'index': selected < 0 ? -1 : selected - first,
    };
  }

  Map<String, dynamic> roomPlaybackState() => {
    ..._roomQueue(queue, index),
    'playing': audio.playing && !audio.buffering && !loading,
    'position': audio.position.inMilliseconds.clamp(0, 86400000),
  };

  void _publishHostQueue() {
    final control = roomPlaybackControl;
    if (!hostingRoom || control == null) return;
    final ids = _roomQueue(queue, index)['queue'] as List<String>;
    unawaited(control((state) {
      final previous = state['queue'] as List;
      final selected = state['index'] as int;
      final active = selected < 0 ? -1 : ids.indexOf(previous[selected]);
      return active < 0 && selected >= 0
          ? state
          : {...state, 'queue': ids, 'index': active};
    }));
  }

  Future<void> _selectRoomTrack(
    Future<void> Function(RoomPlaybackChange) control,
    List<Track> tracks,
    int selected,
  ) async {
    final next = _roomQueue(tracks, selected);
    if (next['index'] == -1) return;
    await control((state) => {...state, ...next, 'playing': true, 'position': 0});
  }

  Future<void> followRoomQueue(
    List<String> ids,
    int activeIndex,
    Duration Function() position,
    bool play,
    Track? Function(String) findTrack, {
    bool asHost = false,
  }) async {
    if (_closed) return;
    if (!asHost) {
      _beforeRoom ??= (
        queue: List<Track>.of(queue),
        shuffle: shuffleEnabled,
        originalOrder: List<Track>.of(_shuffleOrder),
      );
    }
    if (_closed || restoringData || videoOwnsAudio || _focusInterrupted || loading) return;
    final existing = {for (final track in queue) track.id: track};
    final sameQueue = listEquals(queue.map((track) => track.id).toList(), ids);
    final sameTrack = activeIndex >= 0 && _listeningTrack?.id == ids[activeIndex];
    if (!sameQueue) {
      queue
        ..clear()
        ..addAll([
          for (final id in ids)
            existing[id] ?? findTrack(id) ?? Track(id: id, title: 'Telegram track', artist: '', source: 'Telegram'),
        ]);
    }
    index = activeIndex;
    if (activeIndex < 0) {
      if (audio.playing) await audio.setPlaying(false);
      notifyListeners();
      return;
    }
    if (!sameTrack) {
      await _open(queue[index], start: position(), play: play);
      if (_listeningTrack?.id != ids[activeIndex]) {
        throw const FormatException('This song is unavailable on your Telegram account.');
      }
    } else if (!sameQueue) {
      notifyListeners();
    }
    if (_closed || (!asHost && !followingRoom) || audio.buffering) return;
    final requested = position();
    final target = audio.duration > Duration.zero && requested > audio.duration
        ? audio.duration : requested;
    if ((audio.position - target).inMilliseconds.abs() > (play ? 450 : 160)) {
      await seek(target, fromRoom: true);
    }
    if (audio.playing != play &&
        (!play || audio.duration == Duration.zero || target < audio.duration)) {
      await audio.setPlaying(play);
    }
  }

  Future<void> leaveRoomPlayback() async {
    final previous = _beforeRoom;
    if (previous == null) return;
    try {
      await clear();
    } finally {
      _beforeRoom = null;
      if (!_closed) {
        queue
          ..clear()
          ..addAll(previous.queue);
        index = -1;
        shuffleEnabled = previous.shuffle;
        _shuffleOrder = previous.originalOrder;
        notifyListeners();
      }
    }
  }

  String? _portableTrackId(Track track) {
    if (_sharedTrack(track)) return track.id;
    final fingerprint = settings.localMediaLinks[track.id];
    return fingerprint == null ? null : 'media:$fingerprint';
  }

  Track? get queuedResumeTrack {
    if (current != null || queue.isEmpty) return null;
    final id =
        (settings.portableMedia['musicSession']?['queue'] as Map?)?['current'];
    return queue.where((track) => track.id == id).firstOrNull ?? queue.first;
  }

  bool _rememberMusicPosition() {
    final track = _listeningTrack;
    if (track == null || loading || restoringData) return false;
    final id = _portableTrackId(track);
    if (id == null) return false;
    final positions = settings.portableMedia.putIfAbsent(
      'musicPositions',
      () => {},
    );
    final ms = audio.position.inMilliseconds.clamp(0, 31536000000);
    if (positions[id] == ms || (ms == 0 && !positions.containsKey(id))) {
      return false;
    }
    positions[id] = ms;
    return true;
  }

  Duration? _musicStart(Track track) {
    final id = _portableTrackId(track);
    if (id == null) return null;
    final ms = settings.portableMedia['musicPositions']?[id];
    if (ms is! int || ms <= 0 || ms > 31536000000) return null;
    if (track.duration > Duration.zero &&
        ms >= track.duration.inMilliseconds - 500) {
      return null;
    }
    return Duration(milliseconds: ms);
  }

  void _saveQueue() {
    if (followingRoom) return;
    final existing = settings.portableMedia['musicSession']?['queue'] as Map?;
    final tracks = queue
        .where(_sharedTrack)
        .take(70)
        .map(
          (track) => [
            track.id,
            String.fromCharCodes(track.title.runes.take(60)),
            String.fromCharCodes(track.source.runes.take(36)),
          ],
        )
        .toList();
    if (tracks.isEmpty && existing == null) return;
    final value = {
      'tracks': tracks,
      'current': current?.id,
      'shuffle': shuffleEnabled,
    };
    settings.portableMedia.putIfAbsent('musicSession', () => {})['queue'] =
        value;
  }

  void _restoreQueue() {
    if (followingRoom ||
        roomPlaybackControl != null ||
        loading ||
        audio.playing ||
        current != null ||
        _listeningTrack != null) {
      return;
    }
    final value = settings.portableMedia['musicSession']?['queue'];
    if (value is! Map || value['tracks'] is! List) return;
    final tracks = <Track>[
      for (final row in (value['tracks'] as List).take(70))
        if (row is List &&
            row.length == 3 &&
            _sharedTrackPattern.hasMatch('${row[0]}') &&
            row[1] is String &&
            row[2] is String)
          Track(
            id: row[0] as String,
            title: row[1] as String,
            artist: '',
            source: row[2] as String,
          ),
    ];
    queue
      ..clear()
      ..addAll(tracks);
    index = -1;
    shuffleEnabled = value['shuffle'] == true;
  }

  void toggleRepeat() {
    settings.repeatMode = PlaybackRepeat
        .values[(repeatMode.index + 1) % PlaybackRepeat.values.length];
    notifyListeners();
    unawaited(_persist());
  }

  bool _settingsSaveFailed = false;
  bool get settingsSaveFailed => _settingsSaveFailed;

  void _setSettingsSaveFailed(bool value) {
    if (_closed || _settingsSaveFailed == value) return;
    _settingsSaveFailed = value;
    notifyListeners();
  }

  Future<void> _saveSettings() async {
    try {
      await settings.save();
      _setSettingsSaveFailed(false);
    } catch (_) {
      _setSettingsSaveFailed(true);
      rethrow;
    }
  }

  Future<void> retrySavingChanges() => _persist();

  Future<void> _persist() async {
    try {
      await _saveSettings();
    } catch (_) {
      // The shell offers a retry while the pending changes remain in memory.
    }
  }

  bool isFavorite(Track? track) {
    if (track == null) return false;
    final id = _portableTrackId(track);
    return settings.favoriteIds.contains(track.id) ||
        id != null && settings.favoriteIds.contains(id);
  }

  Future<void> toggleFavorite(Track track) async {
    final id = _portableTrackId(track) ?? track.id;
    final removed = settings.favoriteIds.remove(id);
    final removedLegacy =
        id != track.id && settings.favoriteIds.remove(track.id);
    if (!removed && !removedLegacy) {
      if (settings.favoriteIds.length >= 10000) {
        throw StateError('Favorites is full. Remove a track first.');
      }
      settings.favoriteIds.add(id);
    }
    notifyListeners();
    await _persist();
  }

  String _playlistName(String value, {String? replacing}) {
    final name = value.trim();
    if (name.isEmpty || name.length > 60) {
      throw ArgumentError('Use a playlist name from 1 to 60 characters.');
    }
    if (settings.playlists.keys.any(
      (key) => key != replacing && key.toLowerCase() == name.toLowerCase(),
    )) {
      throw ArgumentError('A playlist with that name already exists.');
    }
    return name;
  }

  Future<String> createPlaylist(String value) async {
    final name = _playlistName(value);
    if (settings.playlists.length >= 100) {
      throw StateError('You can save up to 100 playlists.');
    }
    settings.playlists[name] = [];
    settings.playlistPhotos.remove('music', settings.musicPhotoScope, name);
    notifyListeners();
    await _persist();
    return name;
  }

  Future<String> renamePlaylist(String previous, String value) async {
    if (!settings.playlists.containsKey(previous)) {
      throw StateError('Playlist no longer exists.');
    }
    final name = _playlistName(value, replacing: previous);
    settings.playlists = {
      for (final entry in settings.playlists.entries)
        (entry.key == previous ? name : entry.key): entry.value,
    };
    settings.playlistPhotos.rename(
      'music',
      settings.musicPhotoScope,
      previous,
      name,
    );
    notifyListeners();
    await _persist();
    return name;
  }

  Future<void> deletePlaylist(String name) async {
    settings.playlists.remove(name);
    settings.playlistPhotos.remove('music', settings.musicPhotoScope, name);
    notifyListeners();
    await _persist();
  }

  Future<void> addToPlaylist(String name, Track track) async {
    final ids = settings.playlists[name];
    if (ids == null) throw StateError('Playlist no longer exists.');
    if (ids.contains(track.id)) return;
    if (ids.length >= 5000) throw StateError('This playlist is full.');
    ids.add(track.id);
    notifyListeners();
    await _persist();
  }

  Future<void> removeFromPlaylist(String name, Track track) async {
    settings.playlists[name]?.remove(track.id);
    notifyListeners();
    await _persist();
  }

  void playNext(Track track) {
    if (followingRoom || track.localUri != null) return;
    queue.insert(index + 1, track);
    _saveQueue();
    unawaited(_persist());
    notifyListeners();
  }

  void setSleepTimer(Duration duration) {
    if (duration <= Duration.zero || duration > const Duration(hours: 24)) {
      throw ArgumentError('Choose a duration between one second and 24 hours.');
    }
    cancelSleepTimer();
    sleepUntil = DateTime.now().add(duration);
    _sleepTimer = Timer(duration, () => unawaited(_finishSleep()));
    notifyListeners();
  }

  void sleepAtTrackEnd() {
    if (current == null) throw StateError('Play a track first.');
    cancelSleepTimer();
    sleepAfterTrack = true;
    notifyListeners();
  }

  void cancelSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    sleepUntil = null;
    sleepAfterTrack = false;
    _pauseAfterOpen = false;
    if (!_closed) notifyListeners();
  }

  Future<void> _finishSleep() async {
    cancelSleepTimer();
    try {
      await setPlayback(false);
    } catch (_) {
      if (!_closed) {
        error = 'Could not pause playback when the sleep timer ended.';
      }
    }
    if (!_closed) notifyListeners();
  }

  Future<void> _completed() async {
    if (followingRoom || _autoMixing || _closed || loading || _clearing != null || restoringData) {
      return;
    }
    final generation = _generation;
    await flushListeningStats();
    if (_closed || generation != _generation) return;
    _sessionListened = 0;
    _qualifiedPlay = false;
    if (sleepAfterTrack) {
      await _finishSleep();
    } else if (repeatMode == PlaybackRepeat.one && current != null) {
      try {
        await seek(Duration.zero);
        if (generation == _generation && !_closed) {
          _playbackRevision++;
          notifyListeners();
          if (!audio.playing) await setPlayback(true);
        }
      } catch (_) {
        if (!_closed) {
          error = 'Could not repeat this track.';
          notifyListeners();
        }
      }
    } else {
      if (hostingRoom && roomPlaybackControl != null &&
          index + 1 >= queue.length && repeatMode == PlaybackRepeat.off) {
        await setPlayback(false);
      } else {
        await next(automatic: true);
      }
    }
  }

  Future<void> playAt(int target) async {
    if (roomPlaybackControl case final control?) {
      if (target >= 0 && target < queue.length) {
        await _selectRoomTrack(control, queue, target);
      }
      return;
    }
    if (followingRoom) return;
    if (_clearing case final pending?) await pending;
    if (_closed || restoringData) return;
    if (target < 0 || target >= queue.length || queue[target].localUri != null) return;
    if (_startingTrack && target == index) return;
    _videoInterrupted = false;
    _resumeAfterInterruption = _focusInterrupted;
    index = target;
    await _open(queue[target]);
  }

  Future<void> play(Track track, {List<Track>? from}) async {
    if (roomPlaybackControl case final control?) {
      if (!_sharedTrack(track)) return;
      final tracks = from ?? queue;
      final selected = tracks.indexWhere((item) => item.id == track.id);
      await (selected < 0
          ? _selectRoomTrack(control, [...tracks, track], tracks.length)
          : _selectRoomTrack(control, tracks, selected));
      return;
    }
    if (followingRoom || track.localUri != null) return;
    if (_clearing case final pending?) await pending;
    if (_closed || restoringData) return;
    if (_startingTrack && track.id == current?.id) return;
    _videoInterrupted = false;
    _resumeAfterInterruption = _focusInterrupted;
    if (from != null) {
      queue
        ..clear()
        ..addAll(from.where((item) => item.localUri == null));
      index = queue.indexWhere((t) => t.id == track.id);
    } else {
      index = queue.indexWhere((t) => t.id == track.id);
      if (index < 0) {
        queue.add(track);
        index = queue.length - 1;
      }
    }
    if (index < 0) return;
    if (from != null && shuffleEnabled) _shuffleUpcoming();
    await _open(track);
  }

  Future<void> _open(
    Track track, {
    Duration? start,
    bool play = true,
    ({int milliseconds, bool qualified}) listening = (
      milliseconds: 0,
      qualified: false,
    ),
  }) async {
    if (track.localUri != null) return;
    final saving = flushListeningStats();
    _samplePlaying = false;
    _listeningTrack = null;
    var opened = false;
    final generation = ++_generation;
    _pauseAfterOpen = !play;
    loading = true;
    error = null;
    notifyListeners();
    try {
      if (track.fileId == null &&
          _sharedTrack(track) &&
          offlineUri?.call(track) == null &&
          restoreTrack != null) {
        final resolved = await restoreTrack!(track);
        if (generation != _generation || _closed) return;
        if (resolved == null || resolved.localUri != null) {
          throw StateError('Saved track is unavailable.');
        }
        if (index >= 0 && index < queue.length && queue[index].id == track.id) {
          queue[index] = resolved;
        }
        track = resolved;
      }
      final Uri uri;
      final download = offlineUri?.call(track);
      if (download != null) {
        await proxy.stop();
        uri = download;
      } else {
        uri = await proxy.uri(track);
      }
      if (generation != _generation || _closed) return;
      final previous = _openingAudio;
      final opening = Completer<void>();
      _openingAudio = opening.future;
      try {
        if (previous != null) await previous;
        if (generation != _generation || _closed) return;
        await audio.open(
          uri.toString(),
          play: !_pauseAfterOpen && !_focusInterrupted && !_videoInterrupted,
          start: start ?? _musicStart(track),
        );
      } finally {
        opening.complete();
        if (identical(_openingAudio, opening.future)) _openingAudio = null;
      }
      if (generation != _generation || _closed) return;
      if (_pauseAfterOpen) {
        await audio.setPlaying(false, keepFocus: _videoInterrupted);
      } else if ((_focusInterrupted || _videoInterrupted) && audio.playing) {
        await _pauseForInterruption();
      }
      await saving;
      if (generation != _generation || _closed) return;
      opened = true;
      _saveQueue();
      settings.recentIds = [
        track.id,
        ...settings.recentIds.where((id) => id != track.id),
      ].take(100).toList();
      await _persist();
    } catch (_) {
      if (generation == _generation) {
        error = 'Could not open this track. Check the Telegram connection and native libraries.';
      }
    } finally {
      if (generation == _generation) {
        loading = false;
        _pauseAfterOpen = false;
        if (opened) {
          _playbackRevision++;
          _listeningTrack = track;
          _sessionListened = listening.milliseconds;
          _qualifiedPlay = listening.qualified;
          _sampleElapsed = _elapsed;
          _samplePosition = audio.position;
          _samplePlaying =
              audio.playing && !audio.buffering && audio.error == null;
          await _resumeInterruptedPlayback();
        } else {
          _resumeAfterInterruption = false;
        }
        if (generation == _generation && !_closed) {
          notifyListeners();
          if (opened && audio.completed) unawaited(_completed());
        }
      }
    }
  }

  /// Temporarily release TDLib's download offset for an explicit song export.
  Future<T> withAudioReleased<T>(
    Track track,
    Future<T> Function() action,
  ) async {
    final id = track.fileId;
    if (id == null || !proxy.isStreaming(id)) return action();
    if (_closed || loading || restoringData || current?.fileId != id) {
      throw StateError(
        'Wait until this song finishes opening, then try again.',
      );
    }
    final generation = ++_generation;
    final position = audio.position;
    final wasPlaying = audio.playing || _resumeAfterInterruption;
    await flushListeningStats();
    await audio.stop();
    if (generation != _generation || _closed) {
      throw StateError('The current song changed. Try again.');
    }
    await proxy.stop();
    try {
      return await action();
    } finally {
      if (generation == _generation && !_closed) {
        final uri = await proxy.uri(track);
        if (generation == _generation && !_closed) {
          await audio.open(uri.toString(), play: false);
          if (generation == _generation && !_closed) await audio.seek(position);
          if (wasPlaying &&
              generation == _generation &&
              !_closed &&
              !_focusInterrupted &&
              !_videoInterrupted) {
            await audio.setPlaying(true);
          }
        }
      }
    }
  }

  void enqueue(Track track) {
    if (followingRoom || track.localUri != null) return;
    queue.add(track);
    _publishHostQueue();
    _saveQueue();
    unawaited(_persist());
    notifyListeners();
  }

  Future<void> next({bool automatic = false}) async {
    if (queue.isEmpty) return;
    if (index + 1 < queue.length) {
      await playAt(index + 1);
    } else if (repeatMode != PlaybackRepeat.off) {
      await playAt(0);
    } else if (!automatic && current == null) {
      await playAt(0);
    }
  }

  Future<void> previous() async {
    if (audio.position > const Duration(seconds: 3)) {
      await seek(Duration.zero);
    } else if (index > 0) {
      await playAt(index - 1);
    }
  }

  void reorder(int oldIndex, int newIndex) {
    if (followingRoom) return;
    final item = queue.removeAt(oldIndex);
    queue.insert(newIndex, item);
    if (index == oldIndex) {
      index = newIndex;
    } else if (oldIndex < index && newIndex >= index) {
      index--;
    } else if (oldIndex > index && newIndex <= index) {
      index++;
    }
    _publishHostQueue();
    _saveQueue();
    unawaited(_persist());
    notifyListeners();
  }

  void _shuffleUpcoming() {
    _shuffleOrder = queue.skip(index + 1).toList();
    queue.replaceRange(
      index + 1,
      queue.length,
      [..._shuffleOrder]..shuffle(Random.secure()),
    );
  }

  void shuffle() {
    if (followingRoom) return;
    shuffleEnabled = !shuffleEnabled;
    if (shuffleEnabled) {
      _shuffleUpcoming();
    } else {
      final remaining = queue.skip(index + 1).toList();
      final ordered = <Track>[];
      for (final track in _shuffleOrder) {
        final position = remaining.indexWhere((t) => identical(t, track));
        if (position >= 0) ordered.add(remaining.removeAt(position));
      }
      queue.replaceRange(index + 1, queue.length, [...ordered, ...remaining]);
      _shuffleOrder = [];
    }
    _publishHostQueue();
    _saveQueue();
    unawaited(_persist());
    notifyListeners();
  }

  Future<void> setVolume(double value, {bool persist = true}) async {
    final volume = value.clamp(0.0, 100.0);
    settings.volume = volume;
    notifyListeners();
    try {
      await audio.volume(volume);
      if (persist) await settings.save();
    } catch (_) {
      error = 'Could not apply or save the volume setting.';
      notifyListeners();
    }
  }

  Future<AsyncCallback?> dismissQueue() async {
    if (followingRoom) return null;
    if (roomPlaybackControl != null) {
      await setPlayback(false);
      return null;
    }
    final track = current;
    if (track == null || _closed || restoringData || _clearing != null) {
      return null;
    }
    _recordListening();
    final tracks = List<Track>.of(queue);
    final selected = index;
    final position = loading ? Duration.zero : audio.position;
    final wasPlaying =
        !_pauseAfterOpen &&
        (loading || audio.playing || _resumeAfterInterruption);
    final wasShuffled = shuffleEnabled;
    final shuffleOrder = _shuffleOrder;
    final listening = (
      milliseconds: _sessionListened,
      qualified: _qualifiedPlay,
    );
    final deadline = sleepUntil;
    final sleepAtEnd = sleepAfterTrack;
    final generation = _generation + 1;
    await clear();

    bool canRestore() =>
        !_closed &&
        !restoringData &&
        _clearing == null &&
        _generation == generation &&
        queue.isEmpty;
    if (!canRestore()) return null;

    return () async {
      if (!canRestore()) return;
      queue.addAll(tracks);
      index = selected;
      shuffleEnabled = wasShuffled;
      _shuffleOrder = shuffleOrder;

      final remaining = deadline?.difference(DateTime.now());
      final play =
          wasPlaying && (remaining == null || remaining > Duration.zero);
      if (sleepAtEnd) {
        sleepAtTrackEnd();
      } else if (remaining != null && remaining > Duration.zero) {
        const maxSleep = Duration(hours: 24);
        setSleepTimer(remaining > maxSleep ? maxSleep : remaining);
      }
      _resumeAfterInterruption =
          play && (_focusInterrupted || _videoInterrupted);
      await _open(track, start: position, play: play, listening: listening);
    };
  }

  Future<void> clear() => _clearing ??= _clear().whenComplete(() {
    _clearing = null;
  });

  Future<void> _clear() async {
    ++_generation;
    _resumeAfterInterruption = _focusInterrupted = false;
    await flushListeningStats();
    _samplePlaying = false;
    _listeningTrack = null;
    cancelSleepTimer();
    loading = false;
    // Cancel the stream so a pending native open can finish before Stop.
    try {
      await _pausingForInterruption;
      if (_openingAudio case final pending?) {
        await proxy.interrupt();
        await pending;
      }
      await audio.stop();
    } finally {
      await proxy.stop();
    }
    queue.clear();
    shuffleEnabled = false;
    _shuffleOrder = [];
    index = -1;
    _saveQueue();
    await _persist();
    notifyListeners();
  }

  Future<void> shutdown() async {
    await flushListeningStats();
    _closed = true;
    await releaseVideo?.call();
    if (_videoAudioTransition case final pending?) await pending;
    _watch.stop();
    cancelSleepTimer();
    ++_generation;
    await _proxyErrors.cancel();
    audio.removeListener(_audioChanged);
    try {
      await _pausingForInterruption;
      if (_openingAudio case final pending?) {
        await proxy.interrupt();
        await pending;
      }
      await audio.shutdown();
    } finally {
      await proxy.close();
    }
    dispose();
  }
}
