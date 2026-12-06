import 'dart:convert';
import 'dart:io';

import 'package:auralis/deepl_api.dart';
import 'package:auralis/models.dart';
import 'package:auralis/player.dart';
import 'package:auralis/storage.dart';
import 'package:auralis/playlist_photos.dart';
import 'package:auralis/telegram/synced_profile.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:crypto/crypto.dart';
import 'package:auralis/video_playback_data.dart';
import 'package:auralis/sync/merge_replica.dart';
import 'package:auralis/sync/online_sync.dart';
import 'package:auralis/sync/worker_deployment.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart' show FakeAudio, MemorySettings;

class _Vault extends SecretVault {
  _Vault(super.file, [Json? initial]) : value = initial ?? {};
  Json value;
  @override
  Future<Json> read() async => Map.of(value);
  @override
  Future<void> write(Json secrets) async => value = Map.of(secrets);
}

class _Telegram extends TelegramService {
  _Telegram(super.directory, super.vault, this.profile);
  final SyncedTelegramProfile? profile;
  @override
  bool get ready => profile != null;

  @override
  Future<SyncedTelegramProfile?> readSyncProfile() async => profile;
}

class _Worker extends WorkerDeploymentService {
  final pages = <Json>[];
  final _versions = <String, int>{};
  final _receipts = <String, Json>{};
  bool offline = false, loseReply = false, corrupt = false, stale = false;

  @override
  Future<(int, Json)> requestJson(
    String method,
    Uri url, {
    String? token,
    String? payload,
    String contentType = 'application/json',
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (offline) return (503, <String, dynamic>{});
    final input =
        (payload == null ? <String, dynamic>{} : jsonDecode(payload)) as Json;
    final Json data;
    switch (url.path) {
      case '/health':
        data = {'service': 'auralis-sync', 'mergeProtocol': 1};
      case '/v1/auth/login':
        final device = input['deviceId'];
        data = {
          'userId': 'member',
          'username': 'member',
          'deviceId': device,
          'accessToken': device,
          'refreshToken': 'refresh-$device',
          'expiresAt': DateTime.now()
              .add(const Duration(hours: 1))
              .millisecondsSinceEpoch,
        };
      case '/v1/sync/status':
        data = {
          'userId': 'member',
          'deviceId': token,
          'serverCursor': stale ? 0 : pages.length,
        };
      case '/v1/sync/pull':
        final cursor = int.parse(url.queryParameters['cursor']!);
        final limit = int.parse(url.queryParameters['limit']!);
        final next = pages
            .skip(cursor)
            .take(limit)
            .map((value) => Map<String, dynamic>.of(value))
            .toList();
        if (corrupt && next.length >= 2) next.last['version'] = -1;
        data = {
          'cursor': cursor + next.length,
          'changes': next,
          'hasMore': cursor + next.length < pages.length,
        };
      case '/v1/sync/push':
        final accepted = <Json>[], conflicts = <Json>[];
        for (final operation in (input['operations'] as List).cast<Json>()) {
          final operationId = operation['operationId'] as String;
          if (_receipts[operationId] case final Json receipt) {
            accepted.add(receipt);
            continue;
          }
          final id = '${operation['entityType']}:${operation['entityId']}';
          final base = _versions[id] ?? 0;
          if (base != operation['baseVersion']) {
            conflicts.add({'operationId': operationId, 'serverVersion': base});
            continue;
          }
          _versions[id] = base + 1;
          final change = {
            ...operation,
            'version': base + 1,
            'sequence': pages.length + 1,
            'deviceId': token,
            'changedAt': DateTime.now().millisecondsSinceEpoch,
          };
          pages.add(change);
          final receipt = {
            'operationId': operationId,
            'version': base + 1,
            'sequence': pages.length,
          };
          _receipts[operationId] = receipt;
          accepted.add(receipt);
        }
        if (loseReply) {
          loseReply = false;
          return (503, <String, dynamic>{});
        }
        data = {'accepted': accepted, 'conflicts': conflicts};
      default:
        data = {};
    }
    return (200, {'ok': true, ...data});
  }
}

const track = Track(
  id: '-1:1',
  title: 'Track',
  artist: 'Artist',
  source: 'Source',
);
const another = Track(
  id: '-1:2',
  title: 'Second',
  artist: 'Artist',
  source: 'Source',
);

void main() {
  late Directory root;
  late _Worker worker;
  late Uri url;
  var actions = <OnlineSync>[];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('auralis-merge-test-');
    worker = _Worker();
    url = Uri.https('worker.example');
    actions = [];
  });

  tearDown(() async {
    for (final item in actions) {
      item.dispose();
    }
    await root.delete(recursive: true);
  });

  (AppSettings, OnlineSync) device(
    String name, {
    DeepLApi? api,
    TelegramService? telegram,
    PlaylistPhotoStore? artwork,
  }) {
    final folder = Directory('${root.path}/$name');
    final settings = AppSettings(File('${folder.path}/settings.json'));
    final sync = OnlineSync(
      settings,
      _Vault(File('${folder.path}/vault')),
      deepL: api,
      telegram: telegram,
      playlistPhotoStore: artwork,
      transport: worker,
    );
    actions.add(sync);
    return (settings, sync);
  }

  Future<void> login(
    OnlineSync sync, [
    String passphrase = 'independent passphrase',
  ]) => sync.signIn(url, 'member', 'test-password', passphrase);

  test('a synced queue removal lets the active song finish without restoring its entry', () async {
    const playing = Track(
      id: '-1001:1',
      title: 'Current',
      artist: '',
      source: 'Telegram',
    );
    const upcoming = Track(
      id: '-1001:2',
      title: 'Next',
      artist: '',
      source: 'Telegram',
    );
    const added = Track(
      id: '-1001:3',
      title: 'Added',
      artist: '',
      source: 'Telegram',
    );
    final settings = MemorySettings();
    final audio = FakeAudio()..playing = true;
    final player = PlayerController(
      audio,
      TelegramStreamProxy((_) async => {}),
      settings,
    );
    addTearDown(player.shutdown);
    player.queue.addAll([playing, upcoming]);
    player.index = 0;
    settings.portableMedia['musicSession'] = {
      'queue': {
        'tracks': [
          [upcoming.id, upcoming.title, upcoming.source],
        ],
        'current': upcoming.id,
        'shuffle': false,
      },
    };
    settings.syncedQueueRevision++;
    player.refreshSettings();
    expect(player.current, same(playing));
    expect(audio.playing, isTrue);
    player.enqueue(added);
    final queue = settings.portableMedia['musicSession']!['queue'] as Map;
    expect(queue['current'], upcoming.id);
    expect((queue['tracks'] as List).map((row) => (row as List).first), [
      upcoming.id,
      added.id,
    ]);
  });

  test(
    'extended settings and queue entries merge between offline devices',
    () async {
      final (left, one) = device('left');
      final (right, two) = device('right');
      left.hiddenMusicChannelIds.add(-1001);
      right.hiddenMusicChannelIds.add(-1002);
      right.hiddenVideoChannelIds.add(-1003);
      left.videoPlayback.gpuNext = true;
      right.videoPlayback.hdrProfile = VideoHdrProfile.values.last;
      left.portableMedia['musicSession'] = {
        'queue': {
          'tracks': [
            [track.id, track.title, track.source],
            [track.id, track.title, track.source],
          ],
          'current': track.id,
          'shuffle': false,
        },
      };
      right.portableMedia['musicSession'] = {
        'queue': {
          'tracks': [
            [another.id, another.title, another.source],
          ],
          'shuffle': true,
        },
      };
      await login(one);
      await login(two);
      await one.sync();
      for (final settings in [left, right]) {
        expect(settings.hiddenMusicChannelIds, {-1001, -1002});
        expect(settings.hiddenVideoChannelIds, {-1003});
        expect(settings.videoPlayback.gpuNext, isTrue);
        expect(settings.videoPlayback.hdrProfile, VideoHdrProfile.values.last);
        final queue = settings.portableMedia['musicSession']!['queue'] as Map;
        expect(
          (queue['tracks'] as List).map((row) => row[0]),
          unorderedEquals([track.id, track.id, another.id]),
        );
        expect(queue['current'], track.id);
        expect(queue['shuffle'], isTrue);
      }
      left.hiddenMusicChannelIds.remove(-1001);
      left.videoPlayback.gpuNext = false;
      await left.save();
      await one.sync();
      await two.sync();
      expect(right.hiddenMusicChannelIds, {-1002});
      expect(right.videoPlayback.gpuNext, isFalse);
      expect(right.videoPlayback.hdrProfile, VideoHdrProfile.values.last);
      expect(one.queued, 0);
      expect(two.queued, 0);
    },
  );

  test('Telegram setup arrives encrypted and offline selections retain independent entries', () async {
    final profile = SyncedTelegramProfile.fromJson({
      'userId': 427316582,
      'apiId': 123456,
      'apiHash': 'deadbeef' * 4,
      'phone': '+8801700012345',
    });
    final sourceTelegram = _Telegram(
      Directory('${root.path}/td-a'),
      _Vault(File('${root.path}/td-a.vault')),
      profile,
    );
    final targetTelegram = _Telegram(
      Directory('${root.path}/td-b'),
      _Vault(File('${root.path}/td-b.vault')),
      null,
    );
    final (source, one) = device('left', telegram: sourceTelegram);
    final (target, two) = device('right', telegram: targetTelegram);
    sourceTelegram.offline.onSelection!(track.id, false, true);
    targetTelegram.offline.onSelection!(another.id, true, true);
    await login(one);
    await login(two);
    await one.sync();
    expect(targetTelegram.suggestedProfile?.toJson(), profile.toJson());
    expect(targetTelegram.ready, isFalse);
    expect(
      source.portableMedia['offlinePlan']!.keys,
      unorderedEquals([
        'offline:music:${track.id}',
        'offline:video:${another.id}',
      ]),
    );
    expect(
      target.portableMedia['offlinePlan'],
      source.portableMedia['offlinePlan'],
    );
    expect(two.pendingDownloads, 2);
    final wire = jsonEncode(worker.pages);
    expect(wire, isNot(contains(profile.apiHash)));
    expect(wire, isNot(contains(profile.phone)));
    expect(await target.file.readAsString(), isNot(contains(profile.apiHash)));
    sourceTelegram.offline.onSelection!(track.id, false, false);
    await one.sync();
    await two.sync();
    expect(target.portableMedia['offlinePlan']!.keys, [
      'offline:video:${another.id}',
    ]);
    await two.signOut();
    expect(targetTelegram.suggestedProfile, isNull);
  });

  test(
    'playlist artwork arrives independently of playlist membership',
    () async {
      final leftPhotos = PlaylistPhotoStore(
        directory: Directory('${root.path}/left-art'),
      );
      final rightPhotos = PlaylistPhotoStore(
        directory: Directory('${root.path}/right-art'),
      );
      final (left, one) = device('left', artwork: leftPhotos);
      final (right, two) = device('right', artwork: rightPhotos);
      const photo = [137, 80, 78, 71, 13, 10, 26, 10];
      final token = '${sha256.convert(photo)}.png';
      final localPhoto = await leftPhotos.file(token);
      await localPhoto.parent.create(recursive: true);
      await localPhoto.writeAsBytes(photo);
      left.playlists['Mix'] = [track.id];
      right.playlists['Mix'] = [another.id];
      left.playlistPhotos.set('music', left.musicPhotoScope, 'Mix', token);
      await login(one);
      await login(two);
      expect(right.playlists['Mix'], unorderedEquals([track.id, another.id]));
      expect(
        right.playlistPhotos.photo('music', right.musicPhotoScope, 'Mix'),
        token,
      );
      expect(await (await rightPhotos.file(token)).readAsBytes(), photo);
      left.playlistPhotos.remove('music', left.musicPhotoScope, 'Mix');
      await left.save();
      await one.sync();
      await two.sync();
      expect(
        right.playlistPhotos.photo('music', right.musicPhotoScope, 'Mix'),
        isNull,
      );
      expect(right.playlists['Mix'], unorderedEquals([track.id, another.id]));
    },
  );

  test(
    'initial login merges both libraries, replayed history and offline changes',
    () async {
      final (left, first) = device('left');
      final (right, second) = device('right');
      final now = DateTime.utc(2026, 12, 6, 10);
      left.listening.record(track, 4000, 1, now);
      right.listening.record(track, 4000, 1, now);
      left.videoPlayback.recordWatching(
        const VideoSource.telegram(track),
        const Duration(seconds: 2),
        newPlay: true,
        at: now,
      );
      right.videoPlayback.recordWatching(
        const VideoSource.telegram(another),
        const Duration(seconds: 3),
        newPlay: true,
        at: now,
      );
      left.favoriteIds.add(track.id);
      right.favoriteIds.add(another.id);
      right.playlists['Mix'] = [another.id];
      left.playlists['Mix'] = [track.id];

      await login(first);
      expect(first.queued, 0, reason: first.message);
      await login(second);
      await first.sync();
      expect(left.favoriteIds, {track.id, another.id}, reason: first.message);
      expect(right.favoriteIds, left.favoriteIds);
      expect(left.playlists['Mix'], unorderedEquals([track.id, another.id]));
      expect(right.playlists['Mix'], left.playlists['Mix']);
      expect(left.listening.plays, 1);
      expect(right.videoPlayback.videoPlays, 2);
      expect(left.videoPlayback.watchTime, const Duration(seconds: 5));
      expect(right.listening.milliseconds, 4000);

      worker.offline = true;
      right.listening.record(
        track,
        1000,
        1,
        now.add(const Duration(minutes: 1)),
      );
      right.favoriteIds.remove(track.id);
      await right.save();
      await second.sync();
      expect(second.queued, greaterThan(0));
      worker.offline = false;
      worker.loseReply = true;
      await second.sync();
      expect(second.queued, greaterThan(0));

      await second.sync();
      await first.sync();
      expect(first.queued + second.queued, 0, reason: second.message);
      expect(left.favoriteIds, {another.id});
      expect(left.listening.plays, 2);
      expect(right.listening.milliseconds, 5000);
      expect(
        worker.pages.where((page) => page['operation'] == 'delete').length,
        1,
      );

      final (fresh, third) = device('stale-device');
      fresh.favoriteIds.add(track.id);
      await login(third);
      expect(fresh.favoriteIds, {another.id}, reason: third.message);
      expect(fresh.listening.plays, 2);
    },
  );

  test('malformed pages and older cloud cursors preserve local data', () async {
    final (left, first) = device('left');
    final (right, second) = device('right');
    left.favoriteIds.addAll([track.id, another.id]);
    await login(first);
    worker.corrupt = true;
    right.playlists['Local playlist'] = [track.id];
    await login(second);
    expect(right.favoriteIds, isEmpty);
    expect(right.playlists['Local playlist'], [track.id]);
    worker.corrupt = false;
    await second.sync();
    expect(right.favoriteIds, {track.id, another.id});
    worker.stale = true;
    right.recentIds.add(track.id);
    await right.save();
    await second.sync();
    expect(second.message, contains('older'));
    expect(right.favoriteIds, {track.id, another.id});
    expect(right.recentIds, [track.id]);
    expect(second.queued, greaterThan(0));
  });

  test(
    'API key sync sends encrypted records, merges vaults and honors deletion',
    () async {
      _Vault credentials(String name, String secret) =>
          _Vault(File('${root.path}/$name'), {
            'keys': [
              {
                'id': name,
                'secret': secret,
                'label': name,
                'deviceCharacters': 0,
              },
            ],
            'selected': name,
          });
      const one = 'test-credential-one:fx', two = 'test-credential-two:fx';
      final left = DeepLApi(credentials('left', one));
      final right = DeepLApi(credentials('right', two));
      addTearDown(left.dispose);
      addTearDown(right.dispose);
      final (_, first) = device('one', api: left);
      final (_, second) = device('two', api: right);
      await login(first);
      await login(second);
      await first.sync();
      expect(
        left.syncConfiguration.map((key) => key['secret']),
        unorderedEquals([one, two]),
        reason: first.message,
      );
      expect(
        right.syncConfiguration.map((key) => key['secret']),
        unorderedEquals([one, two]),
        reason: second.message,
      );
      expect(jsonEncode(worker.pages), isNot(contains(one)));
      expect(jsonEncode(worker.pages), isNot(contains(two)));
      await left.remove(left.keys.singleWhere((key) => key.label == 'left').id);
      await first.sync();
      await second.sync();
      expect(right.syncConfiguration.map((key) => key['secret']), [two]);
    },
  );
}
