import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models.dart';
import '../storage.dart';
import '../telegram/td_transport.dart';
import '../telegram/telegram_service.dart';
import 'room_protocol.dart';

final _username = RegExp(r'^[A-Za-z0-9_]{5,32}$');
final _privateLink = RegExp(
  r'^https://t\.me/(?:\+|joinchat/)[A-Za-z0-9_-]{10,100}$',
);

bool _isMember(dynamic status) => switch (status?['@type']) {
  'chatMemberStatusAdministrator' || 'chatMemberStatusMember' => true,
  'chatMemberStatusCreator' ||
  'chatMemberStatusRestricted' => status['is_member'] == true,
  _ => false,
};

bool _mayInvite(dynamic status) =>
    status?['@type'] == 'chatMemberStatusCreator' ||
    status?['rights']?['can_invite_users'] == true;

bool _temporaryFailure(Object error) =>
    error is TimeoutException ||
    error is SocketException ||
    error is TdException && (error.code == 429 || error.code >= 500);

/// Membership changes are serialized and journaled for the signed-in account.
class RoomMemberships {
  RoomMemberships(this.telegram, this.file);
  final TelegramService telegram;
  final File file;
  Future<void> _tail = Future.value();
  List<RoomJson>? _entries;

  Future<T> _serialize<T>(Future<T> Function() action) {
    final next = _tail.then((_) => action());
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<List<RoomJson>> _read() async => _entries ??= await file.exists()
      ? (jsonDecode(await file.readAsString()) as List).cast<RoomJson>()
      : [];

  Future<void> _write(List<RoomJson> entries) async {
    await atomicWrite(file, utf8.encode(jsonEncode(entries)));
    _entries = entries;
  }

  Future<bool> recover({String? keepSession}) => _serialize(() async {
    if (!telegram.ready) return false;
    final entries = await _read();
    if (entries.isEmpty) return false;
    final account = await RoomTelegramAccount.current(telegram);
    var changed = false;
    final retained = <RoomJson>[];
    for (final entry in entries) {
      if (entry['account'] != account.id || entry['session'] == keepSession) {
        retained.add(entry);
        continue;
      }
      try {
        final chat = entry['chat'] as int;
        final status = await account.group(chat);
        if (_isMember(status?['status'])) {
          final member = await account.member(chat);
          final since = member['joined_chat_date'] as int? ?? 0;
          final recorded = entry['since'] as int?;
          final started = entry['started'] as int;
          // An independently renewed membership belongs to the account owner.
          final matches = recorded != null && recorded > 0
              ? recorded == since
              : since != 0 && since >= started - 10 && since <= started + 90;
          if (matches) {
            await account.call({'@type': 'leaveChat', 'chat_id': chat});
          }
        }
        changed = true;
      } catch (error) {
        if (error is TdException && {400, 403, 404}.contains(error.code)) {
          changed = true;
        } else {
          retained.add(entry);
        }
      }
    }
    if (changed) await _write(retained);
    return retained.any(
      (entry) =>
          entry['account'] == account.id && entry['session'] != keepSession,
    );
  });

  Future<bool> join(
    RoomTelegramAccount account,
    TelegramRoomSource source, {
    required String session,
    required bool Function() active,
  }) => _serialize(() async {
    final chat = source.chat;
    var known = await account.group(chat);
    if (_isMember(known?['status'])) return true;
    RoomJson? command;

    if (source.username case final handle? when _username.hasMatch(handle)) {
      final publicChat = await account.optional({
        '@type': 'searchPublicChat',
        'username': handle,
      });
      if (publicChat?['id'] == chat) {
        known = await account.group(chat);
        if (_isMember(known?['status'])) return true;
        if (known?['status']?['@type'] == 'chatMemberStatusLeft' &&
            known?['join_by_request'] != true &&
            (known?['paid_message_star_count'] ?? 0) == 0) {
          command = {'@type': 'joinChat', 'chat_id': chat};
        }
      }
    }
    if (source.invite case final link?
        when command == null && _privateLink.hasMatch(link)) {
      final info = await account.optional({
        '@type': 'checkChatInviteLink',
        'invite_link': link,
      });
      if (info != null &&
          info['creates_join_request'] != true &&
          info['subscription_info'] == null &&
          (info['chat_id'] == 0 || info['chat_id'] == chat)) {
        known = await account.group(chat);
        if (_isMember(known?['status'])) return true;
        if (known?['status']?['@type'] == 'chatMemberStatusLeft' ||
            known == null && info['chat_id'] == 0) {
          command = {'@type': 'joinChatByInviteLink', 'invite_link': link};
        }
      }
    }
    if (command == null || !active()) return false;
    final entries = await _read();
    if (entries.any(
      (entry) =>
          entry['account'] == account.id &&
          entry['chat'] == chat &&
          entry['session'] == session,
    )) {
      return false;
    }
    final entry = <String, dynamic>{
      'account': account.id,
      'chat': chat,
      'session': session,
      'started': DateTime.now().millisecondsSinceEpoch ~/ 1000,
    };
    await _write([...entries, entry]);
    if (!active()) return false;
    try {
      final answer = await account.call(command);
      if (command['@type'] == 'joinChatByInviteLink' &&
          answer['id'] is int &&
          answer['id'] != chat) {
        await _write([
          ...entries,
          {...entry, 'chat': answer['id']},
        ]);
        return false;
      }
      final member = await account.member(chat);
      if (!_isMember(member['status'])) return false;
      await _write([
        ...entries,
        {...entry, 'since': member['joined_chat_date']},
      ]);
      return active();
    } catch (error) {
      if (_temporaryFailure(error)) rethrow;
      return false;
    }
  });
}

class RoomTelegramAccount {
  RoomTelegramAccount._(this._telegram, this._client, this.id);
  final TelegramService _telegram;
  final TdTransport _client;
  final int id;
  bool get currentSession =>
      _telegram.ready && identical(_client, _telegram.transport);

  static Future<RoomTelegramAccount> current(TelegramService telegram) async {
    final client = telegram.transport;
    final me = await client.request({'@type': 'getMe'});
    if (!telegram.ready ||
        !identical(client, telegram.transport) ||
        me['id'] is! int ||
        me['type']?['@type'] == 'userTypeBot') {
      throw StateError('Connect a Telegram account to use Listen Together.');
    }
    return RoomTelegramAccount._(telegram, client, me['id'] as int);
  }

  Future<RoomJson> call(RoomJson input) async {
    if (!currentSession) throw StateError('The Telegram account changed.');
    final result = await _client.request(
      input,
      timeout: const Duration(seconds: 12),
    );
    if (!currentSession) throw StateError('The Telegram account changed.');
    return result;
  }

  Future<RoomJson?> optional(RoomJson input) async {
    try {
      return await call(input);
    } on TdException catch (error) {
      if ({400, 403, 404}.contains(error.code)) return null;
      rethrow;
    }
  }

  Future<RoomJson?> group(int chat) async {
    final value = await optional({'@type': 'getChat', 'chat_id': chat});
    final type = value?['type'];
    if (type?['@type'] != 'chatTypeSupergroup') return null;
    return optional({
      '@type': 'getSupergroup',
      'supergroup_id': type['supergroup_id'],
    });
  }

  Future<RoomJson> member(int chat) => call({
    '@type': 'getChatMember',
    'chat_id': chat,
    'member_id': {'@type': 'messageSenderUser', 'user_id': id},
  });

  Future<Track?> direct(TelegramRoomSource source) async {
    if (!_isMember((await group(source.chat))?['status'])) return null;
    return track(source);
  }

  Future<Track?> track(TelegramRoomSource source) async {
    final message = await optional({
      '@type': 'getMessage',
      'chat_id': source.chat,
      'message_id': source.message,
    });
    return message == null ? null : Track.fromMessage(message, 'Telegram');
  }

  Future<bool> canForward(TelegramRoomSource source) async {
    final properties = await optional({
      '@type': 'getMessageProperties',
      'chat_id': source.chat,
      'message_id': source.message,
    });
    return properties?['can_be_forwarded'] == true;
  }

  Future<({String? username, bool mayInvite})> access(int chat) async {
    final info = await group(chat);
    final usernames = info?['usernames']?['active_usernames'] as List?;
    return (
      username: info?['join_by_request'] == true
          ? null
          : usernames
                ?.whereType<String>()
                .where(_username.hasMatch)
                .firstOrNull,
      mayInvite: _mayInvite(info?['status']),
    );
  }

  Future<String?> invite(int chat, int expiresAt) async {
    final result = await optional({
      '@type': 'createChatInviteLink',
      'chat_id': chat,
      'name': 'Auralis Listen Together',
      'expiration_date': expiresAt ~/ 1000,
      'member_limit': 24,
      'creates_join_request': false,
    });
    final link = result?['invite_link'];
    return link is String && _privateLink.hasMatch(link) ? link : null;
  }

  Future<void> revoke(int chat, String link) async {
    await call({
      '@type': 'revokeChatInviteLink',
      'chat_id': chat,
      'invite_link': link,
    });
  }

  Future<int?> botChat(RoomBotIdentity bot) async {
    final user = await optional({'@type': 'getUser', 'user_id': bot.id});
    if (user?['type']?['@type'] == 'userTypeBot') {
      return (await call({
            '@type': 'createPrivateChat',
            'user_id': bot.id,
            'force': false,
          }))['id']
          as int?;
    }
    if (!_username.hasMatch(bot.username)) return null;
    final chat = await optional({
      '@type': 'searchPublicChat',
      'username': bot.username,
    });
    final type = chat?['type'];
    if (type?['@type'] != 'chatTypePrivate' || type?['user_id'] != bot.id) {
      return null;
    }
    final found = await optional({'@type': 'getUser', 'user_id': bot.id});
    if (found?['type']?['@type'] != 'userTypeBot') return null;
    return chat?['id'] as int?;
  }

  Future<void> startBot(RoomBotIdentity bot, int chat, String proof) async {
    final sent = await call({
      '@type': 'sendBotStartMessage',
      'bot_user_id': bot.id,
      'chat_id': chat,
      'parameter': proof,
    });
    if (sent['sending_state']?['@type'] == 'messageSendingStateFailed') {
      throw StateError('Telegram could not start the room bot.');
    }
  }

  Future<bool> forward(TelegramRoomSource source, int chat) async {
    if (!await canForward(source)) return false;
    final sent = await call({
      '@type': 'forwardMessages',
      'chat_id': chat,
      'from_chat_id': source.chat,
      'message_ids': [source.message],
      'send_copy': false,
      'remove_caption': false,
      'options': {'@type': 'messageSendOptions', 'disable_notification': true},
    });
    return (sent['messages'] as List? ?? []).any(
      (dynamic message) =>
          message != null &&
          message['sending_state']?['@type'] != 'messageSendingStateFailed',
    );
  }

  Future<List<RoomJson>> messages(int chat) async =>
      ((await call({
                    '@type': 'getChatHistory',
                    'chat_id': chat,
                    'from_message_id': 0,
                    'offset': 0,
                    'limit': 30,
                    'only_local': false,
                  }))['messages']
                  as List? ??
              [])
          .cast<RoomJson>();
}
