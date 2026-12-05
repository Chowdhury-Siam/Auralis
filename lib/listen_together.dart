import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_popups.dart';
import 'models.dart';
import 'player.dart';
import 'sync/controller.dart';

class ListeningRoom extends ChangeNotifier {
  ListeningRoom(this.sync, this.player, this.findTrack) {
    sync.addListener(_checkAccount);
  }

  final SyncController sync;
  final PlayerController player;
  final Track? Function(String) findTrack;
  static final _codePattern = RegExp(r'^[a-f0-9]{20}$');
  static final _trackPattern = RegExp(r'^-?\d{1,19}:\d{1,19}$');
  Timer? _timer;
  Future<void>? _update;
  SyncAccount? _account;
  String? code, error;
  bool host = false, working = false, _closed = false;
  String? get displayCode => code?.replaceAllMapped(
    RegExp(r'.{5}'), (match) => '${match[0]} ',
  ).trim();

  void _checkAccount() {
    if (_account != null && _account!.token != sync.account?.token) {
      unawaited(leave().catchError((Object _) {}));
    } else if (!_closed) {
      notifyListeners();
    }
  }

  Future<void> enter({String? invite}) async {
    final user = sync.account;
    if (working || code != null || !sync.signedIn || user == null) return;
    final requested = invite?.toLowerCase().replaceAll(RegExp(r'[\s-]'), '');
    if (requested != null && !_codePattern.hasMatch(requested)) {
      error = 'Enter the 20-character room code.';
      notifyListeners();
      return;
    }
    working = true;
    error = null;
    notifyListeners();
    try {
      final watch = Stopwatch()..start();
      final result = await sync.accountRequest(
        requested == null ? '/v1/listen' : '/v1/listen/$requested',
        endpoint: user.url,
        token: user.token,
        method: requested == null ? 'POST' : 'GET',
        data: requested == null ? player.roomPlaybackState() : null,
      );
      if (_closed || sync.account?.token != user.token) return;
      final joined = requested ?? result['code'];
      if (joined is! String || !_codePattern.hasMatch(joined)) {
        throw const FormatException('The Worker did not return a room code.');
      }
      _account = user;
      code = joined;
      host = result['host'] == true;
      player.hostingRoom = host;
      if (!host) await _receive(result, watch);
      if (_closed || code != joined) return;
      _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
    } catch (e) {
      if (code != null && !host) {
        _timer ??= Timer.periodic(const Duration(seconds: 1), (_) => _poll());
      }
      error = e is FormatException ? e.message : 'Could not connect to the listening room.';
    } finally {
      working = false;
      if (!_closed) notifyListeners();
    }
  }

  void _poll() {
    final room = code, user = _account;
    if (_closed ||
        room == null ||
        user == null ||
        _update != null ||
        (host && player.loading)) {
      return;
    }
    final watch = Stopwatch()..start();
    _update = () async {
      try {
        final result = await sync.accountRequest(
          '/v1/listen/$room',
          endpoint: user.url,
          token: user.token,
          method: host ? 'PUT' : 'GET',
          data: host ? player.roomPlaybackState() : null,
        );
        if (_closed || code != room) return;
        if (!host) await _receive(result, watch);
        error = null;
      } catch (e) {
        if (!_closed && code == room) {
          error = e is FormatException ? e.message : 'Connection interrupted. Retrying…';
          if (e is FormatException && e.message == 'Listening room expired or was closed') {
            _timer?.cancel();
            code = null;
            _account = null;
            await player.leaveRoomPlayback().catchError((Object _) {});
          }
        }
      } finally {
        _update = null;
        if (!_closed) notifyListeners();
      }
    }();
  }

  Future<void> _receive(Map<String, dynamic> reply, Stopwatch elapsed) async {
    final state = reply['state'], now = reply['now'];
    if (state is! Map || now is! int) {
      throw const FormatException('Invalid listening room response.');
    }
    final queue = state['queue'], index = state['index'], playing = state['playing'];
    final stamp = state['updatedAt'], position = state['position'];
    if (queue is! List || queue.length > 70 ||
        !queue.every((id) => id is String && _trackPattern.hasMatch(id)) ||
        index is! int || index < -1 || index >= queue.length ||
        playing is! bool || stamp is! int || position is! int ||
        position < 0 || position > 86400000) {
      throw const FormatException('Invalid listening room playback.');
    }
    if (now - stamp > 5000) {
      await player.pauseRoomPlayback();
      throw const FormatException('Waiting for the host to reconnect.');
    }
    final transit = elapsed.elapsedMilliseconds ~/ 2;
    final packetAge = (now - stamp).clamp(0, 3000);
    final measuredAt = elapsed.elapsedMilliseconds;
    Duration target() => Duration(milliseconds: position + (playing
        ? packetAge + transit + elapsed.elapsedMilliseconds - measuredAt : 0));
    await player.followRoomQueue(queue.cast<String>(), index, target, playing, findTrack);
  }

  Future<void> leave() async {
    final room = code, user = _account, owner = host;
    _timer?.cancel();
    code = null;
    _account = null;
    host = false;
    player.hostingRoom = false;
    await _update;
    if (owner && room != null && user != null && sync.account?.token == user.token) {
      try {
        await sync.accountRequest('/v1/listen/$room', endpoint: user.url, token: user.token, method: 'DELETE');
      } catch (_) {
        // An offline host stops updating the room and it expires.
      }
    }
    if (!_closed) {
      await player.leaveRoomPlayback();
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _closed = true;
    _timer?.cancel();
    player.hostingRoom = false;
    sync.removeListener(_checkAccount);
    super.dispose();
  }
}

Future<void> showListeningRoom(BuildContext context, ListeningRoom room) async {
  final input = TextEditingController();
  try {
    await showAuralisDialog<void>(
      context: context,
      builder: (context) => ListenableBuilder(
        listenable: room,
        builder: (context, _) => AlertDialog(
          icon: const Icon(Icons.groups_rounded),
          title: const Text('Listen Together'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                if (!room.sync.signedIn)
                  const Text('Sign in under Account & sync to create or join a room.')
                else if (room.displayCode case final code?) ...[
                  Text(room.host ? 'Share this code with listeners on your sync Worker.'
                      : 'Following the host’s playback and queue.'),
                  SelectableText(code, textAlign: TextAlign.center),
                  if (room.host)
                    OutlinedButton.icon(
                      onPressed: () => Clipboard.setData(ClipboardData(text: code)),
                      icon: const Icon(Icons.copy_rounded),
                      label: const Text('Copy room code'),
                    ),
                ] else ...[
                  const Text('Play Telegram songs together. Everyone needs access to the songs.'),
                  TextField(
                    controller: input,
                    enabled: !room.working,
                    decoration: const InputDecoration(labelText: 'Room code'),
                  ),
                ],
                if (room.error case final error?)
                  Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                if (room.working) const LinearProgressIndicator(),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
            if (room.code != null)
              FilledButton.tonal(
                onPressed: room.working ? null : () => unawaited(room.leave().catchError((Object _) {})),
                child: Text(room.host ? 'End room' : 'Leave room'),
              )
            else if (room.sync.signedIn) ...[
              FilledButton.tonal(
                onPressed: room.working ? null : () => unawaited(room.enter()),
                child: const Text('Create room'),
              ),
              FilledButton(
                onPressed: room.working ? null : () => unawaited(room.enter(invite: input.text)),
                child: const Text('Join room'),
              ),
            ],
          ],
        ),
      ),
    );
  } finally {
    input.dispose();
  }
}
