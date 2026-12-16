import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'models.dart';
import 'player.dart';
import 'rooms/listen_together.dart';
import 'rooms/room_protocol.dart';
import 'telegram/embedded_cover.dart';

/// The existing controller remains the source of truth for UI and system controls.
class AndroidAudioHandler extends BaseAudioHandler {
  AndroidAudioHandler(
    this.player, {
    this.rooms,
    this.loadArtwork,
    this.artworkDirectory,
    this.artworkChanges,
  }) {
    player.addListener(_syncPlayback);
    player.viewChanges.addListener(_sync);
    artworkChanges?.addListener(_syncArtwork);
    rooms?.addListener(_roomChanged);
    _sync();
  }
  final PlayerController player;
  final ListenTogether? rooms;
  AudioBackend? _roomBackend;
  bool _showingRoom = false;

  ListenTogether? get _room {
    final room = rooms;
    return room != null &&
            room.active &&
            !room.locallyPaused &&
            !player.audio.playing &&
            !player.videoOwnsAudio
        ? room
        : null;
  }

  void _roomChanged() {
    final next = rooms?.audio;
    if (next != _roomBackend) {
      _roomBackend?.removeListener(_syncPlayback);
      _roomBackend = next;
      next?.addListener(_syncPlayback);
    }
    _sync();
  }

  final Future<Uint8List?>? Function(Track)? loadArtwork;
  final Directory? artworkDirectory;
  final Listenable? artworkChanges;
  List<Track> _tracks = [];
  final _subscriptions = <StreamSubscription<dynamic>>[];
  bool _closed = false;
  Object? _artworkIdentity;
  String? _artworkTrackId;
  Uri? _artUri;
  int _artworkGeneration = 0;

  void _syncArtwork() {
    if (_closed || _showingRoom || artworkDirectory == null) return;
    final track = player.current;
    Future<Uint8List?>? cover;
    try {
      cover = track == null ? null : loadArtwork?.call(track);
    } catch (_) {
      // A failed metadata read must never interrupt system controls.
    }
    final identity = (track?.id, track?.coverPreview, cover);
    if (identity == _artworkIdentity) return;
    _artworkIdentity = identity;
    final generation = ++_artworkGeneration;
    if (_artworkTrackId != track?.id) _artUri = null;
    _artworkTrackId = track?.id;
    if (track != null) {
      unawaited(_loadArtwork(track, cover, generation));
    }
  }

  Future<void> _loadArtwork(
    Track track,
    Future<Uint8List?>? cover,
    int generation,
  ) async {
    // Attach the error handler before waiting on the preview's disk write.
    final safeCover = cover?.then<Uint8List?>(
      (bytes) => bytes,
      onError: (Object _, StackTrace _) => null,
    );
    bool active() =>
        !_closed && !_showingRoom && generation == _artworkGeneration;
    Future<void> publish(Uint8List? bytes) async {
      if (!active() ||
          bytes == null ||
          bytes.length > maxCoverBytes ||
          !isCoverImage(bytes)) {
        return;
      }
      try {
        final directory = artworkDirectory!;
        await directory.create(recursive: true);
        if (!active()) return;
        // A content-derived path refreshes Android's image cache on upgrades.
        final digest = bytes.length >= 128 * 1024
            ? await compute(_artworkDigest, bytes)
            : _artworkDigest(bytes);
        if (!active()) return;
        final file = File(p.join(directory.path, '$digest.art'));
        if (!await file.exists()) {
          final pending = File('${file.path}.$generation.tmp');
          try {
            await pending.writeAsBytes(bytes, flush: true);
            await pending.rename(file.path);
          } finally {
            if (await pending.exists()) await pending.delete();
          }
        }
        if (!active()) return;
        if (_artUri != file.uri) {
          _artUri = file.uri;
          mediaItem.add(_item(player.current!));
          queue.add(_tracks.map(_item).toList());
        }
        // Keep the app-private image cache bounded across app restarts.
        final files = await directory
            .list()
            .where(
              (entry) =>
                  entry is File &&
                  RegExp(r'^[a-f0-9]{64}\.art$')
                      .hasMatch(p.basename(entry.path)),
            )
            .cast<File>()
            .toList();
        final dated = [
          for (final entry in files) (entry, await entry.lastModified()),
        ]..sort((a, b) => a.$2.compareTo(b.$2));
        var excess = files.length - 32;
        for (final (old, _) in dated) {
          if (!active() || excess <= 0) break;
          if (old.uri != _artUri) {
            await old.delete();
            excess--;
          }
        }
      } catch (_) {
        // Keep a usable preview (or no art) if storage is unavailable.
      }
    }

    await publish(track.coverPreview);
    await publish(await safeCover);
  }

  void handleInterruptions(
    Stream<AudioInterruptionEvent> interruptions,
    Stream<void> becomingNoisy,
  ) {
    _subscriptions.addAll([
      interruptions.listen((event) {
        rooms?.interrupt(event.begin);
        if (_room == null) unawaited(player.handleAudioInterruption(event));
      }),
      becomingNoisy.listen((_) {
        if (_room case final room?) {
          room.pauseHere();
        } else {
          unawaited(pause());
        }
      }),
    ]);
  }

  MediaItem _item(Track track) => MediaItem(
    id: track.id,
    title: track.title,
    artist: track.artist,
    album: track.source,
    artUri: track.id == player.current?.id ? _artUri : null,
    duration:
        track.id == player.current?.id && player.audio.duration > Duration.zero
        ? player.audio.duration
        : track.duration,
  );

  void _sync({bool forcePlaybackState = false}) {
    if (_closed) return;
    final room = _room;
    if (room != null) {
      _showingRoom = true;
      final songs = room.snapshot?.songs ?? const <RoomSong>[];
      final current = room.current;
      final items = songs.map(_roomItem).toList();
      if (!listEquals(queue.value, items)) queue.add(items);
      final item = current == null ? null : _roomItem(current);
      if (mediaItem.value?.id != item?.id ||
          mediaItem.value?.duration != item?.duration) {
        mediaItem.add(item);
      }
      _syncPlayback(forcePlaybackState: forcePlaybackState);
      return;
    }
    final showingRoom = _showingRoom;
    _showingRoom = false;
    _syncArtwork();
    final visibleQueue = player.systemQueue;
    if (showingRoom || !listEquals(_tracks, visibleQueue)) {
      _tracks = List.of(visibleQueue);
      queue.add(_tracks.map(_item).toList());
    }
    final track = player.current;
    final item = track == null ? null : _item(track);
    final previous = mediaItem.value;
    // MediaItem equality compares IDs only; the native duration can arrive later.
    if (previous?.id != item?.id ||
        previous?.duration != item?.duration ||
        previous?.title != item?.title ||
        previous?.artist != item?.artist ||
        previous?.album != item?.album ||
        previous?.artUri != item?.artUri) {
      mediaItem.add(item);
    }
    _syncPlayback(forcePlaybackState: forcePlaybackState);
  }

  /// Progress must still reach system controls, without scanning the queue or
  /// starting metadata work. Structural/duration/artwork events use _sync.
  void _syncPlayback({bool forcePlaybackState = false}) {
    if (_closed) return;
    if (_room case final room?) {
      _syncRoomAudio(room, force: forcePlaybackState);
      return;
    }
    final audio = player.audio, track = player.current;
    final processing = track == null
        ? AudioProcessingState.idle
        : player.loading
        ? AudioProcessingState.loading
        : audio.error != null
        ? AudioProcessingState.error
        : audio.buffering
        ? AudioProcessingState.buffering
        : AudioProcessingState.ready;
    final old = playbackState.value;
    final index = track == null
        ? null
        : player.index - player.systemQueueOffset;
    // The system projects the position between updates; don't rebuild its notification each tick.
    if (!forcePlaybackState &&
        old.processingState == processing &&
        old.playing == audio.playing &&
        old.queueIndex == index &&
        (old.position - audio.position).inMilliseconds.abs() < 500 &&
        (old.bufferedPosition - audio.buffered).inMilliseconds.abs() < 1000) {
      return;
    }
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          audio.playing ? MediaControl.pause : MediaControl.play,
          MediaControl.skipToNext,
          const MediaControl(
            androidIcon: 'drawable/ic_media_stop_rounded',
            label: 'Stop',
            action: MediaAction.stop,
          ),
        ],
        systemActions: const {MediaAction.seek},
        androidCompactActionIndices: const [0, 1, 2],
        processingState: processing,
        playing: track != null && audio.playing,
        updatePosition: audio.position,
        bufferedPosition: audio.buffered,
        queueIndex: index,
        errorCode: audio.error == null ? null : 1,
        errorMessage: audio.error,
      ),
    );
  }

  MediaItem _roomItem(RoomSong song) => MediaItem(
    id: 'room:${song.id}',
    title: song.title,
    artist: song.artist,
    album: 'Listen Together',
    duration: song == rooms?.current ? rooms?.duration : song.duration,
  );

  void _syncRoomAudio(ListenTogether room, {required bool force}) {
    final audio = room.audio;
    final playing = audio?.playing == true;
    final position = audio?.position ?? Duration.zero;
    final processing = room.current == null
        ? AudioProcessingState.idle
        : audio == null || !room.connected || audio.starting
        ? AudioProcessingState.loading
        : audio.buffering
        ? AudioProcessingState.buffering
        : AudioProcessingState.ready;
    final canSkip = room.allows(RoomPermission.skip);
    final canSeek = room.allows(RoomPermission.seek);
    final canPlay = room.allows(RoomPermission.play);
    final old = playbackState.value;
    final index = room.snapshot?.songs.indexWhere(
      (song) => song == room.current,
    );
    final controls = [
      if (canSeek) MediaControl.skipToPrevious,
      if (playing) MediaControl.pause else if (canPlay) MediaControl.play,
      if (canSkip) MediaControl.skipToNext,
    ];
    final actions = <MediaAction>{if (canSeek) MediaAction.seek};
    if (!force &&
        old.processingState == processing &&
        old.playing == playing &&
        old.queueIndex == index &&
        listEquals(old.controls, controls) &&
        setEquals(old.systemActions, actions) &&
        (old.position - position).inMilliseconds.abs() < 500) {
      return;
    }
    playbackState.add(
      PlaybackState(
        controls: controls,
        systemActions: actions,
        androidCompactActionIndices: List.generate(controls.length, (i) => i),
        processingState: processing,
        playing: playing,
        updatePosition: position,
        bufferedPosition: audio?.buffered ?? Duration.zero,
        queueIndex: index == null || index < 0 ? null : index,
      ),
    );
  }

  @override
  Future<void> play() async {
    if (_room case final room?) {
      if (room.allows(RoomPermission.play)) await room.command('play');
    } else if (!player.audio.playing) {
      await player.setPlayback(true);
    }
  }

  @override
  Future<void> pause() async {
    if (_room case final room?) {
      if (room.allows(RoomPermission.pause)) {
        await room.command('pause');
      } else {
        room.pauseHere();
      }
      return;
    }
    await player.setPlayback(false);
    await player.flushListeningStats();
  }

  @override
  Future<void> seek(Duration position) async {
    if (_room case final room?) {
      if (room.allows(RoomPermission.seek)) {
        await room.command('seek', position: position.inMilliseconds);
      }
      return;
    }
    await player.seek(position);
    _sync(forcePlaybackState: true);
  }

  @override
  Future<void> skipToNext() async {
    if (_room case final room?) {
      if (room.allows(RoomPermission.skip)) await room.command('skip');
    } else {
      await player.next();
    }
  }

  @override
  Future<void> skipToPrevious() async {
    if (_room != null) {
      await seek(Duration.zero);
    } else {
      await player.previous();
    }
  }

  @override
  Future<void> skipToQueueItem(int index) async {
    if (_room case final room?) {
      final songs = room.snapshot?.songs ?? const <RoomSong>[];
      if (room.allows(RoomPermission.skip) &&
          index >= 0 &&
          index < songs.length) {
        await room.command('skip', target: songs[index].id);
      }
    } else {
      await player.playAt(index + player.systemQueueOffset);
    }
  }

  @override
  Future<void> stop() async {
    if (_room case final room?) {
      room.pauseHere();
    } else {
      await player.clear();
    }
  }

  @override
  Future<void> onTaskRemoved() async {
    if (rooms?.active == true) {
      await rooms?.leave();
    } else {
      await stop();
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    ++_artworkGeneration;
    player.removeListener(_syncPlayback);
    player.viewChanges.removeListener(_sync);
    artworkChanges?.removeListener(_syncArtwork);
    rooms?.removeListener(_roomChanged);
    _roomBackend?.removeListener(_syncPlayback);
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    playbackState.add(
      PlaybackState(processingState: AudioProcessingState.idle),
    );
  }
}

String _artworkDigest(Uint8List bytes) => sha256.convert(bytes).toString();
