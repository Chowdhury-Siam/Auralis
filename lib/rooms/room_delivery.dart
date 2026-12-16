import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show VoidCallback;

import '../models.dart';
import '../telegram/stream_proxy.dart';
import '../telegram/td_transport.dart';
import '../telegram/telegram_service.dart';
import 'room_bot.dart';
import 'room_protocol.dart';
import 'room_telegram.dart';

typedef _Prepared = ({Track? track, Uri? cached});

/// Telegram media and bot state belong to a single room session. The Worker
/// exchanges only the source references, requests and playback state.
class RoomDelivery {
  RoomDelivery({
    required this.account,
    required this.telegram,
    required this.memberships,
    required this.settings,
    required this.session,
    required this.consent,
    required this.onChanged,
    required this.requestBot,
  }) : proxy = TelegramStreamProxy(
         telegram.request,
         readPart: telegram.readPlaybackPart,
         jobs: telegram.application?.jobs,
         releaseAudio: telegram.releaseAudio,
       );

  final RoomTelegramAccount account;
  final TelegramService telegram;
  final RoomMemberships memberships;
  final RoomBotSettings? settings;
  final String session;
  final RoomDeliveryConsent consent;
  final VoidCallback onChanged;
  final Future<void> Function(List<RoomJson>) requestBot;
  final TelegramStreamProxy proxy;

  final _prepared = <String, _Prepared>{};
  final _resolveAfter = <String, DateTime>{};
  final _accessAfter = <int, DateTime>{};
  final _invites = <int, String>{};
  final _resolvedBotChats = <int, int>{};
  final _proofs = <int, String>{};
  final _started = <int>{};
  final _history = <int, List<RoomJson>>{};
  final _historyAt = <int, DateTime>{};
  final _needed = <String, RoomBotIdentity>{};
  final _recipients = <String, int>{};
  final _sent = <(int, String)>{};
  final _sentAfter = <(int, String), DateTime>{};
  final _forwardAfter = <String, DateTime>{};
  final _expectedMedia = <String, String>{};
  final _forwardingBots = <int>{};
  final _botWaitStarted = <String, DateTime>{};
  final _pendingMedia = <String, RoomBotMedia>{};
  Future<void>? _working, _serving;
  DateTime _botAfter = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _telegramAfter = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _listenerAfter = DateTime.fromMillisecondsSinceEpoch(0);
  RoomSnapshot? _state;
  bool _closed = false, _connected = false;
  bool get _active => !_closed && _connected && account.currentSession;
  String _lastRequest = '';
  String? notice, botNotice, _prefetched;

  Future<TelegramRoomSource> shareSource(Track song, int expiresAt) async {
    final parts = song.id.split(':').map(int.tryParse).toList();
    if (parts.length != 2 ||
        parts.first == null ||
        parts.last == null ||
        parts.first! >= 0 ||
        parts.last! <= 0) {
      throw StateError('Choose a song from a Telegram channel.');
    }
    final source = TelegramRoomSource(chat: parts.first!, message: parts.last!);
    if (await account.direct(source) == null) {
      throw StateError('Open this song in its Telegram channel first.');
    }
    final access = await account.access(source.chat);
    var link = _invites[source.chat];
    if (link == null &&
        access.username == null &&
        access.mayInvite &&
        _active) {
      try {
        link = await account.invite(source.chat, expiresAt);
        if (link != null) {
          if (_closed) {
            await account.revoke(source.chat, link);
          } else {
            _invites[source.chat] = link;
          }
        }
      } on TdException {
        // A restricted or rate-limited invite can fall back to the bot.
      }
    }
    final canForward = await account
        .canForward(source)
        .catchError((Object _) => false);
    final botSettings = consent.bot && canForward ? settings : null;
    await botSettings?.load();
    return TelegramRoomSource(
      chat: source.chat,
      message: source.message,
      username: access.username,
      invite: link,
      bot: botSettings?.identity,
      cacheAllowed: canForward,
    );
  }

  void update(RoomSnapshot state, bool connected) {
    _state = state;
    _connected = connected;
    if (!_active) return;
    final now = DateTime.now();
    if (_working == null && !now.isBefore(_listenerAfter)) {
      _listenerAfter = now.add(const Duration(seconds: 2));
      _working = _prepare()
          .catchError((Object error) {
            _listenerAfter = DateTime.now().add(_telegramDelay(error));
          })
          .whenComplete(() => _working = null);
    }
    if (consent.bot &&
        _serving == null &&
        state.botRequests.isNotEmpty &&
        !now.isBefore(_botAfter)) {
      _botAfter = now.add(const Duration(seconds: 3));
      _serving = _serve()
          .catchError((Object error) {
            _botAfter = DateTime.now().add(_telegramDelay(error));
            botNotice = error is RoomBotException
                ? error.message
                : 'Telegram bot delivery is temporarily unavailable.';
            onChanged();
          })
          .whenComplete(() => _serving = null);
    }
  }

  Future<void> _prepare() async {
    final state = _state;
    final current = state?.current;
    if (state == null || current == null || !_active) return;
    final upcoming = state.songs
        .skip(state.songs.indexOf(current) + 1)
        .firstOrNull;
    final songs = [current, ?upcoming];
    final keys = songs.map((song) => song.id).toSet();
    _needed.removeWhere((key, _) => !keys.contains(key));
    for (final song in songs) {
      if (!_active || _state?.current?.id != current.id) return;
      await _resolve(song);
      if (song == current && _active) {
        onChanged();
        await _publishRequests();
      }
    }
    if (!_active || _state?.current?.id != current.id) return;
    await _publishRequests();
    if (upcoming != null && upcoming.id != _prefetched) {
      final next = _prepared[upcoming.id]?.track;
      if (next?.fileId case final id?) {
        _prefetched = upcoming.id;
        if (!proxy.isStreaming(id)) {
          unawaited(proxy.preload(next).catchError((Object _) {}));
        }
      }
    }
    onChanged();
  }

  Future<void> _resolve(RoomSong song) async {
    final source = song.telegram;
    final now = DateTime.now();
    if (source == null ||
        _prepared.containsKey(song.id) ||
        now.isBefore(_telegramAfter) ||
        now.isBefore(_resolveAfter[song.id] ?? now)) {
      return;
    }
    _resolveAfter[song.id] = now.add(const Duration(seconds: 5));
    try {
      var track = await account.direct(source);
      if (track == null &&
          consent.channels &&
          (source.username != null || source.invite != null) &&
          !now.isBefore(_accessAfter[source.chat] ?? _telegramAfter)) {
        _accessAfter[source.chat] = now.add(const Duration(minutes: 1));
        if (await memberships.join(
          account,
          source,
          session: session,
          active: () => _active,
        )) {
          track = await account.direct(source);
        }
      }
      if (!_active) return;
      if (track != null) {
        _prepared[song.id] = (track: track, cached: null);
        _needed.remove(song.id);
        return;
      }
      if (source.bot case final bot? when consent.bot && source.cacheAllowed) {
        final chat = _resolvedBotChats[bot.id] ?? await account.botChat(bot);
        if (chat != null) {
          _resolvedBotChats[bot.id] = chat;
          _proofs.putIfAbsent(bot.id, roomBotProof);
          _needed[song.id] = bot;
          _botWaitStarted.putIfAbsent(song.id, () => now);
          _history[bot.id] = await _botHistory(bot.id, chat);
          final caption = _caption(source, bot.id);
          for (final message in _history[bot.id]!) {
            final origin = message['forward_info']?['origin'];
            final originalPost = origin?['@type'] == 'messageOriginChannel' &&
                origin?['chat_id'] == source.chat &&
                origin?['message_id'] == source.message;
            if (message['sender_id']?['user_id'] != bot.id ||
                (!originalPost && message['content']?['caption']?['text'] != caption)) {
              continue;
            }
            final received = Track.fromMessage(message, 'Telegram bot');
            if (received != null) {
              _prepared[song.id] = (track: received, cached: null);
              _needed.remove(song.id);
              return;
            }
          }
        }
      }
      final botStart = _botWaitStarted[song.id];
      final allowCache =
          botStart == null ||
          now.difference(botStart) >= const Duration(seconds: 15);
      if (source.cacheAllowed &&
          allowCache &&
          await account.canForward(source)) {
        // Offline media is reused only after the listener's own Telegram
        // session confirms the original post and its sharing permissions.
        final cached = telegram.offline.availableUri(
          source.trackId,
          video: false,
        );
        if (cached != null && _active) {
          _prepared[song.id] = (track: null, cached: cached);
          _needed.remove(song.id);
          return;
        }
      }
      if (_state?.current?.id == song.id) {
        notice = _needed.containsKey(song.id)
            ? 'Waiting for the song from the Telegram bot…'
            : 'This Telegram song is unavailable to your account.';
      }
    } catch (error) {
      if (error is TdException && error.code == 429) {
        _telegramAfter = now.add(_telegramDelay(error));
      }
      if (_state?.current?.id == song.id) {
        notice = 'Telegram is temporarily unavailable. Retrying…';
      }
    }
  }

  Future<List<RoomJson>> _botHistory(int id, int chat) async {
    final now = DateTime.now();
    final cached = _history[id];
    final time = _historyAt[id];
    if (cached != null &&
        time != null &&
        now.difference(time) < const Duration(seconds: 4)) {
      return cached;
    }
    final next = await account.messages(chat);
    _historyAt[id] = now;
    return next;
  }

  Future<void> _publishRequests() async {
    final requests = [
      for (final request in _needed.entries)
        {'track': request.key, 'proof': _proofs[request.value.id]},
    ];
    if (!_active) return;
    final payload = jsonEncode(requests);
    if (payload != _lastRequest &&
        (requests.isNotEmpty || _lastRequest.isNotEmpty)) {
      await requestBot(requests);
      _lastRequest = payload;
    }
    for (final bot in _needed.values.toSet()) {
      if (!_active || _started.contains(bot.id)) continue;
      await account.startBot(bot, _resolvedBotChats[bot.id]!, _proofs[bot.id]!);
      _started.add(bot.id);
    }
  }

  Future<Uri?> uri(RoomSong song) async {
    final prepared = _prepared[song.id];
    if (!_active || prepared == null) return null;
    if (prepared.cached case final uri?) return uri;
    return proxy.uri(prepared.track!);
  }

  void retry(RoomSong song) {
    // A deleted post or expired local file can be resolved again through the
    // next permitted source. Avoid repeating the same open on every pulse.
    _prepared.remove(song.id);
    _resolveAfter[song.id] = DateTime.now().add(const Duration(seconds: 3));
  }

  Future<void> _serve() async {
    final botSettings = settings;
    if (botSettings == null || !_active) return;
    if (botSettings.api == null && !botSettings.busy) {
      await botSettings.verify();
    }
    final api = botSettings.api;
    final bot = botSettings.identity;
    final state = _state;
    if (!_active || state == null || bot == null || api == null) {
      _botAfter = DateTime.now().add(const Duration(seconds: 30));
      botNotice =
          botSettings.status ??
          'Configure a Telegram bot to deliver this song.';
      onChanged();
      return;
    }
    final songs = {
      for (final song in state.songs)
        if (song.telegram?.bot?.id == bot.id) song.id: song.telegram!,
    };
    final requests = state.botRequests
        .where((request) => songs.containsKey(request.track))
        .toList();
    if (requests.isEmpty) return;
    final needed = {
      for (final request in requests)
        songs[request.track]!.trackId: songs[request.track]!,
    };
    final wantedProofs = requests.map((request) => request.proof).toSet();
    final addressed = requests.every(
      (request) =>
          _recipients.containsKey(request.proof) &&
          _sent.contains((
            _recipients[request.proof]!,
            songs[request.track]!.trackId,
          )),
    );
    if (addressed) return;

    final List<RoomJson> updates;
    try {
      updates = await api.updates();
      if (botNotice != null) {
        botNotice = null;
        onChanged();
      }
    } on RoomBotException catch (error) {
      if (error.code == 401) botSettings.invalidate(api);
      rethrow;
    }
    for (final update in updates) {
      if (!_active) return;
      final message = update['message'] as RoomJson?;
      if (message?['chat']?['type'] == 'private') {
        final user = message?['from']?['id'];
        final text = message?['text'];
        if (text is String &&
            text.startsWith('/start ') &&
            user is int &&
            message?['chat']?['id'] == user) {
          final proof = text.substring(7).trim();
          if (wantedProofs.contains(proof)) {
            _recipients.putIfAbsent(proof, () => user);
          }
        }
        if (user == account.id && message?['forward_origin'] != null) {
          final origin = message!['forward_origin'];
          final post = origin['message_id'];
          final media = _botMedia(message);
          if (media != null) {
            // TDLib stores ordinary server message IDs in the high bits.
            final channelKey = origin['type'] == 'channel' && post is int
                ? "${origin['chat']?['id']}:${post << 20}"
                : null;
            final unique =
                message['audio']?['file_unique_id'] ??
                message['document']?['file_unique_id'];
            final matches = {
              if (channelKey != null && needed.containsKey(channelKey))
                channelKey,
              if (unique is String && unique.isNotEmpty)
                for (final entry in _expectedMedia.entries)
                  if (entry.value == unique && needed.containsKey(entry.key))
                    entry.key,
            };
            for (final key in matches) {
              _pendingMedia[key] = media;
              await botSettings.remember(key, media, api);
            }
          }
        }
      }
      api.acknowledge(update);
    }

    int? botChat;
    final now = DateTime.now();
    final eligible = <String, bool>{};
    for (final request in requests) {
      if (!_active || !identical(botSettings.api, api)) return;
      final recipient = _recipients[request.proof];
      final source = songs[request.track]!;
      if (recipient == null) continue;
      final key = source.trackId;
      final sent = (recipient, key);
      if (_sent.contains(sent) ||
          now.isBefore(_sentAfter[sent] ?? _telegramAfter) ||
          !_requested(request)) {
        continue;
      }
      if (!(eligible[key] ??= await account.canForward(source))) continue;
      final media = _pendingMedia[key] ?? botSettings.media(key);
      if (media == null) {
        if (!now.isBefore(_forwardAfter[key] ?? _telegramAfter)) {
          botChat ??= await account.botChat(bot);
          if (botChat != null && _active && _requested(request)) {
            if (!_forwardingBots.contains(bot.id)) {
              await account.startBot(bot, botChat, 'auralis_room_delivery');
              _forwardingBots.add(bot.id);
              if (!_active || !_requested(request)) return;
            }
            _forwardAfter[key] = now.add(const Duration(seconds: 45));
            final original = await account.track(source);
            if (original?.remoteFileUniqueId case final unique?) {
              _expectedMedia[key] = unique;
            }
            if (_active && _requested(request)) {
              await account.forward(source, botChat);
            }
          }
        }
        continue;
      }
      if (!_active || !_requested(request)) {
        continue;
      }
      try {
        await api.deliver(recipient, media, _caption(source, bot.id));
        _sent.add(sent);
      } on RoomBotException catch (error) {
        _sentAfter[sent] = now.add(const Duration(seconds: 30));
        if (error.code == 400) {
          _pendingMedia.remove(key);
          await botSettings.forget(key, api);
        } else if (error.code == 429 || error.code == 409) {
          rethrow;
        } else if (error.code == 401) {
          botSettings.invalidate(api);
          rethrow;
        }
      }
    }
  }

  bool _requested(RoomBotRequest request) =>
      _state?.botRequests.contains(request) == true &&
      _state?.members.any(
            (member) => member.id == request.memberId && member.connected,
          ) ==
          true;

  Future<void> close() async {
    _closed = true;
    await proxy.close().catchError((Object _) {});
    await _working;
    await _serving;
    await Future.wait([
      for (final invite in _invites.entries)
        account.revoke(invite.key, invite.value).catchError((Object _) {}),
    ]);
  }
}

String _caption(TelegramRoomSource source, int bot) =>
    'Auralis ${sha256.convert(utf8.encode('$bot:${source.trackId}')).toString().substring(0, 24)}';

RoomBotMedia? _botMedia(RoomJson message) {
  final audio = message['audio']?['file_id'];
  final document = message['document']?['file_id'];
  if (audio is String) return (method: 'sendAudio', fileId: audio);
  if (document is String) return (method: 'sendDocument', fileId: document);
  return null;
}

Duration _telegramDelay(Object error) {
  if (error is TdException && error.code == 429) {
    final seconds = RegExp(
      r'(?:retry after|FLOOD_WAIT_)\s*(\d+)',
      caseSensitive: false,
    ).firstMatch(error.message)?.group(1);
    return Duration(seconds: max(10, int.tryParse(seconds ?? '') ?? 30));
  }
  if (error is RoomBotException && error.code == 409) {
    return const Duration(seconds: 60);
  }
  return const Duration(seconds: 8);
}
