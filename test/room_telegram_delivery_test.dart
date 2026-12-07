import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:auralis/models.dart';
import 'package:auralis/rooms/room_bot.dart';
import 'package:auralis/rooms/room_delivery.dart';
import 'package:auralis/rooms/room_protocol.dart';
import 'package:auralis/rooms/room_telegram.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:auralis/telegram/td_transport.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

const _chat = -1001234567890;
const _existing = -1001234567891;
const _song = 5 << 20;

void main() {
  test('temporary channel membership is recovered and pre-existing membership is retained', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final memberships = RoomMemberships(fixture.telegram, fixture.journal);
    final account = await RoomTelegramAccount.current(fixture.telegram);

    expect(
      await memberships.join(
        account,
        const TelegramRoomSource(chat: _existing, message: _song),
        session: 'room-1',
        active: () => true,
      ),
      isTrue,
    );
    expect(
      await memberships.join(
        account,
        const TelegramRoomSource(
          chat: _chat,
          message: _song,
          username: 'MusicChannel',
        ),
        session: 'room-1',
        active: () => true,
      ),
      isTrue,
    );
    expect(fixture.actions('joinChat').single['chat_id'], _chat);
    final restarted = RoomMemberships(fixture.telegram, fixture.journal);
    expect(await restarted.recover(keepSession: 'room-1'), isFalse);
    expect(fixture.actions('leaveChat'), isEmpty);
    expect(await restarted.recover(), isFalse);
    expect(fixture.actions('leaveChat').single['chat_id'], _chat);
    expect(fixture.member, isFalse);
    expect(
      await account.direct(
        const TelegramRoomSource(chat: _existing, message: _song),
      ),
      isNotNull,
    );
  });

  test(
    'expired or approval-only private links never create a membership request',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final memberships = RoomMemberships(fixture.telegram, fixture.journal);
      final account = await RoomTelegramAccount.current(fixture.telegram);
      const source = TelegramRoomSource(
        chat: _chat,
        message: _song,
        invite: 'https://t.me/+TestInviteCode',
      );

      fixture.link = {'chat_id': _chat, 'creates_join_request': true};
      expect(
        await memberships.join(
          account,
          source,
          session: 'room',
          active: () => true,
        ),
        isFalse,
      );
      fixture.link = null;
      expect(
        await memberships.join(
          account,
          source,
          session: 'room',
          active: () => true,
        ),
        isFalse,
      );
      expect(fixture.actions('joinChatByInviteLink'), isEmpty);
      expect(await fixture.journal.exists(), isFalse);
    },
  );

  test(
    'private invite joins are cleaned up after a temporary Telegram failure',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      fixture.link = {'chat_id': _chat, 'creates_join_request': false};
      final memberships = RoomMemberships(fixture.telegram, fixture.journal);
      final account = await RoomTelegramAccount.current(fixture.telegram);
      const source = TelegramRoomSource(
        chat: _chat,
        message: _song,
        invite: 'https://t.me/+TestInviteCode',
      );
      expect(
        await memberships.join(
          account,
          source,
          session: 'room',
          active: () => true,
        ),
        isTrue,
      );
      expect(fixture.actions('joinChatByInviteLink'), hasLength(1));
      fixture.failLeave = true;
      expect(await memberships.recover(), isTrue);
      expect(fixture.member, isTrue);
      fixture.failLeave = false;
      expect(await memberships.recover(), isFalse);
      expect(fixture.member, isFalse);
    },
  );

  test('protected music can be queued for members without offering forwarding or cache reuse', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    fixture.member = true;
    final account = await RoomTelegramAccount.current(fixture.telegram);
    final vault = MemoryVault();
    final settings = RoomBotSettings(vault, connect: (_) => _FakeBot());
    addTearDown(settings.dispose);
    await settings.configure('123456:abcdefghijklmnopqrstuvwxyz1234567890');
    final delivery = RoomDelivery(
      account: account,
      telegram: fixture.telegram,
      memberships: RoomMemberships(fixture.telegram, fixture.journal),
      settings: settings,
      session: 'room',
      consent: noRoomDeliveryConsent,
      onChanged: () {},
      requestBot: (_) async {},
    );
    addTearDown(delivery.close);
    final track = await account.direct(
      const TelegramRoomSource(chat: _chat, message: _song),
    );
    expect(track, isA<Track>());
    final source = await delivery.shareSource(
      track!,
      DateTime.now().millisecondsSinceEpoch + 60000,
    );
    expect(source.bot, isNull);
    expect(source.cacheAllowed, isFalse);
    expect(source.username, 'MusicChannel');
    expect(await account.forward(source, 123456), isFalse);
    expect(fixture.actions('forwardMessages'), isEmpty);
  });

  test('bot configuration verifies, keeps the prior token on invalid edits and removes cached file IDs', () async {
    final vault = MemoryVault();
    final settings = RoomBotSettings(
      vault,
      connect: (token) => _FakeBot(reject: token.startsWith('654321:')),
    );
    addTearDown(settings.dispose);
    const token = '123456:abcdefghijklmnopqrstuvwxyz1234567890';
    await settings.configure(token);
    expect(settings.api, isNotNull);
    expect(settings.identity?.username, 'AuralisTestBot');
    await settings.remember('file', (
      method: 'sendAudio',
      fileId: 'telegram-file',
    ), settings.api!);
    await settings.configure('654321:abcdefghijklmnopqrstuvwxyz1234567890');
    expect(vault.data['token'], token);
    expect(settings.media('file')?.fileId, 'telegram-file');
    final restored = RoomBotSettings(vault, connect: (_) => _FakeBot());
    addTearDown(restored.dispose);
    await restored.verify();
    expect(restored.media('file')?.fileId, 'telegram-file');
    await restored.remove();
    expect(vault.data, isEmpty);
    expect(restored.configured, isFalse);
  });

  test(
    'delivery permissions are saved independently of the bot token',
    () async {
      final vault = MemoryVault();
      final settings = RoomBotSettings(vault, connect: (_) => _FakeBot());
      addTearDown(settings.dispose);
      await settings.load();
      expect(settings.consent, noRoomDeliveryConsent);
      await settings.setConsent(channels: true);
      expect(settings.deliveryAllowed, isFalse);
      await settings.setConsent(bot: true);
      await settings.configure('123456:abcdefghijklmnopqrstuvwxyz1234567890');
      await settings.remove();

      final reopened = RoomBotSettings(vault, connect: (_) => _FakeBot());
      addTearDown(reopened.dispose);
      await reopened.load();
      expect(reopened.deliveryAllowed, isTrue);
      expect(reopened.configured, isFalse);
      await reopened.setConsent(channels: false);
      expect(vault.data, {'allowBotDelivery': true});
    },
  );

  test(
    'one permitted Telegram forward supplies two authorized listeners',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      fixture.member = true;
      fixture.forwardAllowed = true;
      final account = await RoomTelegramAccount.current(fixture.telegram);
      final bot = _DeliveryBot();
      final settings = RoomBotSettings(MemoryVault(), connect: (_) => bot);
      addTearDown(settings.dispose);
      await settings.configure('123456:abcdefghijklmnopqrstuvwxyz1234567890');
      final firstForward = Completer<void>();
      fixture.onForward = () {
        bot.incoming.add({
          'update_id': 3,
          'message': {
            'chat': {'type': 'private', 'id': 7},
            'from': {'id': 7},
            'forward_origin': {
              'type': 'channel',
              'chat': {'id': _chat},
              'message_id': 5,
            },
            'audio': {'file_id': 'single-telegram-file'},
          },
        });
        firstForward.complete();
      };
      bot.incoming.addAll([
        for (final (id, proof, user) in [
          (1, 'listener-1', 41),
          (2, 'listener-2', 42),
        ])
          {
            'update_id': id,
            'message': {
              'chat': {'type': 'private', 'id': user},
              'from': {'id': user},
              'text': '/start $proof',
            },
          },
      ]);
      final delivery = RoomDelivery(
        account: account,
        telegram: fixture.telegram,
        memberships: RoomMemberships(fixture.telegram, fixture.journal),
        settings: settings,
        session: 'room',
        consent: (channels: true, bot: true),
        onChanged: () {},
        requestBot: (_) async {},
      );
      addTearDown(delivery.close);
      final state = RoomSnapshot.fromJson({
        'revision': 1,
        'inviteSecret': 'ABCDEFGHJKMNPQRS',
        'serverTime': 1000,
        'expiresAt': 100000,
        'queue': [
          {
            'id': 'track-1',
            'title': 'Song',
            'artist': 'Artist',
            'duration': 60000,
            'telegram': {
              'owner': 'host',
              'chat': _chat,
              'message': _song,
              'cacheAllowed': true,
              'bot': {'id': 123456, 'username': 'AuralisTestBot'},
            },
          },
        ],
        'members': [
          for (final id in ['host', 'one', 'two'])
            {'id': id, 'name': id, 'connected': true, 'permissions': []},
        ],
        'botRequests': [
          {'memberId': 'one', 'proof': 'listener-1', 'track': 'track-1'},
          {'memberId': 'two', 'proof': 'listener-2', 'track': 'track-1'},
        ],
        'playback': {
          'trackId': 'track-1',
          'playing': true,
          'position': 0,
          'updatedAt': 1000,
        },
      });
      delivery.update(state, true);
      await firstForward.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 3100));
      delivery.update(state, true);
      await bot.completed.future.timeout(const Duration(seconds: 2));
      expect(bot.delivered, {
        41: 'single-telegram-file',
        42: 'single-telegram-file',
      });
      expect(fixture.actions('forwardMessages'), hasLength(1));
      expect(fixture.actions('sendBotStartMessage').single['chat_id'], 123456);
      expect(fixture.actions('forwardMessages').single['chat_id'], 123456);
      expect(fixture.actions('joinChat'), isEmpty);
      expect(fixture.actions('addChatMember'), isEmpty);
      expect(settings.media('$_chat:$_song')?.fileId, 'single-telegram-file');
    },
  );
}

class _FakeBot extends RoomBotApi {
  _FakeBot({this.reject = false}) : super('test-token');
  final bool reject;
  @override
  Future<RoomBotIdentity> identity() async {
    if (reject) throw const RoomBotException(401);
    return (id: 123456, username: 'AuralisTestBot');
  }

  @override
  Future<Uint8List?> photo(int id) async => null;
}

class _DeliveryBot extends _FakeBot {
  final incoming = <RoomJson>[];
  final delivered = <int, String>{};
  final completed = Completer<void>();

  @override
  Future<List<RoomJson>> updates() async {
    final batch = List.of(incoming);
    incoming.clear();
    return batch;
  }

  @override
  Future<void> deliver(
    int recipient,
    RoomBotMedia media,
    String caption,
  ) async {
    delivered[recipient] = media.fileId;
    if (delivered.length == 2) completed.complete();
  }
}

class _Fixture {
  _Fixture(this.root) {
    td.onRequest = (request) async {
      switch (request['@type']) {
        case 'getMe':
          return {
            'id': 7,
            'type': {'@type': 'userTypeRegular'},
          };
        case 'getChat':
          final id = request['chat_id'];
          return {
            'id': id,
            'type': {'@type': 'chatTypeSupergroup', 'supergroup_id': id},
          };
        case 'getSupergroup':
          final joined = request['supergroup_id'] == _existing || member;
          return {
            'status': {
              '@type': joined
                  ? 'chatMemberStatusMember'
                  : 'chatMemberStatusLeft',
            },
            'usernames': {
              'active_usernames': ['MusicChannel'],
            },
          };
        case 'getChatMember':
          return {
            'status': {
              '@type': member
                  ? 'chatMemberStatusMember'
                  : 'chatMemberStatusLeft',
            },
            'joined_chat_date': joinedAt,
          };
        case 'searchPublicChat':
          return {'id': _chat};
        case 'checkChatInviteLink':
          if (link == null) throw TdException(400, 'INVITE_HASH_EXPIRED');
          return link;
        case 'joinChat':
        case 'joinChatByInviteLink':
          joinedAt = DateTime.now().millisecondsSinceEpoch ~/ 1000;
          member = true;
          return {'id': _chat};
        case 'leaveChat':
          if (failLeave) throw TdException(503, 'Offline');
          member = false;
          return {'@type': 'ok'};
        case 'getUser':
          return {
            'id': 123456,
            'type': {'@type': 'userTypeBot'},
          };
        case 'createPrivateChat':
          return {'id': 123456};
        case 'forwardMessages':
          onForward?.call();
          return {
            'messages': [
              {'id': 23},
            ],
          };
        case 'getMessageProperties':
          return {'can_be_forwarded': forwardAllowed};
        case 'getMessage':
          return {
            'id': _song,
            'chat_id': request['chat_id'],
            'content': {
              '@type': 'messageAudio',
              'audio': {
                'title': 'Song',
                'performer': 'Artist',
                'file_name': 'song.mp3',
                'mime_type': 'audio/mpeg',
                'duration': 60,
                'audio': {'id': 1, 'size': 5000},
              },
            },
          };
        default:
          return {'@type': 'ok'};
      }
    };
  }

  static Future<_Fixture> create() async =>
      _Fixture(await Directory.systemTemp.createTemp('auralis-room-delivery-'));
  final Directory root;
  final td = FakeTd();
  late final telegram = TelegramService(root, MemoryVault(), transport: td)
    ..state = 'authorizationStateReady';
  File get journal => File('${root.path}/memberships.json');
  int joinedAt = 0;
  bool member = false, failLeave = false, forwardAllowed = false;
  void Function()? onForward;
  RoomJson? link;

  List<RoomJson> actions(String type) =>
      td.requests.where((item) => item['@type'] == type).toList();

  Future<void> close() async {
    await telegram.shutdown();
    await root.delete(recursive: true);
  }
}
