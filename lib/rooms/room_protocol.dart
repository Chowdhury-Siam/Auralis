import '../sync/worker_deployment.dart';

typedef RoomDeliveryConsent = ({bool channels, bool bot});

const noRoomDeliveryConsent = (channels: false, bot: false);

enum RoomPermission {
  play('Play'),
  pause('Pause'),
  seek('Seek'),
  skip('Skip'),
  queue('Add songs');

  const RoomPermission(this.label);
  final String label;
}

class RoomInvite {
  const RoomInvite(this.backend, this.code);
  static const prefixLength = 10;
  final Uri backend;
  final String code;
  static final pattern = RegExp(r'^[A-HJ-NP-Z2-9]{26}$');
  String get shareCode => '$code@${backend.host}';
  Uri get link => backend.replace(path: '/listen/$code');

  static RoomInvite parse(String input, {Uri? defaultBackend}) {
    final text = input.trim();
    if (text.contains('://')) {
      final link = Uri.tryParse(text);
      final parts = link?.pathSegments;
      if (link == null ||
          parts == null ||
          parts.length != 2 ||
          parts.first != 'listen' ||
          link.hasQuery ||
          link.hasFragment) {
        throw const FormatException('Paste an Auralis room invitation.');
      }
      final backend = _backend(link.replace(path: '').toString());
      return _validate(backend, parts[1]);
    }
    final parts = text.split('@');
    if (parts.length == 2) {
      return _validate(_backend('https://${parts.last.trim()}'), parts.first);
    }
    if (defaultBackend == null) {
      throw const FormatException(
        'Paste the full room code or invitation link.',
      );
    }
    return _validate(defaultBackend, text);
  }

  static Uri _backend(String value) {
    try {
      return WorkerDeploymentService.backendUri(value);
    } on WorkerDeploymentException {
      throw const FormatException('Paste a valid HTTPS room invitation.');
    }
  }

  static RoomInvite _validate(Uri backend, String value) {
    final code = value.replaceAll(RegExp(r'[\s-]'), '').toUpperCase();
    if (!pattern.hasMatch(code)) {
      throw const FormatException('Enter a valid room code.');
    }
    return RoomInvite(backend, code);
  }
}

typedef RoomJson = Map<String, dynamic>;

typedef RoomBotIdentity = ({int id, String username});
typedef RoomBotRequest = ({String memberId, String proof, String track});

class TelegramRoomSource {
  const TelegramRoomSource({
    required this.chat,
    required this.message,
    this.username,
    this.invite,
    this.bot,
    this.cacheAllowed = false,
    this.owner,
  });

  factory TelegramRoomSource.fromJson(RoomJson json) {
    final bot = json['bot'] as RoomJson?;
    return TelegramRoomSource(
      chat: json['chat'] as int,
      message: json['message'] as int,
      username: json['username'] as String?,
      invite: json['invite'] as String?,
      bot: bot == null
          ? null
          : (id: bot['id'] as int, username: bot['username'] as String),
      cacheAllowed: json['cacheAllowed'] == true,
      owner: json['owner'] as String?,
    );
  }

  final int chat, message;
  final String? username, invite;
  final RoomBotIdentity? bot;
  final bool cacheAllowed;
  final String? owner;
  String get trackId => '$chat:$message';

  RoomJson toJson() => {
    'chat': chat,
    'message': message,
    'cacheAllowed': cacheAllowed,
    'username': ?username,
    'invite': ?invite,
    if (bot case final identity?)
      'bot': {'id': identity.id, 'username': identity.username},
  };
}

class RoomSong {
  RoomSong.fromJson(RoomJson json)
    : id = json['id'] as String,
      title = json['title'] as String,
      artist = json['artist'] as String,
      duration = Duration(milliseconds: json['duration'] as int),
      telegram = json['telegram'] == null
          ? null
          : TelegramRoomSource.fromJson(json['telegram'] as RoomJson);
  final String id, title, artist;
  final Duration duration;
  final TelegramRoomSource? telegram;
}

class RoomMember {
  RoomMember.fromJson(RoomJson json)
    : id = json['id'] as String,
      name = json['name'] as String,
      host = json['host'] == true,
      connected = json['connected'] == true,
      permissions = RoomPermission.values
          .where(
            (permission) =>
                (json['permissions'] as List).contains(permission.name),
          )
          .toSet();
  final String id, name;
  final bool host, connected;
  final Set<RoomPermission> permissions;
}

class RoomSnapshot {
  RoomSnapshot.fromJson(RoomJson json)
    : revision = json['revision'] as int,
      inviteSecret = json['inviteSecret'] as String,
      serverTime = json['serverTime'] as int,
      expiresAt = json['expiresAt'] as int,
      songs = (json['queue'] as List)
          .cast<RoomJson>()
          .map(RoomSong.fromJson)
          .toList(),
      members = (json['members'] as List)
          .cast<RoomJson>()
          .map(RoomMember.fromJson)
          .toList(),
      botRequests = [
        for (final request
            in (json['botRequests'] as List? ?? []).cast<RoomJson>())
          (
            memberId: request['memberId'] as String,
            proof: request['proof'] as String,
            track: request['track'] as String,
          ),
      ],
      playback = _playback(json['playback'] as RoomJson);
  final int revision, serverTime, expiresAt;
  final String inviteSecret;
  final List<RoomSong> songs;
  final List<RoomMember> members;
  final List<RoomBotRequest> botRequests;
  final ({String? id, bool playing, int position, int updatedAt}) playback;

  static ({String? id, bool playing, int position, int updatedAt}) _playback(
    RoomJson json,
  ) => (
    id: json['trackId'] as String?,
    playing: json['playing'] == true,
    position: json['position'] as int,
    updatedAt: json['updatedAt'] as int,
  );

  RoomSong? get current =>
      songs.where((song) => song.id == playback.id).firstOrNull;

  Duration positionAt(int serverTime, {Duration? knownDuration}) {
    final progress =
        playback.position +
        (playback.playing
            ? (serverTime - playback.updatedAt).clamp(0, 24 * 60 * 60 * 1000)
            : 0);
    final end = knownDuration ?? current?.duration ?? Duration.zero;
    return Duration(
      milliseconds: progress.clamp(
        0,
        end > Duration.zero ? end.inMilliseconds : 24 * 60 * 60 * 1000,
      ),
    );
  }
}

class RoomException implements Exception {
  const RoomException(this.code, this.status);
  final String code;
  final int status;
  bool get ended => code == 'ROOM_NOT_FOUND' || code == 'ROOM_SESSION_REVOKED';

  String get message => switch (code) {
    'ROOM_NOT_FOUND' => 'This room was not found or has ended.',
    'ROOM_SESSION_REVOKED' => 'You were removed from this room.',
    'ROOM_FULL' => 'This room is full.',
    'ROOM_PERMISSION_REQUIRED' ||
    'HOST_REQUIRED' => 'The host hasn’t given you permission for this action.',
    'ROOM_QUEUE_LIMIT' => 'The room queue is full.',
    'BOT_IN_USE' => 'Someone else in this room is using that bot.',
    'PLAYBACK_CHANGED' => 'The song changed. Try again with the current song.',
    'RATE_LIMITED' => 'Too many attempts. Try again in a few minutes.',
    'UNAUTHORIZED' => 'Your Auralis account session expired. Sign in again.',
    'TELEGRAM_REQUIRED' =>
      'Connect Telegram and use the latest Auralis app to join rooms.',
    'WORKER_NOT_CONFIGURED' || 'ROOMS_UNAVAILABLE' || 'NOT_FOUND' =>
      'This Worker needs the Listen Together update or is unavailable.',
    'INVALID_NAME' => 'Enter a display name of up to 40 characters.',
    _ => 'The room request could not be completed. Try again.',
  };
}
