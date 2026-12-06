import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, compute, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr/qr.dart';
import 'package:zxing2/qrcode.dart' as zxing;

import '../account_sync_page.dart';
import '../app_popups.dart';
import '../data_files.dart';
import '../models.dart';
import '../preference_widgets.dart';
import '../settings_view.dart';
import 'listen_together.dart';
import 'room_delivery.dart';
import 'room_protocol.dart';

class ListenTogetherPage extends StatefulWidget {
  const ListenTogetherPage({
    super.key,
    required this.rooms,
    required this.tracks,
    required this.files,
    this.initialSong,
    this.onConnectTelegram,
  });
  final ListenTogether rooms;
  final Iterable<Track> Function() tracks;
  final DataFiles files;
  final Track? initialSong;
  final VoidCallback? onConnectTelegram;

  @override
  State<ListenTogetherPage> createState() => _ListenTogetherPageState();
}

class _ListenTogetherPageState extends State<ListenTogetherPage> {
  final _invite = TextEditingController();
  final _name = TextEditingController();
  static const _platform = MethodChannel('app.auralis/platform');
  bool _creating = false, _readingQr = false;
  bool _temporaryChannels = false, _botDelivery = false;
  String? _error;
  ListenTogether get rooms => widget.rooms;

  @override
  void initState() {
    super.initState();
    _name.text = rooms.sync.username ?? '';
    final song = widget.initialSong;
    if (song != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && rooms.allows(RoomPermission.queue)) {
          unawaited(_share(song));
        }
      });
    }
  }

  @override
  void dispose() {
    _invite.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    setState(() => _error = null);
    try {
      if (_creating) {
        await rooms.create(_name.text, consent: _consent);
      } else {
        await rooms.join(
          _parseInvite(_invite.text),
          _name.text,
          consent: _consent,
        );
      }
    } catch (error) {
      if (mounted) setState(() => _error = ListenTogether.describe(error));
    }
  }

  RoomDeliveryConsent get _consent =>
      (channels: _temporaryChannels, bot: _botDelivery);

  void _clearError(String _) {
    if (_error != null) setState(() => _error = null);
  }

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (mounted && text != null) _setInvite(text.trim());
  }

  RoomInvite _parseInvite(String value) =>
      RoomInvite.parse(value, defaultBackend: rooms.sync.url);

  Uri? get _invitedWorker {
    try {
      return _parseInvite(_invite.text).backend;
    } on FormatException {
      return null;
    }
  }

  void _setInvite(String value) {
    _invite.text = value;
    setState(() => _error = null);
  }

  Future<void> _scanQr() => _importQr(
    () => _platform.invokeMethod<String>('scanRoomQr'),
    failure: 'Couldn’t scan a room QR code. Try opening a QR image.',
  );

  Future<void> _importQr(
    Future<String?> Function() read, {
    required String failure,
  }) async {
    FocusScope.of(context).unfocus();
    setState(() {
      _readingQr = true;
      _error = null;
    });
    try {
      final value = await read();
      if (!mounted || value == null) return;
      try {
        _setInvite(_parseInvite(value).link.toString());
      } on FormatException {
        throw const FormatException(
          'This QR code is not an Auralis room invitation.',
        );
      }
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.message ?? failure);
    } catch (_) {
      if (mounted) setState(() => _error = failure);
    } finally {
      if (mounted) setState(() => _readingQr = false);
    }
  }

  Future<void> _readQr() => _importQr(
    _readQrImage,
    failure: 'Couldn’t find an Auralis room QR code in that image.',
  );

  Future<String?> _readQrImage() async {
    final picked = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: 'QR code image',
          extensions: ['png', 'jpg', 'jpeg', 'webp'],
          mimeTypes: ['image/png', 'image/jpeg', 'image/webp'],
        ),
      ],
    );
    if (picked == null) return null;
    if (await picked.length() > 12 * 1024 * 1024) {
      throw const FormatException('Choose a QR image under 12 MiB.');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(
      await picked.readAsBytes(),
    );
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        final factor = math.min(
          1.0,
          1000 / math.max(descriptor.width, descriptor.height),
        );
        final codec = await descriptor.instantiateCodec(
          targetWidth: math.max(1, (descriptor.width * factor).round()),
          targetHeight: math.max(1, (descriptor.height * factor).round()),
        );
        try {
          final frame = await codec.getNextFrame();
          final image = frame.image;
          try {
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            if (bytes == null) {
              throw const FormatException('Could not read this QR image.');
            }
            return await compute(_decodeQr, (
              width: image.width,
              height: image.height,
              pixels: bytes.buffer.asInt32List(
                bytes.offsetInBytes,
                bytes.lengthInBytes ~/ 4,
              ),
            ));
          } finally {
            image.dispose();
          }
        } finally {
          codec.dispose();
        }
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  }

  Future<void> _account(Uri? worker) async {
    final previousName = rooms.sync.username;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) =>
            AccountSyncPage(onlineSync: rooms.sync, initialWorker: worker),
      ),
    );
    if (mounted && (_name.text.isEmpty || _name.text == previousName)) {
      _name.text = rooms.sync.username ?? '';
    }
  }

  Future<void> _showInvite() async {
    final invite = rooms.invite;
    if (invite == null) return;
    final qr = QrImage(
      QrCode(payload: QrPayload.fromString(invite.link.toString())),
    );
    await showAuralisDialog<void>(
      context: context,
      builder: (context) {
        Future<void> copy(String value, String feedback) async {
          await Clipboard.setData(ClipboardData(text: value));
          if (context.mounted) {
            showAuralisNotice(context, feedback, replace: true);
          }
        }

        return AuralisDialog(
          icon: Icons.qr_code_2_rounded,
          title: const Text('Invite friends'),
          content: Column(
            spacing: 12,
            children: [
              Semantics(
                label: 'Room invitation QR code',
                image: true,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: CustomPaint(
                    painter: _QrPainter(qr),
                    size: const Size.square(192),
                  ),
                ),
              ),
              SelectableText(invite.shareCode, textAlign: TextAlign.center, contextMenuBuilder: auralisTextContextMenu),
              const Text(
                'Share this QR or the full code with people signed in on this Worker.',
                textAlign: TextAlign.center,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => _saveQr(context, qr),
              child: const Text('Save QR'),
            ),
            OutlinedButton(
              onPressed: () => copy(invite.shareCode, 'Room code copied.'),
              child: const Text('Copy code'),
            ),
            FilledButton(
              onPressed: () =>
                  copy(invite.link.toString(), 'Invitation copied.'),
              child: const Text('Copy link'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _saveQr(BuildContext context, QrImage qr) async {
    try {
      final path = await widget.files.savePngPath('Auralis-room.png');
      if (path == null) return;
      final recorder = ui.PictureRecorder();
      _QrPainter(qr).paint(Canvas(recorder), const Size.square(640));
      final picture = recorder.endRecording();
      try {
        final image = await picture.toImage(640, 640);
        try {
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          if (bytes == null) throw StateError('QR image encoding failed.');
          await widget.files.writeBytes(
            path,
            bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
          );
        } finally {
          image.dispose();
        }
      } finally {
        picture.dispose();
      }
      if (context.mounted) showAuralisNotice(context, 'QR image saved.');
    } catch (_) {
      if (context.mounted) {
        showAuralisNotice(context, 'Could not save the QR image.');
      }
    }
  }

  Future<void> _pick() async {
    final library = <String, Track>{
      for (final track in widget.tracks())
        if (track.localUri == null && track.fileId != null) track.id: track,
    }.values.toList();
    final selected = await showAuralisDialog<Track>(
      context: context,
      builder: (_) => _SongPicker(library),
    );
    if (selected != null && mounted) await _share(selected);
  }

  Future<void> _share(Track song) async {
    final approved = await confirmAuralisAction(
      context,
      title: 'Share this song?',
      message:
          'Auralis will try to play “${song.title}” from Telegram for everyone. If your bot is configured, Auralis may forward the song through it where Telegram permits sharing.',
      confirmLabel: 'Add to room',
    );
    if (approved == true && mounted) await rooms.add(song);
  }

  Future<void> _permissions(RoomMember member) async {
    final selected = {...member.permissions};
    final action = await showAuralisDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) => AuralisDialog(
          icon: Icons.manage_accounts_outlined,
          title: Text(member.name),
          content: Column(
            children: [
              for (final permission in RoomPermission.values)
                SwitchListTile(
                  title: Text(permission.label),
                  value: selected.contains(permission),
                  onChanged: (allowed) => refresh(() {
                    if (allowed) {
                      selected.add(permission);
                    } else {
                      selected.remove(permission);
                    }
                  }),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, 'remove'),
              child: const Text('Remove'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, 'save'),
              child: const Text('Save permissions'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'save') {
      await rooms.changePermissions(member, selected);
    } else if (action == 'remove') {
      final approved = await confirmAuralisAction(
        context,
        title: 'Remove ${member.name}?',
        message: 'Their playback access will end and the room will get a new invitation code.',
        confirmLabel: 'Remove',
        destructive: true,
      );
      if (approved == true && mounted) await rooms.remove(member);
    }
  }

  Future<void> _leave() async {
    if (rooms.isHost) {
      final confirmed = await confirmAuralisAction(
        context,
        title: 'End this room?',
        message: 'Everyone will be disconnected and Auralis will clean up temporary Telegram channel access.',
        confirmLabel: 'End room',
        destructive: true,
      );
      if (confirmed != true || !mounted) return;
    }
    await rooms.leave();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: rooms,
    builder: (context, _) => SettingsScaffold(
      title: 'Listen Together',
      parent: 'Music',
      maxWidth: 880,
      body: rooms.active ? _room(context) : _lobby(context),
      actions: [
        if (rooms.active)
          IconButton.filledTonal(
            tooltip: 'Invite friends',
            onPressed: _showInvite,
            icon: const Icon(Icons.qr_code_2_rounded),
          ),
      ],
    ),
  );

  Widget _lobby(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final worker = _creating ? null : _invitedWorker;
    final accountWorker = rooms.sync.url;
    final signedIn =
        accountWorker != null && (worker == null || worker == accountWorker);
    final busy = rooms.busy || _readingQr;
    final telegramReady = rooms.telegram.ready;
    return ListView(
      children: [
        _RoomCard(
          color: colors.secondaryContainer,
          child: Row(
            spacing: 14,
            children: [
              Icon(
                Icons.spatial_audio_off_rounded,
                size: 34,
                color: colors.onSecondaryContainer,
              ),
              Expanded(
                child: Text(
                  'Play music with friends',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    color: colors.onSecondaryContainer,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              label: const Text('Join a room'),
              selected: !_creating,
              onSelected: busy
                  ? null
                  : (_) => setState(() {
                      _creating = false;
                      _error = null;
                    }),
            ),
            ChoiceChip(
              label: const Text('Create a room'),
              selected: _creating,
              onSelected: busy
                  ? null
                  : (_) => setState(() {
                      _creating = true;
                      _error = null;
                    }),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _RoomCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              if (!_creating) ...[
                TextField(
                  contextMenuBuilder: auralisTextContextMenu,
                  controller: _invite,
                  onChanged: (_) => setState(() => _error = null),
                  enabled: !busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    labelText: 'Room code or invitation link',
                  ),
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    TextButton.icon(
                      onPressed: busy ? null : _paste,
                      icon: const Icon(Icons.content_paste_rounded),
                      label: const Text('Paste invite'),
                    ),
                    if (defaultTargetPlatform == TargetPlatform.android)
                      FilledButton.tonalIcon(
                        onPressed: busy ? null : _scanQr,
                        icon: const Icon(Icons.qr_code_scanner_rounded),
                        label: const Text('Scan QR code'),
                      ),
                    TextButton.icon(
                      onPressed: busy ? null : _readQr,
                      icon: const Icon(Icons.image_outlined),
                      label: const Text('Open QR image'),
                    ),
                  ],
                ),
              ],
              if (signedIn && telegramReady)
                TextField(
                  contextMenuBuilder: auralisTextContextMenu,
                  controller: _name,
                  onChanged: _clearError,
                  enabled: !busy,
                  maxLength: 40,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.done,
                  onSubmitted: busy ? null : (_) => _submit(),
                  decoration: const InputDecoration(
                    labelText: 'Display name',
                    counterText: '',
                  ),
                ),
              if (!signedIn)
                Text(
                  worker == null
                      ? 'Sign in to your Auralis account to host or join a room.'
                      : 'Sign in to an Auralis account on ${worker.host} to join this room.',
                ),
              if (signedIn && !telegramReady)
                const Text(
                  'Connect your Telegram account to use Listen Together.',
                ),
              if (signedIn && telegramReady) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Join music channels temporarily'),
                  subtitle: const Text(
                    'Auralis will leave channels it joins for this room.',
                  ),
                  value: _temporaryChannels,
                  onChanged: busy
                      ? null
                      : (value) => setState(() => _temporaryChannels = value),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Allow delivery through Telegram bots'),
                  subtitle: const Text(
                    'Auralis can start a room bot with your Telegram account when needed.',
                  ),
                  value: _botDelivery,
                  onChanged: busy
                      ? null
                      : (value) => setState(() => _botDelivery = value),
                ),
              ],
              if (_error ?? rooms.notice case final String message)
                Semantics(
                  liveRegion: true,
                  child: Text(message, style: TextStyle(color: colors.error)),
                ),
              if (busy) const LinearProgressIndicator(),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: FilledButton.icon(
                  onPressed: busy
                      ? null
                      : (!signedIn
                            ? () => _account(worker)
                            : (telegramReady
                                  ? _submit
                                  : widget.onConnectTelegram)),
                  icon: Icon(
                    _creating && signedIn
                        ? Icons.add_rounded
                        : Icons.login_rounded,
                  ),
                  label: Text(
                    signedIn
                        ? (_creating ? 'Create room' : 'Join room')
                        : (accountWorker == null
                              ? 'Sign in'
                              : 'Account & sync'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _room(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final state = rooms.snapshot!;
    final songs = state.songs;
    final current = state.current;
    final host = rooms.isHost;
    final ready = rooms.connected && !rooms.commandPending;
    final status = rooms.connected
        ? '${state.members.where((member) => member.connected).length} connected'
        : 'Reconnecting…';
    final transport = _RoomCard(
      color: colors.primaryContainer,
      foreground: colors.onPrimaryContainer,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          Row(
            spacing: 8,
            children: [
              Icon(
                rooms.connected
                    ? Icons.graphic_eq_rounded
                    : Icons.cloud_off_rounded,
              ),
              Expanded(
                child: Text(
                  status,
                  style: Theme.of(context).textTheme.labelLarge
                      ?.copyWith(color: colors.onPrimaryContainer),
                ),
              ),
              if (!rooms.connected)
                TextButton(
                  onPressed: rooms.reconnect,
                  child: const Text('Retry'),
                ),
            ],
          ),
          Text(
            current?.title ?? 'The queue is empty',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
              color: colors.onPrimaryContainer,
              fontWeight: FontWeight.w800,
            ),
          ),
          if (current != null && current.artist.isNotEmpty)
            Text(current.artist),
          if (rooms.botNotice case final botNotice?)
            Semantics(liveRegion: true, child: Text(botNotice)),
          if (current == null)
            Text(
              rooms.allows(RoomPermission.queue)
                  ? 'Add a song to start listening.'
                  : 'Waiting for someone to add a song.',
            ),
          if (current != null) ...[
            _Timeline(
              rooms: rooms,
              canSeek: ready && rooms.allows(RoomPermission.seek),
            ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                IconButton.filled(
                  tooltip: state.playback.playing ? 'Pause room' : 'Play room',
                  onPressed:
                      ready &&
                          rooms.allows(
                            state.playback.playing
                                ? RoomPermission.pause
                                : RoomPermission.play,
                          )
                      ? () => rooms.command(
                          state.playback.playing ? 'pause' : 'play',
                        )
                      : null,
                  icon: Icon(
                    state.playback.playing
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                  ),
                ),
                IconButton.filledTonal(
                  tooltip: 'Skip song',
                  onPressed:
                      ready &&
                          rooms.allows(RoomPermission.skip) &&
                          songs.indexOf(current) + 1 < songs.length
                      ? () => rooms.command('skip')
                      : null,
                  icon: const Icon(Icons.skip_next_rounded),
                ),
                TextButton.icon(
                  onPressed: rooms.locallyPaused
                      ? rooms.resumeHere
                      : rooms.pauseHere,
                  icon: Icon(
                    rooms.locallyPaused
                        ? Icons.volume_up_rounded
                        : Icons.volume_off_rounded,
                  ),
                  label: Text(
                    rooms.locallyPaused ? 'Resume here' : 'Mute here',
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
    final people = _RoomCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          const _RoomHeading(title: 'Participants'),
          for (final member in state.members)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 2),
              leading: CircleAvatar(
                backgroundColor: member.host
                    ? colors.primaryContainer
                    : colors.tertiaryContainer,
                foregroundColor: member.host
                    ? colors.onPrimaryContainer
                    : colors.onTertiaryContainer,
                child: Text(member.name.characters.first.toUpperCase()),
              ),
              title: Text(
                member.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Wrap(
                spacing: 5,
                runSpacing: 2,
                children: [
                  if (member.host) const Text('Host'),
                  if (member.id == rooms.self?.id) const Text('You'),
                  Text(member.connected ? 'Connected' : 'Offline'),
                  if (!member.host)
                    Text(
                      member.permissions.isEmpty
                          ? 'Listen only'
                          : member.permissions
                                .map((permission) => permission.label)
                                .join(' · '),
                    ),
                ],
              ),
              trailing: host && !member.host
                  ? IconButton(
                      tooltip: 'Manage ${member.name}',
                      onPressed: ready ? () => _permissions(member) : null,
                      icon: const Icon(Icons.tune_rounded),
                    )
                  : null,
            ),
        ],
      ),
    );
    final queue = _RoomCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          _RoomHeading(
            title: 'Room queue',
            action:
                rooms.self?.permissions.contains(RoomPermission.queue) == true
                ? IconButton.filledTonal(
                    tooltip: 'Add song',
                    icon: const Icon(Icons.add_rounded),
                    onPressed: rooms.connected && !rooms.addingSong
                        ? _pick
                        : null,
                  )
                : null,
          ),
          if (rooms.addingSong) ...[
            const Text('Preparing the Telegram source…'),
            const LinearProgressIndicator(),
          ],
          if (songs.isEmpty) const Text('Shared songs will appear here.'),
          for (final song in songs)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 2),
              selected: song == current,
              leading: Icon(
                song == current
                    ? Icons.equalizer_rounded
                    : Icons.music_note_rounded,
              ),
              title: Text(
                song.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: song.artist.isEmpty
                  ? null
                  : Text(
                      song.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
              onTap:
                  ready && song != current && rooms.allows(RoomPermission.skip)
                  ? () => rooms.command('skip', target: song.id)
                  : null,
            ),
        ],
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) => ListView(
        children: [
          transport,
          if (rooms.notice case final String message)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Semantics(
                liveRegion: true,
                child: Text(message, style: TextStyle(color: colors.error)),
              ),
            ),
          const SizedBox(height: 12),
          if (constraints.maxWidth >= 650 &&
              MediaQuery.textScalerOf(context).scale(16) < 22)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 12,
              children: [
                Expanded(child: queue),
                Expanded(child: people),
              ],
            )
          else ...[
            queue,
            const SizedBox(height: 12),
            people,
          ],
          const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: rooms.busy ? null : _leave,
              style: TextButton.styleFrom(foregroundColor: colors.error),
              icon: const Icon(Icons.logout_rounded),
              label: Text(host ? 'End room' : 'Leave room'),
            ),
          ),
        ],
      ),
    );
  }
}

class _RoomHeading extends StatelessWidget {
  const _RoomHeading({required this.title, this.action});
  final String title;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Row(
    spacing: 8,
    children: [
      Expanded(
        child: Semantics(
          header: true,
          child: Text(
            title,
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
        ),
      ),
      ?action,
    ],
  );
}

class _RoomCard extends StatelessWidget {
  const _RoomCard({required this.child, this.color, this.foreground});
  final Widget child;
  final Color? color, foreground;
  @override
  Widget build(BuildContext context) {
    if (color == null) return PreferenceCard(child: child);
    return Material(
      color: color,
      borderRadius: BorderRadius.circular(26),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: IconTheme.merge(
          data: IconThemeData(color: foreground),
          child: DefaultTextStyle.merge(
            style: TextStyle(color: foreground),
            child: child,
          ),
        ),
      ),
    );
  }
}

class _Timeline extends StatefulWidget {
  const _Timeline({required this.rooms, required this.canSeek});
  final ListenTogether rooms;
  final bool canSeek;
  @override
  State<_Timeline> createState() => _TimelineState();
}

class _TimelineState extends State<_Timeline> {
  double? _drag;
  String _time(Duration time) {
    final minutes = time.inMinutes;
    final seconds = time.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  void didUpdateWidget(covariant _Timeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.canSeek) _drag = null;
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Duration>(
    valueListenable: widget.rooms.progress,
    builder: (context, position, _) {
      final duration = widget.rooms.duration;
      final max = math.max(1.0, duration.inMilliseconds.toDouble());
      final value = (_drag ?? position.inMilliseconds.toDouble()).clamp(
        0.0,
        max,
      );
      return Column(
        children: [
          if (duration > Duration.zero)
            Slider(
              value: value,
              max: max,
              semanticFormatterCallback: (value) =>
                  _time(Duration(milliseconds: value.round())),
              onChanged: widget.canSeek
                  ? (value) => setState(() => _drag = value)
                  : null,
              onChangeEnd: widget.canSeek
                  ? (value) {
                      setState(() => _drag = null);
                      final serverLimit =
                          widget.rooms.current?.duration.inMilliseconds ?? 0;
                      unawaited(
                        widget.rooms.command(
                          'seek',
                          position: serverLimit > 0
                              ? math.min(serverLimit, value.round())
                              : value.round(),
                        ),
                      );
                    }
                  : null,
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                _time(
                  _drag == null
                      ? position
                      : Duration(milliseconds: value.round()),
                ),
              ),
              if (duration > Duration.zero) Text(_time(duration)),
            ],
          ),
        ],
      );
    },
  );
}

class _SongPicker extends StatefulWidget {
  const _SongPicker(this.tracks);
  final List<Track> tracks;
  @override
  State<_SongPicker> createState() => _SongPickerState();
}

class _SongPickerState extends State<_SongPicker> {
  String _query = '';
  @override
  Widget build(BuildContext context) {
    final results = widget.tracks
        .where(
          (track) =>
              '${track.title} ${track.artist}'.toLowerCase().contains(_query),
        )
        .toList();
    return AuralisDialog(
      icon: Icons.playlist_add_rounded,
      title: const Text('Add a song'),
      scrollable: false,
      content: Column(
        spacing: 8,
        children: [
          TextField(
            contextMenuBuilder: auralisTextContextMenu,
            autofocus: true,
            onChanged: (query) =>
                setState(() => _query = query.trim().toLowerCase()),
            decoration: const InputDecoration(
              labelText: 'Search your Telegram Library',
            ),
          ),
          Flexible(
            child: results.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(10),
                    child: Text(
                      widget.tracks.isEmpty
                          ? 'Connect Telegram and load a music channel to share songs.'
                          : 'No matching songs.',
                    ),
                  )
                : ListView.builder(
                    shrinkWrap: true,
                    itemCount: results.length,
                    itemBuilder: (context, index) {
                      final track = results[index];
                      return ListTile(
                        leading: const Icon(Icons.music_note_rounded),
                        title: Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: track.artist.isEmpty
                            ? null
                            : Text(
                                track.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                        onTap: () => Navigator.pop(context, track),
                      );
                    },
                  ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

String _decodeQr(({int width, int height, Int32List pixels}) image) {
  final source = zxing.RGBLuminanceSource(
    image.width,
    image.height,
    image.pixels,
  );
  return zxing.QRCodeReader()
      .decode(zxing.BinaryBitmap(zxing.HybridBinarizer(source)))
      .text;
}

class _QrPainter extends CustomPainter {
  const _QrPainter(this.image);
  final QrImage image;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final module = (size.shortestSide / (image.moduleCount + 8))
        .floorToDouble();
    final start = ((size.shortestSide - image.moduleCount * module) / 2)
        .floorToDouble();
    final paint = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (var row = 0; row < image.moduleCount; row++) {
      for (var col = 0; col < image.moduleCount; col++) {
        if (image.isDark(row, col)) {
          canvas.drawRect(
            Rect.fromLTWH(
              start + col * module,
              start + row * module,
              module,
              module,
            ),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrPainter oldDelegate) =>
      oldDelegate.image != image;
}
