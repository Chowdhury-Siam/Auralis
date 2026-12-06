import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:auralis/data_backup.dart';
import 'package:auralis/deepl_api.dart';
import 'package:auralis/listen_together.dart';
import 'package:auralis/models.dart';
import 'package:auralis/player.dart';
import 'package:auralis/sync/controller.dart';
import 'package:auralis/sync/document.dart';
import 'package:auralis/sync/deployment.dart';
import 'package:auralis/sync/deployment_view.dart';
import 'package:auralis/sync/settings_view.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/video_playback_data.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';
import 'updater_test.dart' show Headers, Response;

class AccountVault extends MemoryVault {
  @override
  Future<Map<String, dynamic>> read() async => detached(data);
  @override
  Future<void> write(Map<String, dynamic> value) async {
    data = detached(value);
  }
}

class AccountSettings extends MemorySettings {
  int writes = 0;
  int? failAt;
  @override
  Future<void> save() async {
    captureSync?.call(toJson());
    if (++writes == failAt) throw const FileSystemException('injected failure');
    onSaved?.call();
  }
}

class AccountHeaders extends Headers {
  ContentType? _type;
  @override
  ContentType? get contentType => _type;
  @override
  set contentType(ContentType? value) => _type = value;
}

class AccountRequest extends Fake implements HttpClientRequest {
  AccountRequest(this.method, this.uri, this.reply);
  @override
  final String method;
  @override
  final Uri uri;
  final FutureOr<Response> Function(AccountRequest) reply;
  final bytes = <int>[];
  @override
  final headers = AccountHeaders();
  @override
  bool followRedirects = true;
  @override
  void add(List<int> data) => bytes.addAll(data);
  @override
  Future<HttpClientResponse> close() async => reply(this);
}

class AccountClient extends Fake implements HttpClient {
  AccountClient({this.openLive});
  final Future<HttpClientRequest> Function()? openLive;
  bool owner = false, ownerCreated = true;
  bool supportsCredentialSync = true;
  bool closed = false;
  Map<String, dynamic>? deployment;
  String? workerSubdomain;
  String? workerDomain;
  final credentialKeys = <String, String>{};
  Response Function(AccountRequest, Map<String, dynamic>)? syncReply;
  FutureOr<Response> Function(AccountRequest, Map<String, dynamic>)? roomReply;
  @override
  Duration? connectionTimeout;
  final requests = <AccountRequest>[];
  @override
  Future<HttpClientRequest> openUrl(String method, Uri uri) async {
    final r = AccountRequest(method, uri, _reply);
    requests.add(r);
    if (uri.path == '/v1/live') {
      if (openLive case final open?) return open();
      throw const SocketException('Live transport is offline in account tests');
    }
    return r;
  }

  @override
  Future<HttpClientRequest> postUrl(Uri uri) => openUrl('POST', uri);
  FutureOr<Response> _reply(AccountRequest r) {
    Response response(Map<String, dynamic> v, [int code = 200]) =>
        Response(utf8.encode(jsonEncode(v)), statusCode: code);
    final data = r.bytes.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(utf8.decode(r.bytes)) as Map<String, dynamic>;
    if (r.uri.path.startsWith('/v1/listen') && roomReply != null) {
      return roomReply!(r, data);
    }
    if (r.uri.host == 'api.cloudflare.com' &&
        r.uri.path.endsWith('/workers/subdomain') &&
        workerSubdomain != null) {
      return response({
        'success': true,
        'result': {'subdomain': workerSubdomain},
      });
    }
    if (r.uri.host == 'api.cloudflare.com' &&
        r.uri.path.endsWith('/workers/domains')) {
      return response({
        'success': true,
        'result': [
          if (workerDomain != null)
            {'hostname': workerDomain, 'service': 'sync', 'enabled': true},
        ],
      });
    }
    if (r.uri.path == '/health') {
      return response({
        'service': 'auralis-sync',
        'configured': true,
        'accounts': true,
        'ownerCreated': ownerCreated,
        'version': currentSyncWorkerVersion,
      });
    }
    if ([
      '/v1/auth/login',
      '/v1/auth/register',
      '/v1/auth/recover',
    ].contains(r.uri.path)) {
      if ((data['password'] ?? data['newPassword']) != 'test-password') {
        return response({'error': 'Invalid username or password'}, 401);
      }
      final name = data['username'] as String;
      return response({
        'user': {
          'id': (name == 'alice' ? 'a' : 'b') * 32,
          'username': name,
          'admin': owner && name == 'alice',
        },
        'token': r.uri.path.endsWith('recover')
            ? '$name-recovered-session'
            : '$name-session',
        'expires': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 86400,
        if (!r.uri.path.endsWith('login')) 'recoveryCode': 'c' * 64,
      });
    }
    if (r.uri.path == '/v1/account') {
      final name = (r.headers.value('authorization') ?? '')
          .replaceFirst('Bearer ', '')
          .split('-')
          .first;
      return response({
        'user': {'id': (name == 'alice' ? 'a' : 'b') * 32, 'username': name},
      });
    }
    if (r.uri.path == '/v1/account/deployment') {
      if (!(r.headers.value('authorization') ?? '').startsWith(
        'Bearer alice-',
      )) {
        return response({'error': 'Owner required'}, 403);
      }
      if (r.method == 'PUT') deployment = detached(data);
      return response({
        'deployment': deployment,
        'version': currentSyncWorkerVersion,
      });
    }
    if (r.uri.path == '/v1/account/sync-key') {
      if (!supportsCredentialSync) return response({'error': 'Not found'}, 404);
      final authorization = r.headers.value('authorization')!;
      final code = credentialKeys.putIfAbsent(
        authorization,
        () => data['code'] as String,
      );
      return response({'status': 'ready', 'code': code});
    }
    if (r.uri.path == '/v1/auth/logout') return response({'ok': true});
    if (r.uri.path == '/v1/sync') {
      if (syncReply case final reply?) return reply(r, data);
      return response({
        'cursor': 0,
        'more': false,
        'records': <String, dynamic>{},
      });
    }
    return response({'error': 'Not found'}, 404);
  }

  @override
  void close({bool force = false}) => closed = true;
}

class LoopbackHttpOverrides extends HttpOverrides {}

class SyncPlaybackAudio extends FakeAudio {
  void advance(Duration amount) {
    position += amount;
    notifyListeners();
  }
}

void main() {
  test('online devices receive play starts, listening progress and qualified plays automatically', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final liveClient = LoopbackHttpOverrides().createHttpClient(null);
    final liveUri = Uri.http('127.0.0.1:${server.port}', '/v1/live');
    final peers = <WebSocket>[];
    final live = Completer<void>();
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      peers.add(socket);
      socket.listen((_) {}, onDone: () => peers.remove(socket));
      if (peers.length == 2 && !live.isCompleted) live.complete();
    });

    final cloud = SyncDocument({});
    var revision = 0;
    final client = AccountClient(openLive: () => liveClient.getUrl(liveUri))
      ..syncReply = (request, data) {
        final previous = jsonEncode(cloud.records);
        cloud.merge(data['ops'] as Map<String, dynamic>);
        if (jsonEncode(cloud.records) != previous) {
          revision++;
          for (final peer in peers) {
            peer.add('changed');
          }
        }
        return Response(
          utf8.encode(
            jsonEncode({
              'cursor': revision,
              'more': false,
              'records': data['cursor'] == revision ? {} : cloud.records,
            }),
          ),
        );
      };
    try {
      await HttpOverrides.runZoned(() async {
        final sender = AccountSettings(), receiver = AccountSettings();
        void Function()? received;
        var paused = false;
        final a = SyncController(
          sender,
          AccountVault(),
          onApplied: () {},
          paused: () => paused,
        );
        final b = SyncController(
          receiver,
          AccountVault(),
          onApplied: () => received?.call(),
          paused: () => paused,
        );
        final audio = SyncPlaybackAudio()
          ..duration = const Duration(seconds: 16);
        var elapsed = Duration.zero;
        final player = PlayerController(
          audio,
          TelegramStreamProxy((_) async => {}),
          sender,
          elapsed: () => elapsed,
        );
        const track = Track(
          id: '-100:20',
          title: 'Test song',
          artist: 'Test artist',
          source: 'Music',
          fileId: 1,
          size: 100,
          duration: Duration(seconds: 16),
        );

        Future<void> expectRemote(
          bool Function() check,
          Future<void> Function() action,
        ) async {
          final delivered = Completer<void>();
          received = () {
            if (!delivered.isCompleted && check()) delivered.complete();
          };
          try {
            await action();
            received?.call();
            await delivered.future.timeout(
              const Duration(seconds: 4),
              onTimeout: () => throw StateError(
                'Sender: ${sender.recentIds}, ${sender.listening.milliseconds} ms, ${sender.listening.plays} plays (${a.error}); receiver: ${receiver.recentIds}, ${receiver.listening.milliseconds} ms, ${receiver.listening.plays} plays (${b.error})',
              ),
            );
          } finally {
            received = null;
          }
        }

        Future<void> playFor(int seconds) async {
          final amount = Duration(seconds: seconds);
          elapsed += amount;
          audio.advance(amount);
        }

        try {
          for (final sync in [a, b]) {
            await sync.signIn('https://sync.example', 'alice', 'test-password');
          }
          await live.future.timeout(
            const Duration(seconds: 4),
            onTimeout: () => throw StateError(
              'Connected sockets: ${peers.length}; requests: ${client.requests.map((r) => r.uri.path).toList()}',
            ),
          );
          await expectRemote(
            () => receiver.recentIds.firstOrNull == track.id,
            () => player.play(track),
          );
          await expectRemote(
            () => receiver.listening.milliseconds == 1000,
            () => playFor(1),
          );
          expect(receiver.listening.plays, 0);
          await expectRemote(
            () => receiver.listening.milliseconds == 6000,
            () => playFor(5),
          );
          await expectRemote(
            () => receiver.listening.plays == 1,
            () => playFor(2),
          );
          expect(receiver.listening.milliseconds, 8000);
        } finally {
          paused = true;
          await player.shutdown();
          await a.close();
          await b.close();
        }
      }, createHttpClient: (_) => client);
    } finally {
      liveClient.close(force: true);
      for (final peer in peers.toList()) {
        unawaited(peer.close());
      }
      await server.close(force: true);
    }
  });

  test(
    'cloud merge and sync preserve both devices’ edits across pages',
    () async {
      final cloud = SyncDocument({});
      final revisions = <String, int>{};
      var revision = 0;
      var paginated = false,
          unavailable = false,
          watchingSupported = false,
          portableSupported = false;
      final client = AccountClient()
        ..syncReply = (request, data) {
          expect(
            request.headers.value('authorization'),
            'Bearer alice-session',
          );
          if (unavailable) {
            return Response(
              utf8.encode('<html>Unavailable</html>'),
              statusCode: 503,
            );
          }
          final ops = data['ops'] as Map<String, dynamic>;
          if (!watchingSupported) {
            expect(ops.keys.any(SyncDocument.isWatchingRecord), isFalse);
          }
          expect(ops.length, lessThanOrEqualTo(100));
          for (final entry in ops.entries) {
            final before = jsonEncode(cloud.records[entry.key]);
            cloud.merge({entry.key: entry.value});
            if (jsonEncode(cloud.records[entry.key]) != before) {
              revisions[entry.key] = ++revision;
            }
          }
          final changed =
              revisions.entries
                  .where((entry) => entry.value > (data['cursor'] as int))
                  .toList()
                ..sort((a, b) => a.value.compareTo(b.value));
          final page = changed.take(200).toList();
          final cursor = page.isEmpty ? revision : page.last.value;
          paginated |= cursor < revision;
          return Response(
            utf8.encode(
              jsonEncode({
                'cursor': cursor,
                if (portableSupported) 'portableV1': true,
                'more': cursor < revision,
                if (watchingSupported) VideoWatchingStats.key: true,
                'records': {
                  for (final entry in page) entry.key: cloud.records[entry.key],
                },
              }),
            ),
          );
        };
      await HttpOverrides.runZoned(() async {
        final desktop = AccountSettings()..favoriteIds = {'desktop-favorite'};
        final phone = AccountSettings()
          ..playlists = {
            'Phone mix': ['song-0'],
          };
        final local = VideoSource.file(
          Uri.file('/movies/private.mp4'),
          'Private local file',
        );
        const video = VideoSource.telegram(
          Track(
            id: '-100123:19',
            title: 'Episode 19',
            artist: '',
            source: 'TV',
          ),
        );
        desktop.videoPlayback.recordWatching(
          local,
          const Duration(seconds: 30),
          newPlay: true,
        );
        phone.videoPlayback.recordWatching(
          video,
          const Duration(seconds: 45),
          newPlay: true,
        );
        Track song(int i) => Track(
          id: 'song-$i',
          title: 'Song $i',
          artist: 'Artist',
          source: 'Channel',
        );
        final desktopDay = DateTime(2026, 10, 20, 12);
        final phoneDay = DateTime(2026, 10, 21, 12);
        for (var i = 0; i < 205; i++) {
          desktop.listening.record(song(i), 1000, 1, desktopDay);
        }
        // Independent histories can overlap by song without overlapping by day.
        phone.listening.record(song(0), 2500, 1, phoneDay);
        var paused = true;
        SyncController device(AccountSettings settings) => SyncController(
          settings,
          AccountVault(),
          onApplied: () {},
          paused: () => paused,
        );
        final a = device(desktop), b = device(phone);
        try {
          for (final sync in [a, b]) {
            await sync.signIn('https://sync.example', 'alice', 'test-password');
          }
          paused = false;
          await a.flush();
          await b.flush();
          expect(paginated, isTrue);
          expect(b.error, isNull);
          expect(phone.favoriteIds, {'desktop-favorite'});
          expect(phone.listening.tracks, hasLength(205));
          expect(phone.listening.days['2026-10-20']!.milliseconds, 205000);
          expect(phone.listening.days['2026-10-21']!.milliseconds, 2500);
          expect(desktop.videoPlayback.watchTime, const Duration(seconds: 30));
          expect(phone.videoPlayback.watchTime, const Duration(seconds: 45));
          expect(
            a.document.dirty.where(SyncDocument.isWatchingRecord),
            hasLength(1),
          );
          expect(
            b.document.dirty.where(SyncDocument.isWatchingRecord),
            hasLength(1),
          );
          watchingSupported = true;
          await a.flush();
          await b.flush();
          await a.flush();
          for (final device in [desktop, phone]) {
            expect(device.videoPlayback.watchTime, const Duration(seconds: 75));
            expect(device.videoPlayback.videoPlays, 2);
          }
          expect(
            jsonEncode(cloud.records),
            isNot(contains('/movies/private.mp4')),
          );
          expect(
            jsonEncode(cloud.records),
            isNot(contains('Private local file')),
          );

          phone.favoriteIds.remove('desktop-favorite');
          phone.favoriteIds.add('phone-favorite');
          await phone.save();
          unavailable = true;
          await b.flush();
          expect(b.error, contains('database is unavailable (HTTP 503)'));
          expect(phone.favoriteIds, {'phone-favorite'});
          expect(b.document.dirty, isNotEmpty);
          unavailable = false;
          await b.flush();
          expect(b.error, isNull);
          await a.flush();
          expect(a.error, isNull);
          expect(desktop.favoriteIds, {'phone-favorite'});
          expect(desktop.playlists, phone.playlists);
          expect(desktop.listening.toJson(), phone.listening.toJson());
          expect(a.document.dirty, isEmpty);
          expect(b.document.dirty, isEmpty);
          portableSupported = true;
          desktop.navigationRadius = 18;
          await desktop.save();
          await a.flush();
          await b.flush();
          expect(phone.navigationRadius, 18);
          final total = desktop.listening.milliseconds;
          final plays = desktop.listening.plays;
          desktop.favoriteIds.add('desktop-pending');
          desktop.playlists['Desktop mix'] = ['song-1'];
          desktop.playlists['Phone mix']!.add('song-2');
          desktop.listening.record(song(0), 9000, 1, desktopDay);
          await desktop.save();
          phone.favoriteIds.add('phone-pending');
          phone.playlists['Phone mix']!.add('song-3');
          phone.listening.record(song(0), 4000, 1, phoneDay);
          await phone.save();
          await b.uploadLocalChanges();

          final beforeMerge = client.requests.length;
          await a.restoreCloudCopy();
          expect(a.status, 'Cloud data merged with this device.');
          final requests = client.requests.skip(beforeMerge);
          expect(requests, isNotEmpty);
          for (final request in requests) {
            expect(request.uri.path, '/v1/sync');
            expect(jsonDecode(utf8.decode(request.bytes))['ops'], isEmpty);
          }
          expect(desktop.favoriteIds, {
            'phone-favorite',
            'desktop-pending',
            'phone-pending',
          });
          expect(desktop.playlists['Desktop mix'], ['song-1']);
          expect(
            desktop.playlists['Phone mix'],
            unorderedEquals(['song-0', 'song-2', 'song-3']),
          );
          expect(desktop.listening.milliseconds, total + 13000);
          expect(desktop.listening.plays, plays + 2);
          expect(a.document.dirty, isNotEmpty);

          final merged = desktop.toJson();
          await a.restoreCloudCopy();
          expect(desktop.toJson(), merged);
          await a.uploadLocalChanges();
          await b.uploadLocalChanges();
          expect(phone.toJson(), merged);
          expect(a.document.dirty, isEmpty);
          expect(b.document.dirty, isEmpty);

          final backup = DataBackup.create(desktop, phoneDay);
          expect(DataBackup.parse(backup.encode()).snapshot, merged);
        } finally {
          paused = true;
          await a.close();
          await b.close();
        }
      }, createHttpClient: (_) => client);
    },
  );

  final deploymentValues = SyncDeploymentConfig(
    worker: 'auralis-sync',
    account: 'a' * 32,
    cloudflareToken: 'cloudflare-token',
    database: 'libsql://music.aws-ap-south-1.turso.io',
    databaseToken: 'database-token',
    key: 'd' * 64,
    automatic: false,
  ).toJson();

  test(
    'two signed-in devices automatically share and delete ten encrypted DeepL keys',
    () async {
      final cloud = SyncDocument({'device': 'c' * 32});
      final revisions = <String, int>{};
      var revision = 0;
      final client = AccountClient()
        ..supportsCredentialSync = false
        ..syncReply = (_, request) {
          final ops = request['ops'] as Map<String, dynamic>;
          for (final entry in ops.entries) {
            final before = jsonEncode(cloud.records[entry.key]);
            cloud.merge({entry.key: entry.value});
            if (before != jsonEncode(cloud.records[entry.key])) {
              revisions[entry.key] = ++revision;
            }
          }
          return Response(
            utf8.encode(
              jsonEncode({
                'cursor': revision,
                'more': false,
                'portableV1': true,
                'records': {
                  for (final entry in revisions.entries)
                    if (entry.value > (request['cursor'] as int))
                      entry.key: cloud.records[entry.key],
                },
              }),
            ),
          );
        };
      final keyVault = AccountVault()
        ..data = {
          'selected': 'label-0',
          'keys': [
            for (var n = 0; n < 10; n++)
              {
                'id': 'label-$n',
                'label': 'DeepL key $n',
                'secret': 'local-test-api-key-$n:fx',
                'deviceCharacters': n + 10,
                'counts': {'requests': n + 1},
              },
          ],
        };
      final aKeys = DeepLApi(keyVault), bKeys = DeepLApi(AccountVault());
      await HttpOverrides.runZoned(() async {
        var paused = true;
        SyncController device(DeepLApi api) => SyncController(
          AccountSettings(),
          AccountVault(),
          onApplied: () {},
          paused: () => paused,
          deepL: api,
        );
        final a = device(aKeys), b = device(bKeys);
        try {
          for (final sync in [a, b]) {
            await sync.signIn('https://sync.example', 'alice', 'test-password');
          }
          paused = false;
          await a.flush();
          expect(a.credentialWorkerUpdateNeeded, isTrue);
          expect(a.credentialSyncReady, isFalse);
          expect(aKeys.keys, hasLength(10));
          client.supportsCredentialSync = true;
          await a.uploadLocalChanges();
          await b.flush();
          expect(a.credentialWorkerUpdateNeeded, isFalse);
          expect(a.credentialSyncReady, isTrue);
          expect(b.credentialSyncReady, isTrue);
          expect(bKeys.keys, hasLength(10));
          expect(
            bKeys.keys
                .firstWhere((key) => key.label == 'DeepL key 0')
                .deviceCharacters,
            10,
          );
          expect(
            jsonEncode(cloud.records),
            isNot(contains('local-test-api-key')),
          );
          expect(
            jsonEncode(cloud.records),
            isNot(contains(client.credentialKeys.values.single)),
          );
          final removed = bKeys.keys.firstWhere(
            (key) => key.label == 'DeepL key 0',
          );
          await bKeys.remove(removed.id);
          await b.flush();
          await a.flush();
          expect(aKeys.keys, hasLength(9));
          expect(
            aKeys.keys.map((key) => key.label),
            isNot(contains('DeepL key 0')),
          );
        } finally {
          paused = true;
          await a.close();
          await b.close();
        }
      }, createHttpClient: (_) => client);
      aKeys.dispose();
      bKeys.dispose();
    },
  );

  test('room creation survives a background sync connection reset', () async {
    const endpoint = 'https://sync.example';
    const code = '0123456789abcdef0123';
    final posted = Completer<AccountClient>();
    final releaseResponse = Completer<void>();
    var gatewayError = true;
    AccountClient connect(SecurityContext? _) {
      final client = AccountClient()
        ..syncReply = (_, _) => Response(
          utf8.encode('{"error":"Sync unavailable"}'),
          statusCode: 503,
        );
      client.roomReply = (_, data) async {
        if (gatewayError) {
          return Response(utf8.encode('<h1>Bad gateway</h1>'), statusCode: 502);
        }
        posted.complete(client);
        await releaseResponse.future;
        if (client.closed) throw const HttpException('Connection closed');
        final now = DateTime.now().millisecondsSinceEpoch;
        return Response(utf8.encode(jsonEncode({
          'code': code,
          'host': true,
          'canControl': true,
          'now': now,
          'state': {...data, 'revision': 0, 'updatedAt': now},
        })), statusCode: 201);
      };
      return client;
    }
    await HttpOverrides.runZoned(() async {
      var paused = true;
      final settings = AccountSettings();
      final sync = SyncController(
        settings,
        AccountVault(),
        onApplied: () {},
        paused: () => paused,
      );
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy((_) async => {}),
        settings,
      );
      final room = ListeningRoom(sync, player, (_) => null);
      try {
        await sync.signIn(endpoint, 'alice', 'test-password');
        await room.enter();
        expect(room.error, 'The sync Worker returned HTTP 502.');
        expect(room.code, isNull);

        gatewayError = false;
        final opening = room.enter();
        final roomConnection = await posted.future;
        paused = false;
        await sync.flush();
        paused = true;
        expect(sync.error, contains('HTTP 503'));
        releaseResponse.complete();
        await opening;
        expect(roomConnection.closed, isFalse);
        expect(room.error, isNull);
        expect(room.inviteLink, '$endpoint/v1/listen/$code');
      } finally {
        if (!releaseResponse.isCompleted) releaseResponse.complete();
        room.dispose();
        await player.shutdown();
        await sync.close();
      }
    }, createHttpClient: connect);
  });

  test('guests follow a room and signed-in listeners share playback controls', () async {
    const endpoint = 'https://sync.example';
    const code = '0123456789abcdef0123';
    const first = Track(id: '1:1', title: 'First', artist: '', source: 'Music');
    const second = Track(id: '1:2', title: 'Second', artist: '', source: 'Music');
    final writes = <String>[];
    var state = <String, dynamic>{};
    final client = AccountClient()
      ..roomReply = (request, data) {
        final token = request.headers.value('authorization') ?? '';
        final host = token == 'Bearer alice-session';
        final now = DateTime.now().millisecondsSinceEpoch;
        if (request.method == 'POST' || request.method == 'PUT') {
          writes.add(token);
          state = {
            'queue': data['queue'],
            'index': data['index'],
            'position': data['position'],
            'playing': data['playing'],
            'revision': (state['revision'] as int? ?? -1) + 1,
            'updatedAt': now,
          };
        }
        return Response(utf8.encode(jsonEncode({
          if (request.method == 'POST') 'code': code,
          'canControl': token.isNotEmpty,
          'host': host,
          'state': state,
          'now': now,
        })));
      };
    await HttpOverrides.runZoned(() async {
      ListeningRoom device() {
        final settings = AccountSettings();
        final sync = SyncController(
          settings,
          AccountVault(),
          onApplied: () {},
          paused: () => true,
        );
        final player = PlayerController(
          FakeAudio(),
          TelegramStreamProxy((_) async => {}),
          settings,
          offlineUri: (track) => Uri.file(
            testExportPath(track.id.replaceAll(':', '-')),
          ),
        );
        final room = ListeningRoom(
          sync, player, (id) => id == first.id ? first : second,
        );
        addTearDown(() async {
          room.dispose();
          await player.shutdown();
          await sync.close();
        });
        return room;
      }
      final host = device(), guest = device(), listener = device();
      await host.sync.signIn(endpoint, 'alice', 'test-password');
      await listener.sync.signIn(endpoint, 'bob', 'test-password');
      host.player.queue.addAll([first, second]);
      host.player.index = 0;
      await host.enter();
      expect(host.inviteLink, '$endpoint/v1/listen/$code');
      await guest.enter(invite: host.inviteLink);
      expect(guest.sync.signedIn, isFalse);
      expect(guest.player.roomPlaybackReadOnly, isTrue);
      await guest.player.setPlayback(true);
      await guest.player.playAt(1);
      await guest.player.seek(const Duration(seconds: 9));
      expect(writes, ['Bearer alice-session']);
      expect(guest.player.current?.id, first.id);
      expect(guest.player.audio.playing, isFalse);

      await listener.enter(invite: code);
      expect(listener.canControl, isTrue);
      await listener.player.playAt(1);
      expect(state['playing'], isTrue);
      expect(state['index'], 1);
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      expect(host.player.current?.id, second.id);
      expect(guest.player.current?.id, second.id);
      expect(guest.player.audio.playing, isTrue);
      await host.player.setPlayback(false);
      expect(state['playing'], isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      expect(listener.player.audio.playing, isFalse);
      expect(guest.player.audio.playing, isFalse);
      expect(writes, [
        'Bearer alice-session', 'Bearer bob-session', 'Bearer alice-session',
      ]);
      await guest.leave();
      expect(guest.player.followingRoom, isFalse);
      await guest.enter(invite: host.displayCode, worker: endpoint);
      expect(guest.code, code);
      expect(guest.player.roomPlaybackReadOnly, isTrue);
      await guest.leave();
      await guest.sync.signIn('https://other.example', 'bob', 'test-password');
      await guest.enter(invite: host.inviteLink);
      expect(guest.player.roomPlaybackReadOnly, isTrue);
      expect(
        client.requests
            .lastWhere((request) => request.uri.path == '/v1/listen/$code')
            .headers
            .value('authorization'),
        isNull,
      );
      await guest.leave();
      await listener.leave();
      await host.leave();
    }, createHttpClient: (_) => client);
  });

  test(
    'account switches sync separate DeepL keys and preserve the legacy vault',
    () async {
      const endpoint = 'https://sync.example';
      final aliceScope = sha256.convert(utf8.encode('$endpoint:${'a' * 32}'));
      final vault = AccountVault()
        ..data = {
          'syncScope': aliceScope.toString(),
          'selected': 'alice-key',
          'keys': [
            {
              'id': 'alice-key',
              'label': 'Alice key',
              'secret': 'alice-test-api-key:fx',
              'deviceCharacters': 25,
              'counts': {'requests': 3},
            },
          ],
        };
      final client = AccountClient();
      await HttpOverrides.runZoned(() async {
        var paused = true;
        final api = DeepLApi(vault);
        final sync = SyncController(
          AccountSettings(),
          AccountVault(),
          onApplied: () {},
          paused: () => paused,
          deepL: api,
        );
        try {
          await sync.signIn(endpoint, 'alice', 'test-password');
          paused = false;
          await sync.flush();
          final alice = sync.account!;
          expect(sync.credentialSyncReady, isTrue);
          expect(api.keys.single.counts.requests, 3);

          await sync.signIn(endpoint, 'bob', 'test-password');
          expect(api.keys, isEmpty);
          await sync.flush();
          expect(sync.credentialSyncReady, isTrue);
          expect(sync.credentialError, isNull);
          expect(api.keys, isEmpty);
          final bobUploads = client.requests.where(
            (request) =>
                request.uri.path == '/v1/sync' &&
                request.headers.value('authorization') == 'Bearer bob-session',
          );
          expect(bobUploads, isNotEmpty);
          for (final request in bobUploads) {
            expect(utf8.decode(request.bytes), isNot(contains('credential')));
          }

          const bobKey = 'bob-test-api-key:fx';
          await api.applySyncConfiguration(
            [
              {'id': 'b' * 64, 'label': 'Bob key', 'secret': bobKey},
            ],
            selected: bobKey,
            ifUnchanged: '[]',
          );
          await sync.flush();
          expect(api.keys.single.label, 'Bob key');

          await sync.switchAccount(alice);
          await sync.flush();
          expect(sync.credentialSyncReady, isTrue);
          expect(api.keys.single.label, 'Alice key');
          expect(api.keys.single.deviceCharacters, 25);
          expect(api.selectedId, 'alice-key');

          final bob = sync.savedAccounts.singleWhere(
            (user) => user.username == 'bob',
          );
          await sync.switchAccount(bob);
          await sync.flush();
          expect(api.keys.single.label, 'Bob key');
        } finally {
          paused = true;
          await sync.close();
          api.dispose();
        }
      }, createHttpClient: (_) => client);

      final reopened = DeepLApi(vault);
      addTearDown(reopened.dispose);
      await reopened.load();
      expect(reopened.keys.single.label, 'Bob key');
      await reopened.useSyncScope(aliceScope.toString());
      expect(reopened.keys.single.deviceCharacters, 25);
      expect(reopened.selectedId, 'alice-key');
    },
  );

  test(
    'sync reports a Worker page that claims more without advancing its cursor',
    () async {
      var syncRequests = 0;
      final client = AccountClient()
        ..syncReply = (_, data) => Response(
          utf8.encode(
            jsonEncode({
              'cursor': data['cursor'],
              // Recover on a later request so a regression fails quickly.
              'more': ++syncRequests == 2,
              'records': <String, dynamic>{},
            }),
          ),
        );
      await HttpOverrides.runZoned(() async {
        final settings = AccountSettings();
        var paused = false;
        final sync = SyncController(
          settings,
          AccountVault(),
          onApplied: () {},
          paused: () => paused,
        );
        try {
          await sync.connect('https://sync.example', 'd' * 64);
          expect(syncRequests, 2);
          expect(sync.error, contains('could not apply the sync data'));
          expect(sync.document.dirty, isNotEmpty);
          await sync.sync();
          expect(sync.error, isNull);
          expect(sync.document.dirty, isEmpty);
        } finally {
          paused = true;
          await sync.close();
        }
      }, createHttpClient: (_) => client);
    },
  );

  test('an unclaimed Worker guides the user to owner registration', () async {
    final client = AccountClient()
      ..owner = true
      ..ownerCreated = false;
    await HttpOverrides.runZoned(() async {
      final sync = SyncController(
        AccountSettings(),
        AccountVault(),
        onApplied: () {},
        paused: () => true,
      );
      addTearDown(sync.close);
      const endpoint = 'https://sync.example';
      await expectLater(
        sync.signIn(endpoint, 'alice', 'test-password'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('Create an account'),
          ),
        ),
      );
      expect(client.requests.single.uri.path, '/health');

      final code = await sync.signIn(
        endpoint,
        'alice',
        'test-password',
        register: true,
        claimKey: ' ${'d' * 64} ',
      );
      final registration = client.requests.singleWhere(
        (r) => r.uri.path == '/v1/auth/register',
      );
      expect(jsonDecode(utf8.decode(registration.bytes))['claimKey'], 'd' * 64);
      expect(sync.account?.admin, isTrue);
      expect(code, 'c' * 64);
    }, createHttpClient: (_) => client);
  });

  test('owner login, registration and recovery restore every deployment value on a fresh device', () async {
    for (final action in ['login', 'register', 'recover']) {
      final client = AccountClient()
        ..owner = true
        ..deployment = detached(deploymentValues);
      await HttpOverrides.runZoned(() async {
        final sync = SyncController(
          AccountSettings(),
          AccountVault(),
          onApplied: () {},
          paused: () => true,
          deploymentVault: AccountVault(),
        );
        try {
          if (action == 'recover') {
            await sync.recoverAccount(
              'https://sync.example',
              'alice',
              'c' * 64,
              'test-password',
            );
          } else {
            await sync.signIn(
              'https://sync.example',
              'alice',
              'test-password',
              register: action == 'register',
            );
          }
          final restored = await sync.deploymentProfile();
          for (final entry in deploymentValues.entries) {
            expect(
              restored[entry.key],
              entry.value,
              reason: '$action: ${entry.key}',
            );
          }
          expect(restored['url'], 'https://sync.example');
          expect(restored['version'], currentSyncWorkerVersion);
          expect(restored['ownerId'], 'a' * 32);
          expect(sync.deploymentError, isNull);
          while (sync.busy) {
            await Future<void>.delayed(Duration.zero);
          }
          await sync.signOut();
          final reads = client.requests
              .where((r) => r.uri.path == '/v1/account/deployment')
              .length;
          await sync.signIn('https://sync.example', 'bob', 'test-password');
          expect((await sync.deploymentProfile())['locked'], true);
          expect(
            (await sync.deploymentProfile()).containsKey('cloudflareToken'),
            false,
          );
          expect(
            client.requests.where(
              (r) => r.uri.path == '/v1/account/deployment',
            ),
            hasLength(reads),
          );
        } finally {
          await sync.close();
        }
      }, createHttpClient: (_) => client);
    }
  });

  test(
    'saved owner session restores missing deployment values on app startup',
    () async {
      final client = AccountClient()
        ..owner = true
        ..deployment = detached(deploymentValues);
      await HttpOverrides.runZoned(() async {
        final accounts = AccountVault(), deployment = AccountVault();
        SyncController controller() => SyncController(
          AccountSettings(),
          accounts,
          onApplied: () {},
          paused: () => true,
          deploymentVault: deployment,
        );
        final first = controller();
        await first.signIn('https://sync.example', 'alice', 'test-password');
        await first.close();
        deployment.data = {};
        final restarted = controller();
        try {
          await restarted.start();
          expect(restarted.account!.admin, true);
          final restored = await restarted.deploymentProfile();
          for (final entry in deploymentValues.entries) {
            expect(restored[entry.key], entry.value, reason: entry.key);
          }
          expect(restored['url'], 'https://sync.example');
        } finally {
          await restarted.close();
        }
      }, createHttpClient: (_) => client);
    },
  );

  test('owner login repairs a missing recovery copy from complete local credentials', () async {
    final client = AccountClient()..owner = true;
    await HttpOverrides.runZoned(() async {
      final sync = SyncController(
        AccountSettings(),
        AccountVault(),
        onApplied: () {},
        paused: () => true,
        deploymentVault: AccountVault()
          ..data = {...deploymentValues, 'url': 'https://sync.example'},
      );
      try {
        await sync.signIn('https://sync.example', 'alice', 'test-password');
        expect(client.deployment, deploymentValues);
        expect(
          client.requests.where(
            (r) => r.uri.path == '/v1/account/deployment' && r.method == 'PUT',
          ),
          hasLength(1),
        );
      } finally {
        await sync.close();
      }
    }, createHttpClient: (_) => client);
  });

  testWidgets(
    'deployed Worker URL fills Account & sync after returning without overwriting a draft on other updates',
    (tester) async {
      final sync = SyncController(
        AccountSettings(),
        AccountVault(),
        onApplied: () {},
        paused: () => true,
        deploymentVault: AccountVault(),
      );
      addTearDown(sync.close);
      await tester.pumpWidget(MaterialApp(home: SyncAccountPage(sync: sync)));
      final field = find.byKey(const ValueKey('sync-worker-url'));
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      await tester.tap(find.text('Deploy Database'));
      await tester.pumpAndSettle();
      await sync.rememberService(
        'https://auralis-sync.test-account.workers.dev',
      );
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, sync.serviceUrl);
      await tester.enterText(field, 'https://another-worker.example');
      await sync.saveDeploymentProfile({
        ...deploymentValues,
        'url': sync.serviceUrl,
      });
      await tester.pump();
      expect(
        tester.widget<TextField>(field).controller!.text,
        'https://another-worker.example',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'owner sign-in fills all Deploy Database fields from its recovery vault',
    (tester) async {
      final client = AccountClient()
        ..owner = true
        ..deployment = detached(deploymentValues);
      final sync = await tester.runAsync(
        () => HttpOverrides.runZoned(() async {
          final sync = SyncController(
            AccountSettings(),
            AccountVault(),
            onApplied: () {},
            paused: () => true,
            deploymentVault: AccountVault(),
          );
          await sync.signIn('https://sync.example', 'alice', 'test-password');
          while (sync.busy) {
            await Future<void>.delayed(Duration.zero);
          }
          return sync;
        }, createHttpClient: (_) => client),
      );
      addTearDown(sync!.close);
      await tester.pumpWidget(
        MaterialApp(home: SyncDeploymentPage(sync: sync)),
      );
      await tester.pumpAndSettle();
      for (final entry in deploymentValues.entries.where(
        (entry) => entry.key != 'automatic',
      )) {
        final field = find.byKey(ValueKey('deploy-${entry.key}'));
        expect(
          tester.widget<TextField>(field).controller!.text,
          entry.value,
          reason: entry.key,
        );
      }
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        false,
      );
      expect(tester.takeException(), isNull);
    },
  );

  test('live connections use each account controller HTTP transport', () async {
    for (final client in [AccountClient(), AccountClient()]) {
      await HttpOverrides.runZoned(() async {
        final sync = SyncController(
          AccountSettings(),
          AccountVault(),
          onApplied: () {},
          paused: () => true,
        );
        try {
          await sync.signIn('https://sync.example', 'alice', 'test-password');
          final live = client.requests.where((r) => r.uri.path == '/v1/live');
          expect(live, hasLength(1));
          expect(live.single.method, 'GET');
          expect(live.single.uri.scheme, 'https');
          expect(sync.account!.username, 'alice');
        } finally {
          await sync.close();
        }
      }, createHttpClient: (_) => client);
    }
  });

  test(
    'switching isolates libraries, preserves offline edits and device volume',
    () async {
      final client = AccountClient();
      await HttpOverrides.runZoned(() async {
        final settings = AccountSettings()
          ..favoriteIds = {'local-alice'}
          ..volume = 17;
        final source = VideoSource.file(
          Uri.file('/movies/test.mp4'),
          'Test file',
        );
        settings.videoPlayback.recordWatching(
          source,
          const Duration(seconds: 12),
          newPlay: true,
        );
        final sync = SyncController(
          settings,
          AccountVault(),
          onApplied: () {},
          paused: () => true,
        );
        try {
          await sync.signIn('https://sync.example', 'alice', 'test-password');
          settings.favoriteIds.add('offline-alice');
          await settings.save();
          await sync.signIn('https://sync.example', 'bob', 'test-password');
          expect(settings.favoriteIds, isEmpty);
          expect(settings.videoPlayback.watchTime, Duration.zero);
          expect(settings.volume, 17);
          settings.favoriteIds.add('offline-bob');
          await settings.save();
          await sync.switchAccount(
            sync.savedAccounts.firstWhere((u) => u.username == 'alice'),
          );
          expect(settings.favoriteIds, {'local-alice', 'offline-alice'});
          expect(settings.videoPlayback.watchTime, const Duration(seconds: 12));
          expect(
            settings.syncState['dirty'],
            contains(SyncDocument.key(['favorite', 'offline-alice'])),
          );
          await expectLater(
            sync.signIn('https://sync.example', 'bob', 'wrong'),
            throwsFormatException,
          );
          expect(sync.account!.username, 'alice');
          await sync.signOut(keepLocal: false);
          expect(settings.favoriteIds, isEmpty);
          expect(settings.videoPlayback.watchTime, Duration.zero);
          await sync.switchAccount(
            sync.savedAccounts.firstWhere((u) => u.username == 'bob'),
          );
          expect(settings.favoriteIds, {'offline-bob'});
        } finally {
          await sync.close();
        }
      }, createHttpClient: (_) => client);
    },
  );
  test(
    'failed account commit rolls back without mixing local libraries',
    () async {
      final client = AccountClient();
      await HttpOverrides.runZoned(() async {
        final settings = AccountSettings()..favoriteIds = {'alice'};
        final sync = SyncController(
          settings,
          AccountVault(),
          onApplied: () {},
          paused: () => true,
        );
        try {
          await sync.signIn('https://sync.example', 'alice', 'test-password');
          settings.failAt = settings.writes + 2;
          await expectLater(
            sync.signIn('https://sync.example', 'bob', 'test-password'),
            throwsA(isA<FileSystemException>()),
          );
          expect(sync.account!.username, 'alice');
          expect(settings.favoriteIds, {'alice'});
          expect(sync.savedAccounts.map((u) => u.username), ['alice']);
        } finally {
          await sync.close();
        }
      }, createHttpClient: (_) => client);
    },
  );
  test('startup recovers the committed account journal after interrupted settings write', () async {
    final client = AccountClient();
    await HttpOverrides.runZoned(() async {
      final vault = AccountVault(),
          settings = AccountSettings()..favoriteIds = {'alice'};
      final sync = SyncController(
        settings,
        vault,
        onApplied: () {},
        paused: () => true,
      );
      await sync.signIn('https://sync.example', 'alice', 'test-password');
      await sync.signIn('https://sync.example', 'bob', 'test-password');
      await sync.close();
      final stale = AccountSettings()..favoriteIds = {'stale-alice'};
      final restarted = SyncController(
        stale,
        vault,
        onApplied: () {},
        paused: () => true,
      );
      try {
        await restarted.start();
        expect(restarted.account!.username, 'bob');
        expect(stale.favoriteIds, isEmpty);
      } finally {
        await restarted.close();
      }
    }, createHttpClient: (_) => client);
  });
  test('saved owner deployment values are locked after sign-out and for another user', () async {
    final client = AccountClient()..owner = true;
    await HttpOverrides.runZoned(() async {
      final deployment = AccountVault()
        ..data = {
          'url': 'https://sync.example',
          'worker': 'sync',
          'ownerId': 'a' * 32,
          'cloudflareToken': 'private-token',
          'automatic': false,
        };
      final sync = SyncController(
        AccountSettings(),
        AccountVault(),
        onApplied: () {},
        paused: () => true,
        deploymentVault: deployment,
      );
      try {
        await sync.signIn('https://sync.example', 'alice', 'test-password');
        while (sync.busy) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(
          (await sync.deploymentProfile())['cloudflareToken'],
          'private-token',
        );
        await sync.signOut();
        expect((await sync.deploymentProfile())['locked'], true);
        await sync.signIn('https://sync.example', 'bob', 'test-password');
        expect((await sync.deploymentProfile())['locked'], true);
        expect(
          (await sync.deploymentProfile()).containsKey('cloudflareToken'),
          false,
        );
      } finally {
        await sync.close();
      }
    }, createHttpClient: (_) => client);
  });
  test(
    'registration saves recovery code and recovery replaces the session',
    () async {
      final client = AccountClient();
      await HttpOverrides.runZoned(() async {
        final settings = AccountSettings()..favoriteIds = {'local'};
        final sync = SyncController(
          settings,
          AccountVault(),
          onApplied: () {},
          paused: () => true,
        );
        try {
          final code = await sync.signIn(
            'https://sync.example',
            'alice',
            'test-password',
            register: true,
            claimKey: 'd' * 64,
          );
          expect(code, 'c' * 64);
          expect(
            await sync.recoverAccount(
              'https://sync.example',
              'alice',
              code!,
              'test-password',
            ),
            'c' * 64,
          );
          expect(sync.account!.token, 'alice-recovered-session');
          expect(sync.savedAccounts, hasLength(1));
          expect(settings.favoriteIds, {'local'});
        } finally {
          await sync.close();
        }
      }, createHttpClient: (_) => client);
    },
  );
  test(
    'automatic checks target active Worker and respect manual deployment lock',
    () async {
      const endpoint = 'https://sync.test-account.workers.dev';
      final client = AccountClient()
        ..owner = true
        ..workerSubdomain = 'test-account';
      await HttpOverrides.runZoned(() async {
        final deployment = AccountVault()
          ..data = {
            'url': endpoint,
            'worker': 'sync',
            'account': 'a' * 32,
            'cloudflareToken': 'cf-token',
            'database': 'libsql://test.turso.io',
            'databaseToken': 'db-token',
            'key': 'd' * 64,
            'automatic': true,
          };
        final sync = SyncController(
          AccountSettings(),
          AccountVault(),
          onApplied: () {},
          paused: () => true,
          deploymentVault: deployment,
        );
        try {
          await sync.signIn(endpoint, 'alice', 'test-password');
          while (sync.busy) {
            await Future<void>.delayed(Duration.zero);
          }
          await sync.validateWorker('https://other.example');
          await sync.checkWorkerUpdates();
          expect(client.requests.last.uri.host, 'api.cloudflare.com');
          expect(
            client.requests.last.uri.path,
            endsWith('/workers/scripts/sync/settings'),
          );
          expect(
            sync.workerUpdateError,
            'The linked Worker could not be found.',
          );
          expect(sync.beginWorkerOperation(), true);
          expect(sync.beginWorkerOperation(), false);
          final count = client.requests.length;
          await sync.checkWorkerUpdates();
          expect(client.requests.length, count);
          await expectLater(
            sync.signIn(endpoint, 'bob', 'test-password'),
            throwsFormatException,
          );
          sync.endWorkerOperation();
        } finally {
          await sync.close();
        }
        expect(sync.beginWorkerOperation(), false);
      }, createHttpClient: (_) => client);
    },
  );

  test('verified custom domain keeps the account and pending sync state', () async {
    const canonical = 'https://sync.test-account.workers.dev';
    const alternate = 'https://auralis.example.com';
    final client = AccountClient()
      ..owner = true
      ..workerSubdomain = 'test-account'
      ..workerDomain = 'auralis.example.com';
    await HttpOverrides.runZoned(() async {
      final savedAccounts = AccountVault();
      final deployment = AccountVault()
        ..data = {
          'url': canonical,
          'worker': 'sync',
          'account': 'a' * 32,
          'cloudflareToken': 'cf-token',
          'database': 'libsql://test.turso.io',
          'databaseToken': 'db-token',
          'key': 'd' * 64,
          'automatic': false,
        };
      final settings = AccountSettings();
      SyncController open() => SyncController(
        settings,
        savedAccounts,
        onApplied: () {},
        paused: () => true,
        deploymentVault: deployment,
      );
      final sync = open();
      try {
        await sync.signIn(canonical, 'alice', 'test-password');
        while (sync.busy) {
          await Future<void>.delayed(Duration.zero);
        }
        settings.favoriteIds = {'pending-song'};
        await settings.save();
        final identity = sync.account!.identity;
        final state = detached(settings.syncState);
        await expectLater(
          sync.useCustomWorkerDomain('https://unverified.example.com'),
          throwsFormatException,
        );
        expect(client.requests.any((r) => r.uri.host == 'unverified.example.com'), isFalse);
        await sync.useCustomWorkerDomain(alternate);
        expect(sync.account!.identity, identity);
        expect(sync.url, canonical);
        expect(sync.syncEndpoint, alternate);
        expect(settings.syncState, state);
        expect(sync.pendingChanges, greaterThan(0));
        await sync.validateWorker(canonical);
        expect(client.requests.last.uri.toString(), '$alternate/health');
      } finally {
        await sync.close();
      }
      final restarted = open();
      try {
        await restarted.start();
        while (restarted.busy) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(restarted.url, canonical);
        expect(restarted.syncEndpoint, alternate);
        expect(settings.favoriteIds, {'pending-song'});
        await restarted.useCustomWorkerDomain('');
        expect(restarted.syncEndpoint, canonical);
      } finally {
        await restarted.close();
      }
    }, createHttpClient: (_) => client);
  });
  testWidgets('account screens fit phone, landscape and desktop', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final client = AccountClient()..owner = true;
    final sync = await tester.runAsync(
      () => HttpOverrides.runZoned(() async {
        final s = SyncController(
          AccountSettings(),
          AccountVault(),
          onApplied: () {},
          paused: () => true,
        );
        await s.signIn('https://sync.example', 'alice', 'test-password');
        return s;
      }, createHttpClient: (_) => client),
    );
    addTearDown(sync!.close);
    for (final size in [
      const Size(360, 480),
      const Size(844, 390),
      const Size(1280, 800),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpWidget(MaterialApp(home: SyncAccountPage(sync: sync)));
      await tester.pumpAndSettle();
      expect(find.text('Account & sync'), findsOneWidget);
      final syncNow = find.text('Sync now');
      expect(syncNow.hitTestable(), findsOneWidget);
      expect(find.text('Merge cloud copy').hitTestable(), findsOneWidget);
      final firstSync = tester.getTopLeft(syncNow);
      final worker = find.text('Self-hosted Sync Worker');
      await tester.scrollUntilVisible(
        worker,
        150,
        scrollable: find.byType(Scrollable).first,
      );
      final workerOffset = tester.getTopLeft(worker);
      if (size.width >= 820) {
        expect(workerOffset.dx, greaterThan(firstSync.dx));
      } else {
        expect(find.byType(SelectableText), findsOneWidget);
      }
      expect(tester.takeException(), isNull, reason: '$size');
      await tester.pumpWidget(const SizedBox());
    }
  });
}
