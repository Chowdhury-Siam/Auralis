import 'local_media_identity.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:audio_session/audio_session.dart';
import 'package:crypto/crypto.dart';
import 'package:media_kit/media_kit.dart' hide Track;

import 'models.dart';
import 'native/core.dart' show restoreQueueOrder;
import 'native/library_queue.dart';
import 'offline_media.dart';
import 'device_library.dart' show DeviceLibrary;
import 'storage.dart';
import 'sync/sync_coverage.dart';
import 'data_backup.dart';
import 'telegram/stream_proxy.dart';
import 'telegram/library_index_cache.dart';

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
  Future<void> shutdown({bool keepFocus = false}) async {
    await prepareMix(null);
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    if (!keepFocus) await session?.setActive(false);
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
    if (!_sharedQueue) _replaceSharedQueue();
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
  Future<void> Function()? beforeLocalPlayback;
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
      settings.application?.command({
        'op': 'playback_feedback',
        'playback': {
          'revision': _generation,
          'playing': audio.playing,
          'buffering': audio.buffering,
          'position_ms': max(0, audio.position.inMilliseconds),
          'duration_ms': max(0, audio.duration.inMilliseconds),
        },
      });
      _lastStatsSecond = second;
      _statsChanges.notifyListeners();
    }
  }

  @override
  void dispose() {
    _viewChanges.dispose();
    _statsChanges.dispose();
    _visualizerSeeking.dispose();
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
  final _visualizerSeeking = ValueNotifier(false);
  Listenable get visualizerSeekChanges => _visualizerSeeking;
  bool get seekingForVisualizer => _visualizerSeeking.value;

  Future<void> seek(Duration position) async {
    final seek = ++_visualizerSeek;
    _visualizerSeeking.value = true;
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
        _visualizerSeeking.value = false;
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
      final previous = DataBackup.create(
        settings,
        _now(),
        sections: BackupSection.values.toSet(),
      );
      final snapshot = checked.isPartial
          ? {...settings.toJson(), ...checked.snapshot}
          : checked.snapshot;
      await settings.replaceSnapshot(snapshot, utf8.encode(previous.encode()));
      if (_musicRepository != null && _collectionMirror != _musicCollectionHash) {
        _importMusicCollections(onlyMissing: false);
      }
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
    if (_musicRepository != null &&
        _collectionRevision != null &&
        _collectionMirror != _musicCollectionHash) {
      _importMusicCollections(onlyMissing: false);
    }
    _restoreQueue();
    _playCountRevision++;
    notifyListeners();
  }

  late final StreamSubscription<String> _proxyErrors;
  Future<void>? _openingAudio, _clearing;
  final List<Track> _explicitQueue = [];
  RepositoryQueue? _repositoryQueue;
  Object? _externalQueueOwner;
  LibraryIndexCache? _musicRepository;
  int? _collectionRevision;
  String? _collectionMirror;
  bool get hasMusicCollectionStore => _collectionRevision != null;

  String get _musicCollectionHash => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            settings.favoriteIds.toList(),
            [
              for (final item in settings.playlists.entries)
                [item.key, item.value],
            ],
          ]),
        ),
      )
      .toString();

  void _rememberMusicCollectionMirror() {
    if (_collectionRevision == null) return;
    settings.nativeMusicCollectionMirror = _collectionMirror =
        _musicCollectionHash;
  }

  void _importMusicCollections({required bool onlyMissing}) {
    final cache = _musicRepository;
    if (cache == null) return;
    final scope = cache.directory.uri.pathSegments
        .where((part) => part.isNotEmpty)
        .last;
    final adopt =
        settings.nativeMusicCollectionScope == null ||
        settings.nativeMusicCollectionScope == scope ||
        !onlyMissing;
    final changedMirror =
        settings.nativeMusicCollectionScope == scope &&
        settings.nativeMusicCollectionMirror != null &&
        settings.nativeMusicCollectionMirror != _musicCollectionHash;
    final result = cache.musicCommand({
      'operation': 'collections_import',
      'only_missing': onlyMissing && !changedMirror,
      'favorites': adopt ? settings.favoriteIds.toList() : const [],
      'playlists': adopt
          ? [
              for (final item in settings.playlists.entries)
                [item.key, item.value],
            ]
          : const [],
    });
    if (result?['revision'] is! int) return;
    _collectionRevision = result!['revision'] as int;
    if (result['favorites'] case final List favorites) {
      settings.favoriteIds = favorites.cast<String>().toSet();
      settings.playlists = {
        for (final row in (result['playlists'] as List).cast<List>())
          row[0] as String: (row[1] as List).cast<String>(),
      };
    } else if (!adopt) {
      settings.favoriteIds = {};
      settings.playlists = {};
    }
    settings.nativeMusicCollectionScope = scope;
    _rememberMusicCollectionMirror();
  }

  Map<String, dynamic>? _editMusicCollection(
    String operation,
    Map<String, Object?> values,
  ) {
    if (_musicRepository == null) return null;
    if (_collectionRevision == null) _importMusicCollections(onlyMissing: true);
    final result = _musicRepository!.musicCommand({
      'operation': operation,
      ...values,
    });
    if (result?['error'] case final String error) throw StateError(error);
    if (result?['revision'] is! int) {
      throw StateError('Could not save the Music collection. Try again.');
    }
    _collectionRevision = result!['revision'] as int;
    return result;
  }

  List<Track> get queue => _repositoryQueue ?? _explicitQueue;
  bool get hasRepositoryQueue => _repositoryQueue != null;
  int get systemQueueOffset => hasRepositoryQueue ? max(0, index - 16) : 0;

  List<Track> get systemQueue {
    final offset = systemQueueOffset;
    return hasRepositoryQueue
        ? queue.getRange(offset, min(queue.length, offset + 64)).toList()
        : queue;
  }

  void attachMusicRepository(LibraryIndexCache? cache) {
    if (identical(cache, _musicRepository)) return;
    _musicRepository = cache;
    _collectionRevision = null;
    _collectionMirror = null;
    if (cache != null) _importMusicCollections(onlyMissing: true);
    if (_repositoryQueue != null && _externalQueueOwner == null) {
      _repositoryQueue = null;
      index = -1;
    }
    if (cache == null || _repositoryQueue != null || current != null || loading || restoringData) return;
    final info = cache.musicCommand({'operation': 'queue_current'});
    if (info?['queue'] is int) {
      _repositoryQueue = RepositoryQueue(cache.musicCommand, info!, recovering: true);
      _explicitQueue.clear();
      _sharedQueue = false;
      shuffleEnabled = info['shuffled'] == true;
      index = -1;
    }
  }

  Future<void> playMusicQuery(
    LibraryIndexCache cache,
    Map<String, dynamic> info,
  ) async {
    if (_clearing case final pending?) await pending;
    if (_closed || restoringData || !identical(cache, _musicRepository)) return;
    await _playRepositoryQueue(RepositoryQueue(cache.musicCommand, info));
  }

  Future<void> playDownloads(OfflineMedia media, List<Track> tracks, int index) async {
    if (tracks is! RepositoryQueue) {
      await play(tracks[index], from: tracks);
      return;
    }
    if (_clearing case final pending?) await pending;
    if (_closed || restoringData) return;
    await _playRepositoryQueue(tracks, owner: media);
  }

  Future<void> playDeviceQueue(DeviceLibrary library, RepositoryQueue queue) async {
    if (_clearing case final pending?) await pending;
    if (_closed || restoringData) return;
    await _playRepositoryQueue(queue, owner: library);
  }

  Future<void> _playRepositoryQueue(RepositoryQueue replacement, {Object? owner}) async {
    if (replacement.command('queue_activate') == null) return;
    if (!identical(owner, _externalQueueOwner)) {
      final previous = _repositoryQueue;
      if (previous != null) {
        previous.command('queue_clear');
      } else if (owner != null) {
        _musicRepository?.musicCommand({'operation': 'queue_clear'});
      }
    }
    _externalQueueOwner = owner;
    _retainedPlayingTrack = null;
    _sharedQueue = false;
    _explicitQueue.clear();
    _repositoryQueue = replacement;
    _shuffleOrder = [];
    index = replacement.selected;
    if (shuffleEnabled) replacement.change('queue_shuffle', {'enabled': true});
    _saveQueue();
    _videoInterrupted = false;
    _resumeAfterInterruption = _focusInterrupted;
    await _open(replacement[index], resume: owner is DeviceLibrary);
  }

  void _detachRepositoryQueue({bool forget = true}) {
    final repository = _repositoryQueue;
    if (repository == null) return;
    if (forget) repository.command('queue_clear');
    _repositoryQueue = null;
    _externalQueueOwner = null;
  }

  void _insertRepositoryTrack(Track track, int position) {
    final repository = _repositoryQueue!;
    if (repository.change('queue_insert', {
      'position': position,
      'track': RepositoryQueue.record(track),
    })) {
      index = index < 0 ? -1 : repository.selected;
    }
  }

  bool _sharedQueue = false;

  Map<String, dynamic>? _editSharedQueue(Map<String, Object?> edit) {
    if (!_sharedQueue) return null;
    final value = settings.application?.command({'op': 'edit_queue', 'edit': edit});
    if (value == null) _sharedQueue = false;
    return value;
  }

  void _replaceSharedQueue() {
    final core = settings.application;
    if (core == null || hasRepositoryQueue) return;
    _sharedQueue = core.command({
      'op': 'edit_queue',
      'edit': {
        'action': 'replace',
        'ids': [for (final track in queue) track.id],
        'selected': index < 0 ? null : index,
      },
    }) != null;
  }

  void _selectSharedQueue(int target) {
    if (_repositoryQueue case final repository?) {
      repository.change('queue_select', {
        'position': target,
      }, invalidate: false);
    } else {
      _editSharedQueue({'action': 'select', 'index': target});
    }
  }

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
    if (play &&
        current == null &&
        queue.isNotEmpty &&
        !_closed &&
        !restoringData) {
      final saved = queuedResumeTrack;
      await _playAt(
        saved == null ? 0 : _repositoryQueue?.selected ?? queue.indexOf(saved),
        resume: saved != null,
      );
      return;
    }
    if (_closed || (play && (restoringData || loading || current == null))) {
      return;
    }
    final generation = _generation;
    if (beforeLocalPlayback case final suspend? when play) await suspend();
    if (_closed || generation != _generation) return;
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
        await setPlayback(false);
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
    if (beforeLocalPlayback case final suspend?) await suspend();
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
    if (!audio.playing) {
      final generation = _generation;
      if (beforeLocalPlayback case final suspend?) await suspend();
      if (!_closed && generation == _generation && !_videoInterrupted && !_focusInterrupted) {
        await audio.setPlaying(true);
      }
    }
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

  final _telegramTrackPattern = RegExp(r'^-?\d{1,19}:\d{1,19}$');
  bool _telegramTrack(Track track) =>
      track.localUri == null && _telegramTrackPattern.hasMatch(track.id);

  bool _autoMixing = false;
  (String, String?, int?)? _nextMix;

  void _updateAutoMix() {
    if (_closed || loading || _autoMixing) return;
    final remaining = audio.duration - audio.position;
    final nextIndex = index + 1 < queue.length ? index + 1 :
        repeatMode == PlaybackRepeat.all && queue.length > 1 ? 0 : -1;
    final active = settings.autoMix &&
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
        !sleepAfterTrack &&
        settings.autoMix && audio.playing && !audio.buffering &&
        target < queue.length && identical(queue[target], next);
    _autoMixing = true;
    try {
      if (!await backend.fadeToMix(uri, active) || generation != _generation || _closed) return;
      final oldStats = flushListeningStats();
      ++_generation;
      ++_playbackRevision;
      index = target;
      _selectSharedQueue(target);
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

  String? _portableTrackId(Track track) {
    if (_telegramTrack(track)) return track.id;
    final fingerprint = settings.localMediaLinks[track.id];
    return fingerprint == null ? null : 'media:$fingerprint';
  }

  Track? get queuedResumeTrack {
    if (current != null || queue.isEmpty) return null;
    if (_repositoryQueue case final repository?) {
      return repository.selected < 0 ? null : repository[repository.selected];
    }
    final saved = _savedQueueCurrent;
    return queue.where((track) => track.id == saved).firstOrNull;
  }

  Object? get _savedQueueCurrent =>
      (settings.portableMedia['musicSession']?['queue'] as Map?)?['current'];

  bool _rememberMusicPosition() {
    final track = _listeningTrack;
    if (track == null || loading || restoringData) return false;
    return _saveMusicPosition(
      track,
      audio.completed ? Duration.zero : audio.position,
    );
  }

  bool _saveMusicPosition(Track track, Duration position) {
    final id = _portableTrackId(track);
    if (id == null) return false;
    final positions = settings.portableMedia.putIfAbsent(
      'musicPositions',
      () => {},
    );
    final ms = position.inMilliseconds.clamp(0, 31536000000);
    if (positions[id] == ms || (ms == 0 && !positions.containsKey(id))) {
      return false;
    }
    positions[id] = ms;
    return true;
  }

  Duration? _musicStart(Track track) {
    if (_telegramTrack(track) && track.id != _savedQueueCurrent) return null;
    if (track.localUri != null &&
        settings.recentIds.contains(track.id) &&
        settings.recentIds.firstOrNull != track.id) {
      return null;
    }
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
    if (_externalQueueOwner is DeviceLibrary) return;
    final existing = settings.portableMedia['musicSession']?['queue'] as Map?;
    final saved = existing?['current'];
    final active = current;
    String? savedCurrent;
    if (active != null && _telegramTrack(active)) {
      savedCurrent = identical(active, _retainedPlayingTrack)
          ? (saved is String ? saved : null)
          : active.id;
    }
    final tracks = queue
        .where(
          (track) =>
              _telegramTrack(track) && !identical(track, _retainedPlayingTrack),
        )
        .take(SyncCoverage.maxQueue)
        .toList();
    if (active != null &&
        !identical(active, _retainedPlayingTrack) &&
        tracks.length == SyncCoverage.maxQueue &&
        savedCurrent == active.id &&
        tracks.every((track) => track.id != savedCurrent)) {
      tracks[tracks.length - 1] = active;
    }
    if (tracks.isEmpty && existing == null) return;
    if (active == null &&
        saved is String &&
        tracks.any((track) => track.id == saved)) {
      savedCurrent = saved;
    }
    final value = {
      'tracks': [
        for (final track in tracks)
          [
            track.id,
            String.fromCharCodes(track.title.runes.take(60)),
            String.fromCharCodes(track.source.runes.take(36)),
          ],
      ],
      'current': savedCurrent,
      'shuffle': shuffleEnabled,
    };
    settings.portableMedia.putIfAbsent('musicSession', () => {})['queue'] =
        value;
  }

  int _appliedQueueRevision = 0;
  Track? _retainedPlayingTrack;

  void _restoreQueue({bool openingFinished = false}) {
    if ((loading && !openingFinished) || _clearing != null || restoringData) {
      return;
    }
    final currentTrack = current;
    final synced = _appliedQueueRevision != settings.syncedQueueRevision;
    if (!synced &&
        (audio.playing || currentTrack != null || _listeningTrack != null)) {
      return;
    }
    _appliedQueueRevision = settings.syncedQueueRevision;
    if (hasRepositoryQueue && !synced) return;
    final value = settings.portableMedia['musicSession']?['queue'];
    if (value is! Map || value['tracks'] is! List) return;
    final tracks = <Track>[
      for (final row in (value['tracks'] as List).take(SyncCoverage.maxQueue))
        if (row is List &&
            row.length == 3 &&
            _telegramTrackPattern.hasMatch('${row[0]}') &&
            row[1] is String &&
            row[2] is String)
          Track(
            id: row[0] as String,
            title: row[1] as String,
            artist: '',
            source: row[2] as String,
          ),
    ];
    var currentIndex = -1;
    _retainedPlayingTrack = null;
    if (currentTrack != null) {
      final metadata = {for (final track in systemQueue) track.id: track};
      for (var i = 0; i < tracks.length; i++) {
        final track = tracks[i];
        tracks[i] = metadata[track.id] ?? track;
      }
      currentIndex = tracks.indexWhere((track) => track.id == currentTrack.id);
      if (currentIndex >= 0) {
        tracks[currentIndex] = currentTrack;
      }
    }
    if (synced && !hasRepositoryQueue) {
      for (final (position, track) in queue.indexed) {
        if (_telegramTrack(track)) continue;
        final target = position.clamp(0, tracks.length);
        tracks.insert(target, track);
        if (identical(track, currentTrack)) {
          currentIndex = target;
        } else if (currentIndex >= target) {
          currentIndex++;
        }
      }
    }
    if (currentTrack != null && currentIndex == -1) {
      currentIndex = index.clamp(0, tracks.length);
      tracks.insert(currentIndex, currentTrack);
      _retainedPlayingTrack = currentTrack;
    }
    _detachRepositoryQueue();
    queue
      ..clear()
      ..addAll(tracks);
    index = currentIndex;
    shuffleEnabled = value['shuffle'] == true;
    _replaceSharedQueue();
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
    final result = _editMusicCollection('collections_favorite', {
      'id': id,
      'legacy': track.id,
    });
    if (result != null) {
      settings.favoriteIds.remove(id);
      settings.favoriteIds.remove(track.id);
      if (result['favorite'] == true) settings.favoriteIds.add(id);
    } else {
      final removed = settings.favoriteIds.remove(id);
      final removedLegacy =
          id != track.id && settings.favoriteIds.remove(track.id);
      if (!removed && !removedLegacy) {
        if (settings.favoriteIds.length >= 10000) {
          throw StateError('Favorites is full. Remove a track first.');
        }
        settings.favoriteIds.add(id);
      }
    }
    _rememberMusicCollectionMirror();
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
    _editMusicCollection('collections_create', {'name': name});
    settings.playlists[name] = [];
    _rememberMusicCollectionMirror();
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
    _editMusicCollection('collections_rename', {
      'name': previous,
      'next': name,
    });
    settings.playlists = {
      for (final entry in settings.playlists.entries)
        (entry.key == previous ? name : entry.key): entry.value,
    };
    _rememberMusicCollectionMirror();
    settings.renameSyncPlaylist?.call(previous, name);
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
    _editMusicCollection('collections_delete', {'name': name});
    settings.playlists.remove(name);
    _rememberMusicCollectionMirror();
    settings.playlistPhotos.remove('music', settings.musicPhotoScope, name);
    notifyListeners();
    await _persist();
  }

  Future<void> addToPlaylist(String name, Track track) async {
    final ids = settings.playlists[name];
    if (ids == null) throw StateError('Playlist no longer exists.');
    if (ids.contains(track.id)) return;
    if (ids.length >= 5000) throw StateError('This playlist is full.');
    _editMusicCollection('collections_add', {'name': name, 'id': track.id});
    ids.add(track.id);
    _rememberMusicCollectionMirror();
    notifyListeners();
    await _persist();
  }

  Future<void> removeFromPlaylist(String name, Track track) async {
    _editMusicCollection('collections_remove', {'name': name, 'id': track.id});
    settings.playlists[name]?.remove(track.id);
    _rememberMusicCollectionMirror();
    notifyListeners();
    await _persist();
  }

  void playNext(Track track) {
    if (track.localUri != null) return;
    if (hasRepositoryQueue) {
      _insertRepositoryTrack(track, index + 1);
    } else {
      final mutation = _editSharedQueue({
        'action': 'insert',
        'id': track.id,
        'next': true,
      });
      queue.insert(mutation?['inserted'] as int? ?? index + 1, track);
    }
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
    if (_autoMixing || _closed || loading || _clearing != null || restoringData) {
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
      await next(automatic: true);
    }
  }

  Future<void> playAt(int target) => _playAt(target);

  Future<void> _playAt(int target, {bool resume = false}) async {
    if (_clearing case final pending?) await pending;
    if (_closed || restoringData) return;
    if (target < 0 || target >= queue.length) return;
    final track = queue[target];
    if (track.localUri != null && _externalQueueOwner is! DeviceLibrary) return;
    if (_startingTrack && target == index) return;
    _videoInterrupted = false;
    _resumeAfterInterruption = _focusInterrupted;
    index = target;
    _selectSharedQueue(target);
    await _open(track, resume: resume);
  }

  Future<void> play(Track track, {List<Track>? from}) async {
    if (track.localUri != null) return;
    if (_clearing case final pending?) await pending;
    if (_closed || restoringData) return;
    if (_startingTrack && track.id == current?.id) return;
    _videoInterrupted = false;
    _resumeAfterInterruption = _focusInterrupted;
    if (from != null) {
      _detachRepositoryQueue();
      _retainedPlayingTrack = null;
      queue
        ..clear()
        ..addAll(from.where((item) => item.localUri == null));
      index = queue.indexWhere((t) => t.id == track.id);
    } else if (_repositoryQueue case final repository?) {
      final result = repository.command('queue_find', {'id': track.id});
      if (result == null) return;
      if (result['position'] case final int position) {
        index = position;
      } else {
        final target = queue.length;
        _insertRepositoryTrack(track, target);
        if (queue.length == target) return;
        index = target;
      }
      _selectSharedQueue(index);
    } else {
      final mutation = _editSharedQueue({'action': 'ensure', 'id': track.id});
      if (mutation?['selected'] case final int selected) {
        if (mutation?['inserted'] case final int inserted) {
          queue.insert(inserted, track);
        }
        index = selected;
      } else {
        index = queue.indexWhere((t) => t.id == track.id);
        if (index < 0) {
          queue.add(track);
          index = queue.length - 1;
        }
        _replaceSharedQueue();
      }
    }
    if (index < 0) {
      _replaceSharedQueue();
      return;
    }
    if (from != null) {
      if (shuffleEnabled) _shuffleUpcoming();
      _replaceSharedQueue();
    }
    await _open(track);
  }

  Future<void> _open(
    Track track, {
    Duration? start,
    bool resume = false,
    bool play = true,
    ({int milliseconds, bool qualified}) listening = (
      milliseconds: 0,
      qualified: false,
    ),
  }) async {
    if (track.localUri != null && _externalQueueOwner is! DeviceLibrary) return;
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
          _telegramTrack(track) &&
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
        if (identical(track, _retainedPlayingTrack)) {
          _retainedPlayingTrack = resolved;
        }
        track = resolved;
      }
      final Uri uri;
      final local = track.localUri ?? offlineUri?.call(track);
      if (local != null) {
        await proxy.stop();
        uri = local;
        if (!_telegramTrack(track) && !settings.localMediaLinks.containsKey(track.id)) {
          final identity = await localMediaIdentity(local);
          if (generation != _generation || _closed) return;
          if (identity != null) {
            settings.localMediaLinks[track.id] = identity;
            unawaited(settings.save().catchError((_) {}));
          }
        }
      } else {
        uri = await proxy.uri(track);
      }
      if (generation != _generation || _closed) return;
      final previous = _openingAudio;
      final opening = Completer<void>();
      _openingAudio = opening.future;
      final Duration openingPosition;
      try {
        if (previous != null) await previous;
        if (generation != _generation || _closed) return;
        if (beforeLocalPlayback case final suspend? when !_pauseAfterOpen) {
          await suspend();
          if (generation != _generation || _closed) return;
        }
        openingPosition =
            start ??
            (resume ? _musicStart(track) : null) ??
            Duration.zero;
        await audio.open(
          uri.toString(),
          play: !_pauseAfterOpen && !_focusInterrupted && !_videoInterrupted,
          start: openingPosition,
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
      if (_appliedQueueRevision != settings.syncedQueueRevision) {
        _restoreQueue(openingFinished: true);
      }
      _saveQueue();
      _saveMusicPosition(track, openingPosition);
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
    if (track.localUri != null) return;
    if (hasRepositoryQueue) {
      _insertRepositoryTrack(track, queue.length);
    } else {
      final mutation = _editSharedQueue({
        'action': 'insert',
        'id': track.id,
        'next': false,
      });
      queue.insert(mutation?['inserted'] as int? ?? queue.length, track);
    }
    _saveQueue();
    unawaited(_persist());
    notifyListeners();
  }

  Future<void> next({bool automatic = false}) async {
    if (queue.isEmpty) return;
    final shared = _sharedQueue
        ? settings.application?.query({
            'op': 'queue_next',
            'repeat': repeatMode.name,
            'automatic': false,
          })
        : null;
    if (shared != null) {
      if (shared['index'] case final int position) await playAt(position);
      return;
    }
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
    if (_repositoryQueue case final repository?) {
      if (!repository.change('queue_move', {'from': oldIndex, 'to': newIndex})) {
        return;
      }
      if (index >= 0) index = repository.selected;
      _saveQueue();
      unawaited(_persist());
      notifyListeners();
      return;
    }
    final item = queue.removeAt(oldIndex);
    queue.insert(newIndex, item);
    final shared = _editSharedQueue({
      'action': 'move',
      'from': oldIndex,
      'to': newIndex,
    });
    if (shared != null) {
      index = shared['selected'] as int? ?? -1;
    } else if (index == oldIndex) {
      index = newIndex;
    } else if (oldIndex < index && newIndex >= index) {
      index--;
    } else if (oldIndex > index && newIndex <= index) {
      index++;
    }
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
    shuffleEnabled = !shuffleEnabled;
    if (_repositoryQueue case final repository?) {
      if (!repository.change('queue_shuffle', {'enabled': shuffleEnabled})) {
        shuffleEnabled = !shuffleEnabled;
        return;
      }
    } else if (shuffleEnabled) {
      _shuffleUpcoming();
    } else {
      final remaining = queue.skip(index + 1).toList();
      queue.replaceRange(
        index + 1,
        queue.length,
        restoreQueueOrder(remaining, _shuffleOrder),
      );
      _shuffleOrder = [];
    }
    _replaceSharedQueue();
    _saveQueue();
    unawaited(_persist());
    notifyListeners();
  }

  Future<void> setVolume(double value, {bool persist = true}) async {
    final volume = settings.applyVolume(value);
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
    final track = current;
    if (track == null || _closed || restoringData || _clearing != null) {
      return null;
    }
    _recordListening();
    final repository = _repositoryQueue;
    final owner = _externalQueueOwner;
    final music = _musicRepository;
    final tracks = repository == null ? List<Track>.of(queue) : null;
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
      if (repository == null) {
        queue.addAll(tracks!);
      } else {
        if ((owner == null && !identical(music, _musicRepository)) ||
            repository.command('queue_activate') == null) {
          return;
        }
        _repositoryQueue = repository;
        _externalQueueOwner = owner;
      }
      index = selected;
      _replaceSharedQueue();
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
    _detachRepositoryQueue();
    queue.clear();
    _retainedPlayingTrack = null;
    shuffleEnabled = false;
    _shuffleOrder = [];
    index = -1;
    _editSharedQueue({'action': 'clear'});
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
