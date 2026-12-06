import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../models.dart';
import '../player.dart';
import '../sync/online_sync.dart';
import '../sync/worker_deployment.dart';
import '../telegram/telegram_service.dart';
import 'room_media_relay.dart';
import 'room_protocol.dart';

class ListenTogether extends ChangeNotifier {
  ListenTogether({
    required this.sync,
    required this.player,
    required this.telegram,
    required AudioBackend Function() audio,
  }) : _newAudio = audio {
    sync.addListener(_accountChanged);
    player.viewChanges.addListener(_personalPlayerChanged);
    player.beforeLocalPlayback = _beforeLocalPlayback;
  }

  final OnlineSync sync;
  final PlayerController player;
  final TelegramService telegram;
  final AudioBackend Function() _newAudio;
  final _clock = Stopwatch()..start();
  final _http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  final progress = ValueNotifier<Duration>(Duration.zero);
  final uploadProgress = ValueNotifier<double?>(null);
  AudioBackend? _audio;
  AudioBackend? get audio => _audio;
  _RoomSession? _session;
  RoomInvite? get invite {
    final original = _session?.invite;
    final secret = snapshot?.inviteSecret;
    if (original == null || secret == null) return original;
    return RoomInvite(
      original.backend,
      original.code.substring(0, RoomInvite.prefixLength) + secret,
    );
  }

  RoomSnapshot? snapshot;
  RoomMember? get self => snapshot?.members
      .where((member) => member.id == _session?.id)
      .firstOrNull;
  RoomSong? get current => snapshot?.current;
  bool get isHost => self?.host == true;
  bool get active => _session != null;
  bool connected = false,
      busy = false,
      uploading = false,
      commandPending = false;
  bool locallyPaused = false;
  bool _interrupted = false, _disposed = false, _audioPending = false;
  String? notice;

  WebSocket? _socket;
  Timer? _retry, _tick;
  Future<void>? _reconciling, _leaving;
  RoomMediaRelay? _relay;
  String? _loaded, _reportedDuration;
  ({String? id, bool playing, int position, int updatedAt})? _applied;
  int _lastSignal = 0, _lastCorrection = 0, _retryCount = 0;
  int _serverOffset = 0, _bestRtt = 1 << 30, _lastClockSample = 0;
  int _generation = 0, _lastOpenAttempt = -10000;
  double? _volume;
  bool _seekingLocal = false;
  bool _startingSocket = false;

  int get _now => _clock.elapsedMilliseconds;
  Duration get duration =>
      _loaded == current?.id &&
          (_audio?.duration ?? Duration.zero) > Duration.zero
      ? _audio!.duration
      : current?.duration ?? Duration.zero;
  bool allows(RoomPermission permission) =>
      connected && self?.permissions.contains(permission) == true;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  static String describe(Object error) => switch (error) {
    RoomException() => error.message,
    WorkerDeploymentException() => error.message,
    FormatException() => error.message,
    StateError() => error.message,
    _ =>
      'Could not reach Listen Together. Check your connection and try again.',
  };

  Future<void> create(String name) async {
    final backend = sync.url;
    if (backend == null) {
      throw const FormatException(
        'Sign in to your Auralis account to create a room.',
      );
    }
    await _join(backend, null, name, guest: false);
  }

  Future<void> join(RoomInvite invite, String name, {bool guest = false}) =>
      _join(invite.backend, invite.code, name, guest: guest);

  Future<void> _join(
    Uri backend,
    String? code,
    String name, {
    required bool guest,
  }) async {
    if (busy || active || _disposed) return;
    final input = name.trim();
    if (input.isEmpty || input.length > 40) {
      throw const FormatException(
        'Enter a display name of up to 40 characters.',
      );
    }
    busy = true;
    notice = null;
    _notify();
    final generation = ++_generation;
    try {
      final accountToken = guest ? null : await sync.roomAccess(backend);
      if (code == null && accountToken == null) {
        throw const FormatException(
          'Sign in to your Auralis account to create a room.',
        );
      }
      final start = _now;
      final data = await _request(
        'POST',
        backend.replace(
          path: code == null ? '/v1/rooms' : '/v1/rooms/$code/join',
        ),
        token: accountToken,
        json: {'name': input},
      );
      final room = RoomInvite(backend, code ?? data['code'] as String);
      final session = _RoomSession(
        room,
        data['memberId'] as String,
        data['roomToken'] as String,
        accountToken != null,
      );
      if (!_isCurrent(generation) ||
          (session.registered && sync.url != backend)) {
        unawaited(_releaseRemote(session));
        return;
      }
      _session = session;
      _serverOffset = 0;
      _bestRtt = 1 << 30;
      _lastClockSample = 0;
      _installSnapshot(data['snapshot'] as RoomJson, sent: start);
      _relay = RoomMediaRelay(
        _http,
        (id) => session.uri('media/$id'),
        session.token,
      );
      _retryCount = 0;
      locallyPaused = false;
      _interrupted = false;
      await player.setPlayback(false);
      if (!_isCurrent(generation)) return;
      if (player.videoOwnsAudio || player.audio.playing) locallyPaused = true;
      _tick = Timer.periodic(
        const Duration(milliseconds: 400),
        (_) => _pulse(),
      );
      unawaited(_connect());
    } catch (_) {
      if (_session != null && _isCurrent(generation)) await leave();
      rethrow;
    } finally {
      if (_isCurrent(generation)) {
        busy = false;
        _notify();
      }
    }
  }

  bool _isCurrent(int generation) => !_disposed && _generation == generation;

  Future<void> _connect() async {
    final session = _session;
    if (session == null || _startingSocket || _disposed || connected) return;
    _startingSocket = true;
    final generation = _generation;
    _notify();
    try {
      final socketFuture = WebSocket.connect(
        session.uri('live').replace(scheme: 'wss').toString(),
        headers: {'Authorization': 'Bearer ${session.token}'},
        customClient: _http,
      );
      final socket = await socketFuture.timeout(
        const Duration(seconds: 12),
        onTimeout: () {
          unawaited(
            socketFuture.then<void>(
              (lateSocket) => lateSocket.close(),
              onError: (Object _) {},
            ),
          );
          throw TimeoutException('Room connection timed out.');
        },
      );
      if (!_isCurrent(generation)) {
        unawaited(socket.close());
        return;
      }
      _socket = socket;
      _lastSignal = _now;
      socket.listen(
        (dynamic data) => _receive(socket, data),
        onError: (Object _) => _disconnected(socket),
        onDone: () => _disconnected(socket),
        cancelOnError: true,
      );
      _ping(socket);
    } catch (_) {
      if (!_isCurrent(generation)) return;
      try {
        await _request('GET', session.uri('member'), token: session.token);
      } on RoomException catch (error) {
        if (error.ended && _isCurrent(generation)) {
          await leave(remote: false, reason: error.message);
          return;
        }
      } catch (_) {
        // A temporary outage is retried with the same room session.
      }
      if (_isCurrent(generation)) _scheduleRetry();
    } finally {
      if (_isCurrent(generation)) {
        _startingSocket = false;
        _notify();
      }
    }
  }

  int _lastPing = 0;
  void _ping(WebSocket socket) {
    try {
      _lastPing = _now;
      socket.add('ping:$_lastPing');
    } catch (_) {
      _disconnected(socket);
    }
  }

  void _receive(WebSocket socket, dynamic raw) {
    if (!identical(_socket, socket) || raw is! String || raw.length > 100000) {
      return;
    }
    try {
      final data = jsonDecode(raw) as RoomJson;
      if (data['type'] == 'room') {
        _installSnapshot(data);
        if (self == null) {
          unawaited(
            leave(remote: false, reason: 'You were removed from this room.'),
          );
          return;
        }
        connected = true;
        _retryCount = 0;
        _lastSignal = _now;
        _notify();
        _applyAudio();
      } else if (data['type'] == 'pong' && data['sent'] == _lastPing) {
        _lastSignal = _now;
        _sampleClock(data['serverTime'] as int, _lastPing);
      }
    } catch (_) {
      _disconnected(socket);
    }
  }

  void _sampleClock(int serverTime, int sent) {
    final now = _now;
    final rtt = now - sent;
    if (rtt >= 0 && (rtt < _bestRtt || now - _lastClockSample > 60000)) {
      _bestRtt = rtt;
      _lastClockSample = now;
      _serverOffset = serverTime - (sent + rtt ~/ 2);
    }
  }

  void _installSnapshot(RoomJson data, {int? sent}) {
    final value = RoomSnapshot.fromJson(data);
    if (value.revision < (snapshot?.revision ?? 0)) return;
    if (sent != null) _sampleClock(value.serverTime, sent);
    snapshot = value;
  }

  void _disconnected(WebSocket socket) {
    if (!identical(_socket, socket) || _disposed) return;
    _socket = null;
    connected = false;
    final code = socket.closeCode;
    unawaited(socket.close());
    if (code == 4002 || code == 4003 || code == 4000) {
      unawaited(
        leave(
          remote: false,
          reason: switch (code) {
            4003 => 'You were removed from this room.',
            4000 => 'This session is connected elsewhere.',
            _ => 'The room ended.',
          },
        ),
      );
      return;
    }
    _notify();
    _applyAudio();
    _scheduleRetry();
  }

  void _scheduleRetry() {
    _retry?.cancel();
    final seconds = min(16, 1 << min(_retryCount++, 4));
    _retry = Timer(Duration(seconds: seconds), () => unawaited(_connect()));
  }

  void reconnect() {
    if (!active || connected) return;
    _retry?.cancel();
    unawaited(_connect());
  }

  void _pulse() {
    final value = snapshot;
    if (value == null) return;
    final now = _now;
    if (now + _serverOffset >= value.expiresAt) {
      unawaited(leave(remote: false, reason: 'The room expired.'));
      return;
    }
    if (_socket case final socket?) {
      if (now - _lastSignal > 21000) {
        _disconnected(socket);
      } else if (now - _lastPing >= 5000) {
        _ping(socket);
      }
    }
    progress.value = value.positionAt(
      now + _serverOffset,
      knownDuration: duration,
    );
    _applyAudio();
  }

  void _applyAudio() {
    _audioPending = true;
    if (_reconciling != null || _disposed || !active) return;
    final generation = _generation;
    _reconciling = Future<void>.microtask(() async {
      while (_audioPending && _isCurrent(generation) && active) {
        _audioPending = false;
        try {
          await _reconcile(generation);
        } catch (_) {
          if (!_isCurrent(generation)) return;
          _loaded = null;
          _applied = null;
          notice = 'Could not open the room audio. Retrying…';
          _notify();
        }
      }
    }).whenComplete(() => _reconciling = null);
  }

  Future<void> _reconcile(int generation) async {
    final value = snapshot;
    final song = value?.current;
    final relay = _relay;
    if (value == null || song == null || relay == null) return;
    final suppressed =
        !connected ||
        locallyPaused ||
        _interrupted ||
        player.audio.playing ||
        player.videoOwnsAudio;
    if (suppressed) {
      if (_audio case final audio? when audio.playing) {
        await audio.setPlaying(false, keepFocus: true);
      }
      _applied = null;
      return;
    }
    final audio = _audio ??= _newAudio()..onCompleted = _completed;
    final volume = player.settings.volume;
    if (volume != _volume) {
      await audio.volume(volume);
      _volume = volume;
    }
    if (!_isCurrent(generation)) return;
    if (_loaded != song.id || audio.error != null) {
      if (_now - _lastOpenAttempt < 1800) return;
      _lastOpenAttempt = _now;
      final uri = await relay.open(song.id);
      if (!_isCurrent(generation)) return;
      await audio.open(
        uri.toString(),
        play: false,
        start: value.positionAt(_now + _serverOffset),
      );
      if (!_isCurrent(generation)) return;
      _loaded = song.id;
      _applied = null;
      notice = null;
      _notify();
    }
    if (snapshot?.playback != value.playback ||
        !connected ||
        locallyPaused ||
        _interrupted ||
        player.audio.playing ||
        player.videoOwnsAudio) {
      return;
    }
    final measured = audio.duration;
    if (isHost &&
        song.duration == Duration.zero &&
        measured > Duration.zero &&
        measured <= const Duration(hours: 24) &&
        _reportedDuration != song.id &&
        !commandPending &&
        connected) {
      _reportedDuration = song.id;
      unawaited(command('duration', position: measured.inMilliseconds));
    }
    final target = value.positionAt(
      _now + _serverOffset,
      knownDuration: duration,
    );
    final changed = _applied != value.playback;
    if (!audio.buffering &&
        !audio.completed &&
        (changed || _now - _lastCorrection >= 2000) &&
        (audio.position - target).inMilliseconds.abs() >
            (changed ? 180 : 650)) {
      _lastCorrection = _now;
      _seekingLocal = true;
      try {
        await audio.seek(target);
      } finally {
        _seekingLocal = false;
      }
    } else if (audio.completed &&
        changed &&
        duration - target > const Duration(milliseconds: 500)) {
      await audio.seek(target);
    }
    if (!_isCurrent(generation) || snapshot?.playback != value.playback) return;
    final shouldPlay =
        value.playback.playing &&
        !audio.completed &&
        connected &&
        !locallyPaused &&
        !_interrupted &&
        !player.audio.playing &&
        !player.videoOwnsAudio;
    if (audio.playing != shouldPlay) {
      await audio.setPlaying(shouldPlay, keepFocus: !shouldPlay);
    }
    _applied = value.playback;
  }

  void _completed() {
    if (isHost &&
        current?.duration == Duration.zero &&
        !_seekingLocal &&
        snapshot?.playback.playing == true) {
      unawaited(command('ended'));
    }
  }

  Future<void> _beforeLocalPlayback() async {
    if (!active) return;
    pauseHere();
    await _reconciling;
  }

  void _personalPlayerChanged() {
    if (!active || (!player.audio.playing && !player.videoOwnsAudio)) return;
    if (locallyPaused) return;
    locallyPaused = true;
    _notify();
    _applyAudio();
  }

  Future<void> resumeHere() async {
    if (!active || player.videoOwnsAudio) return;
    await player.setPlayback(false);
    if (!active || player.audio.playing || player.videoOwnsAudio) return;
    locallyPaused = false;
    _notify();
    _applyAudio();
  }

  void pauseHere() {
    if (!active) return;
    locallyPaused = true;
    _notify();
    _applyAudio();
  }

  void interrupt(bool value) {
    if (!active || value == _interrupted) return;
    _interrupted = value;
    _applyAudio();
  }

  void _accountChanged() {
    if (_session case final session?
        when session.registered && sync.url != session.invite.backend) {
      unawaited(
        leave(reason: 'Signed out of the Auralis account for this room.'),
      );
    } else {
      _notify();
    }
  }

  Future<void> command(String action, {int? position, String? target}) =>
      _command({
        'action': action,
        'trackId': current?.id,
        'position': position,
        'target': target,
      });

  Future<void> changePermissions(
    RoomMember member,
    Set<RoomPermission> selected,
  ) => _command({
    'action': 'permissions',
    'memberId': member.id,
    'permissions': selected.map((permission) => permission.name).toList(),
  });

  Future<void> remove(RoomMember member) =>
      _command({'action': 'remove', 'memberId': member.id});

  Future<void> _command(RoomJson input) async {
    final session = _session;
    if (!connected || session == null || commandPending) return;
    commandPending = true;
    notice = null;
    _notify();
    try {
      await _request(
        'POST',
        session.uri('command'),
        token: session.token,
        json: input,
      );
    } catch (error) {
      if (_session == session) notice = describe(error);
    } finally {
      if (_session == session) {
        commandPending = false;
        _notify();
      }
    }
  }

  Future<void> add(Track track) async {
    final session = _session;
    if (session == null || !allows(RoomPermission.queue) || uploading) return;
    uploading = true;
    uploadProgress.value = null;
    notice = null;
    _notify();
    String? id;
    bool active() => _session == session && !_disposed;
    try {
      await telegram.withRoomAudio(
        track,
        active: active,
        release: (track, action) => player.withAudioReleased(track, action),
        share: (resolved, file) async {
          final handle = await file.open();
          try {
            final length = await handle.length();
            final prefix = await handle.read(16);
            await handle.setPosition(0);
            if (!active()) return;
            final remote = await _request(
              'POST',
              session.uri('upload'),
              token: session.token,
              json: {
                'title': _metadata(
                  resolved.title,
                  160,
                  fallback: 'Shared audio',
                ),
                'artist': _metadata(resolved.artist, 120),
                'length': length,
                'duration': resolved.duration.inMilliseconds.clamp(
                  0,
                  24 * 60 * 60 * 1000,
                ),
                'mime': _mime(resolved, prefix),
              },
            );
            id = remote['id'] as String;
            final chunk = remote['chunkSize'] as int;
            if (chunk < 1 || chunk > 1024 * 1024) {
              throw const FormatException('Invalid upload chunk size.');
            }
            for (var offset = 0; offset < length; offset += chunk) {
              if (!active() ||
                  self?.permissions.contains(RoomPermission.queue) != true) {
                throw StateError('Sharing was cancelled.');
              }
              uploadProgress.value = offset / length;
              final bytes = await handle.read(min(chunk, length - offset));
              await _request(
                'PUT',
                session.uri('upload/$id/$offset'),
                token: session.token,
                bytes: bytes,
              );
            }
            if (!active()) return;
            await _request(
              'POST',
              session.uri('upload/$id'),
              token: session.token,
              json: {},
            );
            id = null;
          } finally {
            await handle.close();
          }
        },
      );
    } catch (error) {
      if (active()) notice = describe(error);
    } finally {
      if (id != null && active()) {
        try {
          await _request(
            'DELETE',
            session.uri('upload/$id'),
            token: session.token,
          );
        } catch (_) {
          // The Worker also removes incomplete uploads on its expiry timer.
        }
      }
      if (active()) {
        uploading = false;
        uploadProgress.value = null;
        _notify();
      }
    }
  }

  String _metadata(String value, int limit, {String fallback = ''}) {
    final clean = value
        .replaceAll(
          RegExp(r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]'),
          ' ',
        )
        .trim();
    if (clean.isEmpty) return fallback;
    final text = StringBuffer();
    for (final code in clean.runes) {
      if (text.length + (code > 0xffff ? 2 : 1) > limit) break;
      text.writeCharCode(code);
    }
    return text.toString();
  }

  String _mime(Track track, List<int> bytes) {
    bool starts(String text, [int offset = 0]) =>
        bytes.length >= offset + text.length &&
        listEquals(bytes.sublist(offset, offset + text.length), text.codeUnits);
    if (starts('fLaC')) return 'audio/flac';
    if (starts('ftyp', 4)) return 'audio/mp4';
    if (starts('OggS')) return 'audio/ogg';
    if ((starts('RIFF') || starts('RF64')) && starts('WAVE', 8)) {
      return 'audio/wav';
    }
    if (bytes.length >= 4 &&
        listEquals(bytes.sublist(0, 4), [0x30, 0x26, 0xb2, 0x75])) {
      return 'audio/x-ms-wma';
    }
    if (track.mime == 'audio/flac' && starts('ID3')) return 'audio/flac';
    if (bytes.length > 1 && bytes[0] == 255 && (bytes[1] & 246) == 240) {
      return 'audio/aac';
    }
    if (starts('ID3') ||
        (bytes.length > 1 && bytes[0] == 255 && (bytes[1] & 224) == 224)) {
      return 'audio/mpeg';
    }
    throw const RoomException('UNSUPPORTED_AUDIO', 415);
  }

  Future<RoomJson> _request(
    String method,
    Uri uri, {
    String? token,
    RoomJson? json,
    List<int>? bytes,
  }) async {
    HttpClientRequest? pending;
    var timedOut = false;
    Future<RoomJson> send() async {
      final request = pending = await _http.openUrl(method, uri);
      if (timedOut) {
        request.abort();
        throw TimeoutException('Room request timed out.');
      }
      request.followRedirects = false;
      if (token != null) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      if (json != null || bytes != null) {
        final payload = bytes ?? utf8.encode(jsonEncode(json));
        request.headers.contentType = json == null
            ? ContentType.binary
            : ContentType.json;
        request.contentLength = payload.length;
        request.add(payload);
      }
      final response = await request.close();
      final output = BytesBuilder();
      await for (final chunk in response) {
        if (output.length + chunk.length > 256 * 1024) {
          throw const FormatException('Invalid room response.');
        }
        output.add(chunk);
      }
      final RoomJson data;
      try {
        data = jsonDecode(utf8.decode(output.takeBytes())) as RoomJson;
      } catch (_) {
        throw RoomException(
          response.statusCode == 404 ? 'NOT_FOUND' : 'ROOMS_UNAVAILABLE',
          response.statusCode,
        );
      }
      if (response.statusCode >= 200 &&
          response.statusCode < 300 &&
          data['ok'] == true) {
        return data;
      }
      throw RoomException(
        data['code'] as String? ?? 'ROOM_BACKEND_ERROR',
        response.statusCode,
      );
    }

    return send().timeout(
      const Duration(seconds: 25),
      onTimeout: () {
        timedOut = true;
        pending?.abort();
        throw TimeoutException('Room request timed out.');
      },
    );
  }

  Future<void> _releaseRemote(_RoomSession session) async {
    try {
      await _request(
        'DELETE',
        session.uri('member'),
        token: session.token,
      ).timeout(const Duration(seconds: 5));
    } catch (_) {
      // Local playback still stops during an outage. The room has a fixed expiry.
    }
  }

  Future<void> leave({bool remote = true, String? reason}) =>
      _leaving ??= Future<void>.microtask(() => _leave(remote, reason))
          .whenComplete(() => _leaving = null);

  Future<void> _leave(bool remote, String? reason) async {
    final session = _session;
    final relay = _relay;
    final socket = _socket;
    final audio = _audio;
    final audioWork = _reconciling;
    ++_generation;
    _session = null;
    _audio = null;
    _relay = null;
    _socket = null;
    _loaded = null;
    _volume = null;
    _applied = null;
    _reportedDuration = null;
    _lastOpenAttempt = -10000;
    _startingSocket = false;
    snapshot = null;
    connected = false;
    uploading = false;
    commandPending = false;
    busy = true;
    notice = reason;
    _retry?.cancel();
    _tick?.cancel();
    _notify();
    final releasing = remote && session != null
        ? _releaseRemote(session)
        : null;
    if (socket != null) unawaited(socket.close());
    try {
      await relay?.close();
      await audioWork;
      if (audio != null) {
        audio.onCompleted = null;
        if (audio is MpvBackend) {
          await audio.shutdown(
            keepFocus: player.audio.playing || player.videoOwnsAudio,
          );
        } else {
          await audio.shutdown();
        }
      }
      await releasing;
    } finally {
      busy = false;
      _notify();
    }
  }

  Future<void> shutdown() async {
    if (_disposed) return;
    await leave();
    _http.close(force: true);
    dispose();
  }

  @override
  void dispose() {
    _disposed = true;
    sync.removeListener(_accountChanged);
    player.viewChanges.removeListener(_personalPlayerChanged);
    if (player.beforeLocalPlayback == _beforeLocalPlayback) {
      player.beforeLocalPlayback = null;
    }
    _retry?.cancel();
    _tick?.cancel();
    _http.close(force: true);
    progress.dispose();
    uploadProgress.dispose();
    super.dispose();
  }
}

class _RoomSession {
  const _RoomSession(this.invite, this.id, this.token, this.registered);
  final RoomInvite invite;
  final String id, token;
  final bool registered;
  Uri uri(String operation) =>
      invite.backend.replace(path: '/v1/rooms/${invite.code}/$operation');
}
