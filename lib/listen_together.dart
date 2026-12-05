import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_popups.dart';
import 'app_theme.dart';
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
      waitForExit: true,
      builder: (_) => _ListeningRoomDialog(room: room, input: input),
    );
  } finally {
    input.dispose();
  }
}

class _ListeningRoomDialog extends StatelessWidget {
  const _ListeningRoomDialog({required this.room, required this.input});

  final ListeningRoom room;
  final TextEditingController input;

  void _join() => unawaited(room.enter(invite: input.text));

  Future<void> _copyCode(BuildContext context, String code) async {
    var message = 'Room code copied.';
    try {
      await Clipboard.setData(ClipboardData(text: code));
    } catch (_) {
      message = 'Could not copy the room code.';
    }
    if (context.mounted) showAuralisNotice(context, message);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: room,
    builder: (context, _) {
      final colors = Theme.of(context).colorScheme;
      final signedIn = room.sync.signedIn;
      final code = room.displayCode;
      return AuralisDialog(
        width: 444,
        title: const AuralisDialogTitle(
          'Listen Together',
          actions: [AuralisDialogClose(tooltip: 'Close Listen Together')],
        ),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            if (!signedIn)
              const _RoomBanner(
                icon: Icons.headphones_rounded,
                title: 'Auralis account required',
                subtitle:
                    'Sign in under Account & sync to create or join a room.',
              )
            else if (code != null) ...[
              ListenableBuilder(
                listenable: room.player.viewChanges,
                builder: (context, _) {
                  final track = room.host || room.player.followingRoom
                      ? room.player.current
                      : null;
                  return _RoomBanner(
                    icon: room.host
                        ? Icons.sensors_rounded
                        : Icons.headphones_rounded,
                    title: room.host
                        ? 'Hosting this room'
                        : 'Listening with the host',
                    subtitle: track == null
                        ? room.host
                              ? 'Play a song to start listening together.'
                              : 'Waiting for the host to play a song.'
                        : [
                            track.title,
                            if (track.artist.trim().isNotEmpty) track.artist,
                          ].join(' · '),
                  );
                },
              ),
              _roomCodeCard(context, code),
            ] else ...[
              _RoomBanner(
                icon: Icons.groups_rounded,
                title: 'Play the same songs in sync',
                subtitle: 'Everyone needs access to the same Telegram songs.',
                action: FilledButton.icon(
                  onPressed: room.working
                      ? null
                      : () => unawaited(room.enter()),
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Create room'),
                ),
              ),
              _joinCard(context),
            ],
            if (room.error case final error?)
              Semantics(
                liveRegion: true,
                child: Material(
                  color: colors.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Row(
                      spacing: 8,
                      children: [
                        Icon(
                          Icons.error_outline_rounded,
                          size: 18,
                          color: colors.onErrorContainer,
                        ),
                        Expanded(
                          child: Text(
                            error,
                            style: TextStyle(color: colors.onErrorContainer),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (room.working)
              const LinearProgressIndicator(
                semanticsLabel: 'Connecting to room',
              ),
          ],
        ),
        actions: [
          if (code != null)
            FilledButton.tonalIcon(
              onPressed: room.working
                  ? null
                  : () => unawaited(room.leave().catchError((Object _) {})),
              icon: Icon(
                room.host ? Icons.stop_circle_outlined : Icons.logout_rounded,
              ),
              label: Text(room.host ? 'End room' : 'Leave room'),
            ),
        ],
      );
    },
  );

  Widget _joinCard(BuildContext context) => AuralisOptionCard(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Text('Join a room', style: Theme.of(context).textTheme.titleMedium),
          TextField(
            controller: input,
            enabled: !room.working,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.go,
            onSubmitted: room.working ? null : (_) => _join(),
            contextMenuBuilder: auralisTextContextMenu,
            decoration: const InputDecoration(
              labelText: 'Room code',
              prefixIcon: Icon(Icons.key_rounded),
            ),
          ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: FilledButton.tonalIcon(
              onPressed: room.working ? null : _join,
              icon: const Icon(Icons.arrow_forward_rounded),
              label: const Text('Join room'),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _roomCodeCard(BuildContext context, String code) {
    final theme = Theme.of(context);
    return AuralisOptionCard(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          spacing: 8,
          children: [
            Text('Room code', style: theme.textTheme.labelLarge),
            SelectableText(
              code,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleLarge?.copyWith(
                fontFamily: 'monospace',
                fontSize: 18,
                fontWeight: FontWeight.w700,
                letterSpacing: .5,
                color: theme.colorScheme.primary,
              ),
            ),
            if (room.host) ...[
              Text(
                'Share this code with listeners on your sync Worker.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              FilledButton.tonalIcon(
                onPressed: () => unawaited(_copyCode(context, code)),
                icon: const Icon(Icons.copy_rounded),
                label: const Text('Copy room code'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _RoomBanner extends StatelessWidget {
  const _RoomBanner({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.action,
  });

  final IconData icon;
  final String title, subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final shape = auralisSurfaceShape(colors, radius: 18);
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          shape: shape,
          gradient: LinearGradient(
            begin: AlignmentDirectional.centerStart,
            end: AlignmentDirectional.centerEnd,
            colors: [
              Color.alphaBlend(
                colors.primaryContainer.withValues(alpha: .80),
                colors.surface,
              ),
              Color.alphaBlend(
                colors.tertiaryContainer.withValues(alpha: .48),
                colors.surfaceContainer,
              ),
            ],
          ),
        ),
        child: Stack(
          children: [
            PositionedDirectional(
              end: -16,
              bottom: -36,
              child: ExcludeSemantics(
                child: Icon(
                  Icons.graphic_eq_rounded,
                  size: 158,
                  color: colors.onSurface.withValues(alpha: .08),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 10,
                children: [
                  Row(
                    spacing: 12,
                    children: [
                      AuralisDialogIcon(icon),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 3,
                          children: [
                            Text(
                              title,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(subtitle),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (action case final button?)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: button,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
