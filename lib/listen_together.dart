import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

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
  static final _invitePath = RegExp(r'^/v1/listen/([a-f0-9]{20})$');
  static final _trackPattern = RegExp(r'^-?\d{1,19}:\d{1,19}$');
  static const _ended = 'Listening room expired or was closed';
  Timer? _timer;
  HttpClient? _client;
  Future<void>? _update;
  String? _endpoint, _hostToken;
  Map<String, dynamic>? _state;
  Stopwatch? _stateAge;
  bool _canControl = false;
  String? code, error;
  bool host = false, working = false, _closed = false;
  String? get displayCode =>
      code?.replaceAllMapped(RegExp(r'.{5}'), (match) => '${match[0]} ').trim();
  String? get inviteLink {
    final endpoint = _endpoint ?? sync.account?.url;
    final active = code;
    return endpoint == null || active == null
        ? null
        : '$endpoint/v1/listen/$active';
  }

  bool get canControl =>
      (_canControl || usesLegacyControls) && _userFor(_endpoint) != null;
  bool get _shared => _state?['revision'] is int;
  bool get usesLegacyControls => host && _endpoint != null && !_shared;

  Future<Map<String, dynamic>> _request(
    String path, {
    required String endpoint,
    required String token,
    required String method,
    Map<String, dynamic>? data,
  }) => sync.accountRequest(
    path,
    endpoint: endpoint,
    token: token,
    method: method,
    data: data,
    // Background library sync can close its own client during a retry.
    client: _client ??= HttpClient()
      ..connectionTimeout = const Duration(seconds: 10),
  );

  String _errorMessage(Object failure, String fallback) => switch (failure) {
    FormatException() => failure.message,
    TimeoutException() =>
      'The sync Worker took too long to respond. Try again.',
    HandshakeException() =>
      'Could not establish a secure connection to the sync Worker.',
    SocketException() || HttpException() =>
      'Could not reach the sync Worker. Check your connection and Worker URL.',
    _ => fallback,
  };

  SyncAccount? _userFor(String? endpoint) {
    final user = sync.account;
    return sync.signedIn && user?.url == endpoint && user?.expired == false
        ? user
        : null;
  }

  void _changed() {
    player.roomCanControlPlayback = canControl;
    if (!_closed) notifyListeners();
  }

  void _checkAccount() {
    if (_hostToken != null && _hostToken != _userFor(_endpoint)?.token) {
      unawaited(leave().catchError((Object _) {}));
    } else {
      _changed();
    }
  }

  (String, String) _resolveInvite(String invite, String? worker) {
    final value = invite.trim();
    final uri = Uri.tryParse(value);
    if (uri != null && uri.hasScheme) {
      final match = _invitePath.firstMatch(uri.path);
      if (match == null || uri.hasQuery || uri.hasFragment) {
        throw const FormatException('Enter a Listen Together invite link.');
      }
      return (
        SyncController.normalize(uri.replace(path: '').toString()),
        match[1]!,
      );
    }

    final room = value.toLowerCase().replaceAll(RegExp(r'[\s-]'), '');
    if (!_codePattern.hasMatch(room)) {
      throw const FormatException('Enter the 20-character room code.');
    }
    final endpoint = worker?.trim();
    final service = endpoint == null || endpoint.isEmpty
        ? sync.account?.url ?? sync.serviceUrl
        : endpoint;
    if (service.isEmpty) {
      throw const FormatException(
        'Enter the host’s sync Worker URL or paste their invite link.',
      );
    }
    return (SyncController.normalize(service), room);
  }

  Future<void> enter({String? invite, String? worker}) async {
    if (working || code != null || _closed) return;
    final user = sync.account;
    if (invite == null && _userFor(user?.url) == null) {
      error = 'Sign in to Auralis to create a room.';
      _changed();
      return;
    }
    working = true;
    error = null;
    _changed();
    try {
      final (endpoint, requested) = invite == null
          ? (user!.url, null)
          : _resolveInvite(invite, worker);
      final token = _userFor(endpoint)?.token ?? '';
      final watch = Stopwatch()..start();
      final result = await _request(
        requested == null ? '/v1/listen' : '/v1/listen/$requested',
        endpoint: endpoint,
        token: token,
        method: requested == null ? 'POST' : 'GET',
        data: requested == null
            ? {...player.roomPlaybackState(), 'sharedControls': true}
            : null,
      );
      if (_closed || requested == null && _userFor(endpoint)?.token != token) {
        return;
      }
      final joined = requested ?? result['code'];
      if (joined is! String || !_codePattern.hasMatch(joined)) {
        throw const FormatException('The Worker did not return a room code.');
      }
      host = result['host'] == true;
      _hostToken = host ? token : null;
      _endpoint = endpoint;
      code = joined;
      player.hostingRoom = host;
      final state = result['state'];
      if (!host || state is Map && state['revision'] is int) {
        await _receive(result, watch);
      }
      if (!_closed && code == joined) {
        _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
      }
    } catch (failure) {
      if (!_closed && code != null) {
        _timer ??= Timer.periodic(const Duration(seconds: 1), (_) => _poll());
      }
      error = _errorMessage(
        failure,
        'Could not connect to the listening room.',
      );
    } finally {
      working = false;
      _changed();
    }
  }

  void _poll() {
    if (_update != null || working) return;
    unawaited(
      _runRoomUpdate((endpoint, room, token) async {
        final legacyHost = host && !_shared;
        if (legacyHost && player.loading) return;
        final watch = Stopwatch()..start();
        final result = await _request(
          '/v1/listen/$room',
          endpoint: endpoint,
          token: token,
          method: legacyHost ? 'PUT' : 'GET',
          data: legacyHost ? player.roomPlaybackState() : null,
        );
        if (!_isActive(endpoint, room)) return;
        if (host && result['host'] != true) {
          throw const FormatException('Sign in again to host a room.');
        }
        if (!legacyHost) await _receive(result, watch);
        error = null;
      }),
    );
  }

  bool _isActive(String endpoint, String room) =>
      !_closed && _endpoint == endpoint && code == room;

  Future<void> _changePlayback(RoomPlaybackChange change) =>
      _runRoomUpdate((endpoint, room, token) async {
        if (!canControl || !_shared || token.isEmpty) return;
        for (var attempt = 0; attempt < 2; attempt++) {
          final snapshot = _currentState();
          final watch = Stopwatch()..start();
          final result = await _request(
            '/v1/listen/$room',
            endpoint: endpoint,
            token: token,
            method: 'PUT',
            data: change(snapshot),
          );
          if (!_isActive(endpoint, room)) return;
          final conflict = result['conflict'] == true;
          await _receive(result, watch, apply: !conflict || attempt == 1);
          if (!conflict) {
            error = null;
            return;
          }
          if (!canControl || !_isActive(endpoint, room)) return;
        }
        error = 'Playback changed at the same time. Try again.';
      });

  Future<void> _runRoomUpdate(
    Future<void> Function(String endpoint, String room, String token) run,
  ) async {
    final room = code, endpoint = _endpoint;
    if (_closed || room == null || endpoint == null) return;
    final next = (_update ?? Future<void>.value()).then((_) async {
      if (!_isActive(endpoint, room)) return;
      try {
        await run(endpoint, room, _userFor(endpoint)?.token ?? '');
      } catch (failure) {
        if (!_isActive(endpoint, room)) return;
        error = _errorMessage(failure, 'Connection interrupted. Retrying…');
        if (error == _ended ||
            host && error == 'Sign in again to host a room.') {
          _resetRoom();
          await player.leaveRoomPlayback().catchError((Object _) {});
        } else if (!host && error == 'Sign in again') {
          _canControl = false;
        }
      }
    });
    _update = next;
    try {
      await next;
    } finally {
      if (identical(_update, next)) _update = null;
      _changed();
    }
  }

  Map<String, dynamic> _currentState() {
    final state = _state!;
    final elapsed = state['playing'] == true
        ? _stateAge!.elapsedMilliseconds
        : 0;
    return {
      ...state,
      'position': ((state['position'] as int) + elapsed).clamp(0, 86400000),
    };
  }

  Future<void> _receive(
    Map<String, dynamic> reply,
    Stopwatch elapsed, {
    bool apply = true,
  }) async {
    final state = reply['state'], now = reply['now'];
    if (state is! Map<String, dynamic> || now is! int) {
      throw const FormatException('Invalid listening room response.');
    }
    final queue = state['queue'],
        index = state['index'],
        playing = state['playing'];
    final stamp = state['updatedAt'], position = state['position'];
    if (queue is! List ||
        queue.length > 70 ||
        !queue.every((id) => id is String && _trackPattern.hasMatch(id)) ||
        index is! int ||
        index < -1 ||
        index >= queue.length ||
        playing is! bool ||
        stamp is! int ||
        position is! int ||
        position < 0 ||
        position > 86400000) {
      throw const FormatException('Invalid listening room playback.');
    }

    final shared = state['revision'] is int;
    _canControl = reply['canControl'] == true;
    player.roomPlaybackControl = shared ? _changePlayback : null;
    player.roomCanControlPlayback = canControl;
    if (!shared && now - stamp > 5000) {
      await player.pauseRoomPlayback();
      throw const FormatException('Waiting for the host to reconnect.');
    }
    final transit = elapsed.elapsedMilliseconds ~/ 2;
    final age = (now - stamp).clamp(0, shared ? 86400000 : 3000);
    final receivedPosition = (position + (playing ? age + transit : 0)).clamp(
      0,
      86400000,
    );
    final clock = Stopwatch()..start();
    _state = {...state, 'position': receivedPosition};
    _stateAge = clock;
    if (!apply) return;
    await player.followRoomQueue(
      queue.cast<String>(),
      index,
      () => Duration(
        milliseconds:
            (receivedPosition + (playing ? clock.elapsedMilliseconds : 0))
                .clamp(0, 86400000),
      ),
      playing,
      findTrack,
      asHost: host,
    );
  }

  void _resetRoom() {
    _timer?.cancel();
    code = null;
    _endpoint = null;
    _hostToken = null;
    _state = null;
    _stateAge = null;
    _canControl = false;
    host = false;
    player.hostingRoom = false;
    player.roomCanControlPlayback = false;
    player.roomPlaybackControl = null;
  }

  Future<void> leave() async {
    final room = code, endpoint = _endpoint, token = _hostToken;
    working = true;
    _resetRoom();
    try {
      await _update;
      if (room != null &&
          endpoint != null &&
          token != null &&
          _userFor(endpoint)?.token == token) {
        try {
          await _request(
            '/v1/listen/$room',
            endpoint: endpoint,
            token: token,
            method: 'DELETE',
          );
        } catch (_) {
          // An offline host stops updating the room and it expires.
        }
      }
      if (!_closed) await player.leaveRoomPlayback();
    } finally {
      working = false;
      _changed();
    }
  }

  @override
  void dispose() {
    _closed = true;
    _client?.close(force: true);
    _resetRoom();
    sync.removeListener(_checkAccount);
    super.dispose();
  }
}

Future<void> showListeningRoom(BuildContext context, ListeningRoom room) async {
  final input = TextEditingController();
  final worker = TextEditingController(text: room.sync.serviceUrl);
  try {
    await showAuralisDialog<void>(
      context: context,
      waitForExit: true,
      builder: (_) =>
          _ListeningRoomDialog(room: room, input: input, worker: worker),
    );
  } finally {
    input.dispose();
    worker.dispose();
  }
}

class _ListeningRoomDialog extends StatelessWidget {
  const _ListeningRoomDialog({
    required this.room,
    required this.input,
    required this.worker,
  });

  final ListeningRoom room;
  final TextEditingController input, worker;

  void _join() => unawaited(
    room.enter(
      invite: input.text,
      worker: room.sync.signedIn ? null : worker.text,
    ),
  );

  Future<void> _copy(BuildContext context, String value, String label) async {
    var message = '$label copied.';
    try {
      await Clipboard.setData(ClipboardData(text: value));
    } catch (_) {
      message = 'Could not copy the ${label.toLowerCase()}.';
    }
    if (context.mounted) showAuralisNotice(context, message);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: room,
    builder: (context, _) {
      final colors = Theme.of(context).colorScheme;
      final signedIn = room.sync.signedIn;
      final code = room.code;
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
            if (code != null) ...[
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
                    action: room.canControl && track != null
                        ? FilledButton.tonalIcon(
                            onPressed: room.player.loading
                                ? null
                                : room.player.togglePlayback,
                            icon: Icon(
                              room.player.audio.playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                            ),
                            label: Text(
                              room.player.audio.playing ? 'Pause' : 'Play',
                            ),
                          )
                        : null,
                  );
                },
              ),
              if (!room.host && !room.canControl)
                Text(
                  'Listening only',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              if (room.usesLegacyControls)
                const Text(
                  'Update your sync Worker to enable guest joining and shared controls.',
                ),
              _roomCodeCard(context, code),
            ] else ...[
              _RoomBanner(
                icon: Icons.groups_rounded,
                title: 'Play the same songs in sync',
                subtitle: 'Everyone needs access to the same Telegram songs.',
                action: signedIn
                    ? FilledButton.icon(
                        onPressed: room.working
                            ? null
                            : () => unawaited(room.enter()),
                        icon: const Icon(Icons.add_rounded),
                        label: const Text('Create room'),
                      )
                    : null,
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
              labelText: 'Room code or invite link',
              prefixIcon: Icon(Icons.key_rounded),
            ),
          ),
          if (!room.sync.signedIn)
            TextField(
              controller: worker,
              enabled: !room.working,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.go,
              onSubmitted: room.working ? null : (_) => _join(),
              contextMenuBuilder: auralisTextContextMenu,
              decoration: const InputDecoration(
                labelText: 'Host Worker URL',
                helperText: 'Required only when joining with a room code.',
                prefixIcon: Icon(Icons.link_rounded),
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
    final displayCode = room.displayCode ?? code;
    final invite = room.inviteLink;
    return AuralisOptionCard(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          spacing: 8,
          children: [
            Text('Room code', style: theme.textTheme.labelLarge),
            if (room.host)
              QrImageView(
                data: invite ?? code,
                size: 140,
                padding: const EdgeInsets.all(20),
                backgroundColor: Colors.white,
                semanticsLabel: 'Listen Together room code QR',
              ),
            SelectableText(
              displayCode,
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
                'Scan the QR code or share the invite link to join.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: () =>
                        unawaited(_copy(context, displayCode, 'Room code')),
                    icon: const Icon(Icons.copy_rounded),
                    label: const Text('Copy room code'),
                  ),
                  if (invite != null)
                    FilledButton.tonalIcon(
                      onPressed: () =>
                          unawaited(_copy(context, invite, 'Invite link')),
                      icon: const Icon(Icons.link_rounded),
                      label: const Text('Copy invite link'),
                    ),
                ],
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
