import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../storage.dart';
import 'room_protocol.dart';
import 'room_telegram.dart';

typedef RoomBotMedia = ({String method, String fileId});

String roomBotProof() {
  final random = Random.secure();
  return base64UrlEncode(List.generate(24, (_) => random.nextInt(256)));
}

class RoomBotException implements Exception {
  const RoomBotException(this.code);
  final int code;
  String get message => switch (code) {
    401 || 404 => 'Telegram rejected this bot token.',
    403 => 'Allow the bot in Telegram first, then try again.',
    409 =>
      'This bot is already receiving updates elsewhere. Use a dedicated bot.',
    429 => 'Telegram is limiting bot requests. Try again shortly.',
    _ => 'Could not reach the Telegram bot. Try again.',
  };
}

/// Uses the Bot API directly. The token stays in the device vault and is used
/// only on HTTPS requests to Telegram, with redirects disabled.
class RoomBotApi {
  RoomBotApi(this._token, {HttpClient? client})
    : _client =
          client ??
          (HttpClient()..connectionTimeout = const Duration(seconds: 8));
  final String _token;
  final HttpClient _client;
  DateTime? _retryAt;
  int? _offset;

  Future<dynamic> call(String method, [RoomJson input = const {}]) =>
      _send(method, utf8.encode(jsonEncode(input)), ContentType.json);

  Future<dynamic> _send(
    String method,
    List<int> bytes,
    ContentType contentType,
  ) async {
    if (_retryAt case final time? when DateTime.now().isBefore(time)) {
      throw const RoomBotException(429);
    }
    try {
      final request = await _client
          .postUrl(Uri.https('api.telegram.org', '/bot$_token/$method'))
          .timeout(const Duration(seconds: 10));
      request.followRedirects = false;
      request.headers.contentType = contentType;
      request.contentLength = bytes.length;
      request.add(bytes);
      final response = await request.close().timeout(
        const Duration(seconds: 12),
      );
      final body = await _read(response, 2 * 1024 * 1024);
      final payload = jsonDecode(utf8.decode(body)) as RoomJson;
      if (payload['ok'] != true) {
        final code = payload['error_code'] as int? ?? response.statusCode;
        if (code == 429) {
          final delay = payload['parameters']?['retry_after'] as int? ?? 10;
          _retryAt = DateTime.now().add(Duration(seconds: max(1, delay)));
        }
        throw RoomBotException(code);
      }
      return payload['result'];
    } on RoomBotException {
      rethrow;
    } catch (_) {
      // Transport exceptions may include the URL, which contains the token.
      throw const RoomBotException(0);
    }
  }

  Future<Uint8List> _read(HttpClientResponse response, int maxBytes) async {
    final body = BytesBuilder(copy: false);
    await for (final bytes in response.timeout(const Duration(seconds: 8))) {
      if (body.length + bytes.length > maxBytes) {
        throw const RoomBotException(0);
      }
      body.add(bytes);
    }
    return body.takeBytes();
  }

  Future<RoomBotIdentity> identity() async {
    final result = await call('getMe') as RoomJson;
    final id = result['id'];
    final username = result['username'];
    if (id is! int || username is! String || result['is_bot'] != true) {
      throw const RoomBotException(401);
    }
    return (id: id, username: username);
  }

  Future<Uint8List?> photo(int id) async {
    try {
      final result = await call('getUserProfilePhotos', {
        'user_id': id,
        'limit': 1,
      });
      final photos = result['photos'] as List?;
      if (photos == null || photos.isEmpty) return null;
      final data = await call('getFile', {
        'file_id': photos.first.first['file_id'],
      });
      final path = data['file_path'];
      if (path is! String ||
          !RegExp(r'^photos/[A-Za-z0-9_.-]+$').hasMatch(path)) {
        return null;
      }
      final request = await _client
          .getUrl(Uri.https('api.telegram.org', '/file/bot$_token/$path'))
          .timeout(const Duration(seconds: 8));
      request.followRedirects = false;
      final response = await request.close().timeout(
        const Duration(seconds: 8),
      );
      if (response.statusCode != 200) {
        await response.drain<void>();
        return null;
      }
      return await _read(response, 512 * 1024);
    } catch (_) {
      return null;
    }
  }

  Future<List<RoomJson>> updates() async => (await call('getUpdates', {
    'allowed_updates': ['message'],
    'timeout': 0,
    'limit': 50,
    'offset': ?_offset,
  }) as List).cast<RoomJson>();

  void acknowledge(RoomJson update) {
    final id = update['update_id'] as int;
    if (_offset == null || id >= _offset!) _offset = id + 1;
  }

  Future<void> deliver(
    int recipient,
    RoomBotMedia media,
    String caption,
  ) async {
    await call(media.method, {
      'chat_id': recipient,
      (media.method == 'sendAudio' ? 'audio' : 'document'): media.fileId,
      'caption': caption,
      'disable_notification': true,
    });
  }

  Future<void> testAudio(int recipient) async {
    final boundary = 'Auralis${roomBotProof()}';
    final file = _testTone();
    final body = BytesBuilder(copy: false)
      ..add(
        utf8.encode(
          '--$boundary\r\nContent-Disposition: form-data; name="chat_id"\r\n\r\n$recipient\r\n'
          '--$boundary\r\nContent-Disposition: form-data; name="document"; filename="Auralis-test.wav"\r\n'
          'Content-Type: audio/wav\r\n\r\n',
        ),
      )
      ..add(file)
      ..add(utf8.encode('\r\n--$boundary--\r\n'));
    await _send(
      'sendDocument',
      body.takeBytes(),
      ContentType('multipart', 'form-data', parameters: {'boundary': boundary}),
    );
  }

  void close() => _client.close(force: true);
}

Uint8List _testTone() {
  const rate = 16000;
  const samples = rate ~/ 2;
  final data = ByteData(44 + samples * 2);
  final bytes = data.buffer.asUint8List();
  bytes.setAll(0, ascii.encode('RIFF'));
  data.setUint32(4, bytes.length - 8, Endian.little);
  bytes.setAll(8, ascii.encode('WAVEfmt '));
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, rate, Endian.little);
  data.setUint32(28, rate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  bytes.setAll(36, ascii.encode('data'));
  data.setUint32(40, samples * 2, Endian.little);
  for (var i = 0; i < samples; i++) {
    final gain = min(1.0, min(i, samples - i) / 300);
    data.setInt16(
      44 + i * 2,
      (sin(i * 440 * 2 * pi / rate) * gain * 4500).round(),
      Endian.little,
    );
  }
  return bytes;
}

class RoomBotSettings extends ChangeNotifier {
  RoomBotSettings(this._vault, {RoomBotApi Function(String)? connect})
    : _connect = connect ?? RoomBotApi.new;
  final SecretVault _vault;
  final RoomBotApi Function(String) _connect;
  String? _token;
  RoomBotApi? _api;
  RoomBotIdentity? identity;
  Uint8List? photo;
  String? status;
  bool busy = false, verified = false, _disposed = false;
  bool get configured => _token != null;
  RoomBotApi? get api => verified ? _api : null;
  RoomDeliveryConsent _consent = noRoomDeliveryConsent;
  RoomDeliveryConsent get consent => _consent;
  bool get deliveryAllowed => _consent.channels && _consent.bot;
  final _media = <String, RoomBotMedia>{};
  Future<void>? _loading;
  Future<void> _saving = Future.value();
  bool _vaultUnavailable = false;

  Future<void> load() => _loading ??= _load();
  Future<void> _load() async {
    try {
      final data = await _vault.read();
      if (_disposed) return;
      _consent = (
        channels: data['allowTemporaryChannels'] == true,
        bot: data['allowBotDelivery'] == true,
      );
      final token = data['token'];
      if (token is! String || !_validToken(token)) {
        _notify();
        return;
      }
      _token = token;
      final id = data['id'];
      final username = data['username'];
      if (id is int && username is String) {
        identity = (id: id, username: username);
      }
      for (final entry in (data['media'] as Map? ?? {}).entries) {
        final value = entry.value;
        if (entry.key is String &&
            value is RoomJson &&
            (value['method'] == 'sendAudio' ||
                value['method'] == 'sendDocument') &&
            value['fileId'] is String) {
          _media[entry.key as String] = (
            method: value['method'] as String,
            fileId: value['fileId'] as String,
          );
        }
      }
      _notify();
    } catch (_) {
      _vaultUnavailable = true;
      status = 'Could not unlock the Telegram bot credentials.';
      _notify();
    }
  }

  static bool _validToken(String value) =>
      RegExp(r'^[0-9]{5,16}:[A-Za-z0-9_-]{25,100}$').hasMatch(value);

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _run(
    Future<void> Function() task, {
    bool editing = false,
  }) async {
    if (busy || _disposed) return;
    busy = true;
    status = null;
    _notify();
    try {
      await load();
      await task();
    } on RoomBotException catch (error) {
      status = error.message;
      if (error.code == 401 && !editing) verified = false;
    } on StateError catch (error) {
      status = error.message;
    } catch (_) {
      status = 'The Telegram bot operation could not be completed.';
    } finally {
      busy = false;
      _notify();
    }
  }

  Future<void> verify() => _run(() async {
    final token = _token;
    if (token != null) await _verify(token);
  });

  Future<void> setConsent({bool? channels, bool? bot}) => _run(() async {
    if (_vaultUnavailable) {
      throw StateError('Could not unlock the saved room delivery settings.');
    }
    final next = (
      channels: channels ?? _consent.channels,
      bot: bot ?? _consent.bot,
    );
    if (next == _consent) return;
    await _persist(_token, identity, Map.of(_media), consent: next);
    _consent = next;
  });

  Future<void> configure(String value) => _run(() async {
    final token = value.trim();
    if (!_validToken(token)) throw const RoomBotException(401);
    await _verify(token);
  }, editing: true);

  Future<void> _verify(String token) async {
    final same = _token == token;
    final before = _api;
    final next = same && before != null ? before : _connect(token);
    try {
      final bot = await next.identity();
      if (_disposed) return;
      if (!same || identity != bot) {
        await _persist(token, bot, {});
        _vaultUnavailable = false;
        _media.clear();
        photo = null;
      }
      if (!identical(before, next)) before?.close();
      _api = next;
      _token = token;
      identity = bot;
      verified = true;
      status = 'Connected to @${bot.username}.';
      _notify();
      photo = await next.photo(bot.id);
    } finally {
      if (!identical(_api, next)) next.close();
    }
  }

  Future<void> remove() => _run(() async {
    await _persist(null, null, {});
    _api?.close();
    _api = null;
    _token = null;
    _media.clear();
    identity = null;
    photo = null;
    verified = false;
    status = 'Bot removed.';
  });

  Future<void> testDelivery(
    Future<RoomTelegramAccount> Function() connect,
  ) => _run(() async {
    final token = _token;
    if (token == null) throw StateError('Add a Telegram bot first.');
    if (!verified) await _verify(token);
    final account = await connect();
    final bot = identity!;
    final chat = await account.botChat(bot);
    if (chat == null) throw StateError('Telegram could not open the bot chat.');
    await account.startBot(bot, chat, 'auralis_test');
    // The Bot API may observe a new private chat a moment after TDLib sends /start.
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        await _api!.testAudio(account.id);
        status = 'Test audio sent to your Telegram chat with @${bot.username}.';
        return;
      } on RoomBotException catch (error) {
        if (!{400, 403}.contains(error.code) || attempt == 2) rethrow;
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
  });

  RoomBotMedia? media(String key) => _media[key];

  Future<void> remember(String key, RoomBotMedia media, RoomBotApi api) async {
    final token = _token;
    final bot = identity;
    if (!identical(_api, api) || token == null || bot == null || busy) return;
    _media.remove(key);
    _media[key] = media;
    if (_media.length > 120) _media.remove(_media.keys.first);
    await _persist(token, bot, Map.of(_media));
  }

  Future<void> forget(String key, RoomBotApi api) async {
    final token = _token;
    final bot = identity;
    if (!identical(_api, api) || token == null || bot == null || busy) return;
    _media.remove(key);
    await _persist(token, bot, Map.of(_media));
  }

  void invalidate(RoomBotApi api) {
    if (!identical(_api, api)) return;
    verified = false;
    status = 'Telegram rejected the saved bot token.';
    _notify();
  }

  Future<void> _persist(
    String? token,
    RoomBotIdentity? bot,
    Map<String, RoomBotMedia> media, {
    RoomDeliveryConsent? consent,
  }) {
    final permissions = consent ?? _consent;
    final next = _saving.then(
      (_) => _vault.write({
        if (permissions.channels) 'allowTemporaryChannels': true,
        if (permissions.bot) 'allowBotDelivery': true,
        if (token != null) ...{
          'token': token,
          if (bot != null) 'id': bot.id,
          if (bot != null) 'username': bot.username,
          'media': media.map<String, RoomJson>(
            (key, value) =>
                MapEntry(key, {'method': value.method, 'fileId': value.fileId}),
          ),
        },
      }),
    );
    _saving = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  @override
  void dispose() {
    _disposed = true;
    _api?.close();
    super.dispose();
  }
}
