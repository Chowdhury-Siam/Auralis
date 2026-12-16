import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:auralis/artist_merges.dart';
import 'package:auralis/channel_metadata.dart';
import 'package:auralis/deepl_api.dart';
import 'package:auralis/library_content.dart';
import 'package:auralis/models.dart';
import 'package:auralis/native/core.dart' show NativeApplication;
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
import 'package:auralis/sync/sync_coverage.dart';
import 'package:auralis/sync/worker_deployment.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart' show FakeAudio, FakeTd, MemorySettings;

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
  final requests = <String>[];
  final _versions = <String, int>{};
  final _receipts = <String, Json>{};
  bool offline = false, loseReply = false, corrupt = false, stale = false;
  Future<void> Function()? duringPush;

  @override
  Future<(int, Json)> requestJson(
    String method,
    Uri url, {
    String? token,
    String? payload,
    String contentType = 'application/json',
    Duration timeout = const Duration(seconds: 15),
  }) async {
    requests.add(url.path);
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
        await duringPush?.call();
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
  final applications = <NativeApplication>[];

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
    for (final application in applications) {
      application.close();
    }
    applications.clear();
    await root.delete(recursive: true);
  });

  (AppSettings, OnlineSync) device(
    String name, {
    DeepLApi? api,
    TelegramService? telegram,
    ChannelMetadataRepository? metadata,
    PlaylistPhotoStore? artwork,
    AppSettings? savedSettings,
  }) {
    final folder = Directory('${root.path}/$name');
    final application = savedSettings == null ? NativeApplication.open() : null;
    if (application != null) applications.add(application);
    final settings = savedSettings ??
        AppSettings(File('${folder.path}/settings.json'), application: application);
    final sync = OnlineSync(
      settings,
      _Vault(File('${folder.path}/vault')),
      deepL: api,
      telegram: telegram,
      channelMetadata: metadata,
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

  test('An offline edit checkpoints the same operation before the next sync', () async {
    final (settings, sync) = device('offline-checkpoint');
    final app = settings.application;
    if (app == null || !app.supportsProduction) {
      markTestSkipped('Production Rust application commands are unavailable.');
      return;
    }
    await login(sync);
    worker.offline = true;
    settings.favoriteIds.add(track.id);
    await settings.save();
    final legacy = MergeReplica.parse(settings.syncState['mergeJournalV1'] as Json);
    final id = MergeField(['favorite', track.id], true).id;
    final reply = app.query({
      'op': 'sync_checkpoint_page',
      'account': legacy.account, 'device': legacy.device, 'limit': 25,
    })!;
    final rows = reply['records'] as List;
    final favorite = rows.cast<Json>().singleWhere((row) => row['id'] == id);
    expect(favorite['pending']['operationId'], legacy.pending[id]!.opId);
    worker.offline = false;
    await sync.sync();
    expect(sync.queued, 0);
  });

  test(
    'existing artist merges, independent edits and undo sync across devices',
    () async {
      const oldId = '1796716199570000-0000000000000001';
      const newId = '1796716199570001-0000000000000002';
      const oldMerge = {
        'target': 'LiSA',
        'aliases': ['FictionJunction, LiSA', 'LiSA, Felix of Stray Kids'],
      };
      // Seed the settings file as written by 0.1.418, with no manifest.
      final file = File('${root.path}/legacy.json');
      final legacy = AppSettings(file);
      legacy.portableMedia[ArtistMerges.domain] = {oldId: oldMerge};
      await legacy.save();
      final saved = AppSettings(file);
      await saved.load();
      final (desktop, first) = device('artist-desktop', savedSettings: saved);
      final (phone, second) = device('artist-phone');
      final (third, fresh) = device('artist-fresh');
      expect(desktop.portableMedia[ArtistMerges.domain]?[oldId], oldMerge);
      await login(second);
      await login(first);
      await second.sync();
      expect(phone.portableMedia[ArtistMerges.domain], {oldId: oldMerge});
      expect(
        ArtistMerges(phone.portableMedia[ArtistMerges.domain]!)
            .resolve()['fictionjunction, lisa'],
        'LiSA',
      );

      const newMerge = {
        'target': 'Artist',
        'aliases': ['Other Artist'],
      };
      phone.portableMedia[ArtistMerges.domain]![newId] = newMerge;
      await phone.save();
      desktop.portableMedia[ArtistMerges.domain]!.remove(oldId);
      await desktop.save();
      await second.sync();
      await first.sync();
      await second.sync();
      await login(fresh);
      for (final settings in [desktop, phone, third]) {
        expect(settings.portableMedia[ArtistMerges.domain], {newId: newMerge});
      }
      expect(first.queued, 0);
      expect(second.queued, 0);
      expect(
        worker.pages.any(
          (row) =>
              row['operation'] == 'delete' &&
              (row['payload']['path'] as List).last ==
                  PortableContent.key(ArtistMerges.domain, oldId),
        ),
        isTrue,
      );
    },
  );

  test(
    'artist merges sync on already linked devices, including multi-part names',
    () async {
      const id = '1796716199570002-0000000000000003';
      final (origin, first) = device('large-artist-origin');
      final (target, second) = device('large-artist-target');
      await login(first);
      await login(second);
      final random = Random(930);
      final merge = {
        'target': 'Artist',
        'aliases': List.generate(
          40,
          (_) => String.fromCharCodes(
            List.generate(200, (_) => 0x4e00 + random.nextInt(0x4fff)),
          ),
        ),
      };
      origin.portableMedia[ArtistMerges.domain] = {id: merge};
      await origin.save();
      worker.offline = true;
      await first.sync();
      expect(first.queued, greaterThan(0));
      expect(target.portableMedia[ArtistMerges.domain], isNull);
      worker.offline = false;
      await first.sync();
      await second.sync();
      expect(target.portableMedia[ArtistMerges.domain]?[id], merge);
      final key = PortableContent.key(ArtistMerges.domain, id);
      expect(
        (target.portableMedia['content']![key] as Map)['parts'],
        greaterThan(1),
      );
      final restored = AppSettings(target.file);
      await restored.load();
      expect(restored.portableMedia[ArtistMerges.domain]?[id], merge);
    },
  );

  test('upgrade applies stored artist manifests and does not revive known deletions', () {
    const deleted = '1796716199570000-0000000000000001';
    const received = '1796716199570001-0000000000000002';
    const merge = {
      'target': 'LiSA',
      'aliases': ['FictionJunction, LiSA'],
    };
    final settings = MemorySettings();
    settings.portableMedia[ArtistMerges.domain] = {deleted: merge};
    settings.portableMedia['syncCoverageView'] = {'_initialized': true};
    final replica = MergeReplica(account: 'member', device: 'fixture');
    final deletedKey = PortableContent.key(ArtistMerges.domain, deleted);
    final receivedKey = PortableContent.key(ArtistMerges.domain, received);
    replica.versions[MergeField(['portable', 'content', deletedKey], null).id] =
        2;
    PortableContent(settings).stageBounded(
      receivedKey,
      utf8.encode(jsonEncode(['${ArtistMerges.domain}:$received', merge])),
      ArtistMerges.maxSyncBytes,
    );
    SyncCoverage(settings).capture(replica);
    expect(settings.portableMedia[ArtistMerges.domain], {received: merge});
    expect(settings.portableMedia['content']!.containsKey(deletedKey), isFalse);
  });

  test(
    'idle sync skips empty pulls and batches ongoing playback totals',
    () async {
      final (settings, sync) = device('playback');
      await login(sync);
      worker.requests.clear();
      await sync.sync();
      expect(worker.requests, ['/v1/sync/status']);

      final now = DateTime(2026, 12, 7, 12);
      settings.listening.record(track, 5000, 1, now);
      worker.duringPush = () async {
        settings.listening.record(track, 5000, 0, now);
        await settings.save();
      };
      worker.requests.clear();
      await sync.sync();
      expect(worker.requests, [
        '/v1/sync/status',
        '/v1/sync/push',
        '/v1/sync/pull',
      ]);
      expect(sync.queued, 2);
      expect(settings.listening.milliseconds, 10000);

      worker.duringPush = null;
      worker.requests.clear();
      await sync.sync();
      expect(worker.requests, [
        '/v1/sync/status',
        '/v1/sync/push',
        '/v1/sync/pull',
      ]);
      expect(sync.queued, 0);
      expect(
        worker.pages
            .where(
              (change) =>
                  (change['payload']?['path'] as List?)?.first == 'listenTrack',
            )
            .map((change) => change['payload']['value']['milliseconds']),
        [5000, 10000],
      );
    },
  );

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

  test('Telegram setup arrives encrypted', () async {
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
    final (_, one) = device('left', telegram: sourceTelegram);
    final (target, two) = device('right', telegram: targetTelegram);
    await login(one);
    await login(two);
    await one.sync();
    expect(targetTelegram.suggestedProfile?.toJson(), profile.toJson());
    expect(targetTelegram.ready, isFalse);
    final wire = jsonEncode(worker.pages);
    expect(wire, isNot(contains(profile.apiHash)));
    expect(wire, isNot(contains(profile.phone)));
    expect(await target.file.readAsString(), isNot(contains(profile.apiHash)));
    await two.signOut();
    expect(targetTelegram.suggestedProfile, isNull);
  });

  test(
    'offline files stay local and old download selections are ignored',
    () async {
      List<MergeField> legacySelection(AppSettings settings, String name) {
        final id = PortableContent.key('appPreference', name);
        PortableContent(settings)
            .stageSmall(id, utf8.encode(jsonEncode([name, true])));
        final header = settings.portableMedia['content']![id] as Json;
        final part = '${header['digest']}:0';
        return [
          MergeField(['portable', 'content', id], header),
          MergeField([
            'portable',
            'contentPart',
            part,
          ], settings.portableMedia['contentPart']![part]),
        ];
      }

      // A previously deployed client can leave choices in the cloud history.
      final oldCloud = AppSettings(File('${root.path}/old-cloud.json'));
      final remoteFields = legacySelection(
        oldCloud,
        'offline:video:${another.id}',
      );
      await worker.requestJson(
        'POST',
        url.replace(path: '/v1/sync/push'),
        token: 'older-client',
        payload: jsonEncode({
          'operations': [
            for (final field in remoteFields) MergeEdit(field, 1).request(0),
          ],
        }),
      );

      // An upgrade also needs to discard selections queued while offline.
      final localSettings = AppSettings(File('${root.path}/local.json'));
      final name = 'offline:music:${track.id}';
      localSettings.portableMedia['offlinePlan'] = {name: true};
      final localFields = legacySelection(localSettings, name);
      final replica = MergeReplica(
        account: mergeId([url.origin, 'member']),
        device: 'upgrading-client',
      );
      for (final field in localFields) {
        replica.edit(field);
        replica.observed[field.id] = field.fingerprint;
      }
      localSettings.syncState['mergeJournalV1'] = replica.toJson();

      final source = _Telegram(
        Directory('${root.path}/td-source'),
        _Vault(File('${root.path}/td-source.vault')),
        null,
      );
      final media = await File('${root.path}/media').writeAsBytes([1, 2, 3]);
      await source.offline.save(
        track,
        video: false,
        download: (copy, _) => copy(media),
      );
      final (_, sender) = device(
        'sender',
        telegram: source,
        savedSettings: localSettings,
      );
      expect(sender.queued, 0);
      await login(sender);
      final localIds = localFields.map((field) => field.id.split(':').last);
      expect(
        worker.pages
            .map((change) => change['entityId'])
            .toSet()
            .intersection(localIds.toSet()),
        isEmpty,
      );
      expect(localSettings.portableMedia['offlinePlan'], isNull);
      final existing = await source.offline.uri(track.id, video: false);
      expect(await File.fromUri(existing!).readAsBytes(), [1, 2, 3]);

      final transport = FakeTd();
      final target = TelegramService(
        Directory('${root.path}/td-target'),
        _Vault(File('${root.path}/td-target.vault')),
        transport: transport,
      )..state = 'authorizationStateReady';
      addTearDown(target.shutdown);
      final (targetSettings, receiver) = device('receiver', telegram: target);
      await login(receiver);
      expect(targetSettings.portableMedia['offlinePlan'], isNull);
      final syncedChanges = worker.pages.length;

      await source.offline.save(
        another,
        video: true,
        download: (copy, _) => copy(media),
      );
      await source.offline.remove(track.id, video: false);
      await sender.sync();
      await receiver.sync();
      expect(worker.pages, hasLength(syncedChanges));
      expect(source.offline.contains(another.id, video: true), isTrue);
      expect(target.offline.count(video: false), 0);
      expect(target.offline.count(video: true), 0);
      expect(
        transport.requests.where((call) => call['@type'] == 'getMessage'),
        isEmpty,
      );
    },
  );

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
    'TMDB sync migrates old tokens, encrypts updates and preserves removals',
    () async {
      const original = 'initial.tmdb.token';
      const updated = 'updated.tmdb.token';
      final leftVault = _Vault(File('${root.path}/left-tmdb'), {
        'token': original,
      });
      final rightVault = _Vault(File('${root.path}/right-tmdb'));
      final left = ChannelMetadataRepository(root, tmdbVault: leftVault);
      final right = ChannelMetadataRepository(root, tmdbVault: rightVault);
      addTearDown(left.close);
      addTearDown(right.close);
      await left.loadTmdbToken();
      await right.loadTmdbToken();
      final (firstSettings, first) = device('left', metadata: left);
      final (secondSettings, second) = device('right', metadata: right);

      await login(first);
      await login(second);
      expect(second.tmdbStatus, isNull);
      expect(rightVault.value['token'], original);
      expect(right.tmdbConfigured, isTrue);

      await right.saveTmdbToken(updated);
      await second.sync();
      await first.sync();
      expect(leftVault.value['token'], updated);
      expect(left.tmdbCredential, right.tmdbCredential);
      for (final data in [
        worker.pages,
        firstSettings.toJson(),
        secondSettings.toJson(),
      ]) {
        final encoded = jsonEncode(data);
        expect(encoded, isNot(contains(original)));
        expect(encoded, isNot(contains(updated)));
      }

      worker.offline = true;
      await left.saveTmdbToken('');
      await first.sync();
      worker.offline = false;
      await first.sync();
      await second.sync();
      expect(right.tmdbConfigured, isFalse);
      expect(rightVault.value.containsKey('token'), isFalse);
      expect(rightVault.value['updatedAt'], greaterThan(0));

      final oldVault = _Vault(File('${root.path}/old-tmdb'), {
        'token': original,
      });
      final oldDevice = ChannelMetadataRepository(root, tmdbVault: oldVault);
      addTearDown(oldDevice.close);
      await oldDevice.loadTmdbToken();
      final (_, third) = device('old', metadata: oldDevice);
      await login(third);
      expect(oldDevice.tmdbConfigured, isFalse);
      expect(oldVault.value['updatedAt'], rightVault.value['updatedAt']);
    },
  );

  test(
    'a different encryption passphrase cannot read or replace the TMDB token',
    () async {
      final leftVault = _Vault(File('${root.path}/left-tmdb'), {
        'token': 'original.tmdb.token',
      });
      final rightVault = _Vault(File('${root.path}/right-tmdb'));
      final left = ChannelMetadataRepository(root, tmdbVault: leftVault);
      final right = ChannelMetadataRepository(root, tmdbVault: rightVault);
      addTearDown(left.close);
      addTearDown(right.close);
      await left.loadTmdbToken();
      final (_, first) = device('left', metadata: left);
      final (settings, second) = device('right', metadata: right);
      await login(first);

      await right.saveTmdbToken('different.tmdb.token');
      await login(second, 'different sync passphrase');
      expect(second.tmdbStatus, contains('could not be opened'));
      expect(rightVault.value['token'], 'different.tmdb.token');
      settings.favoriteIds.add(track.id);
      await second.sync();
      await first.sync();
      expect(leftVault.value['token'], 'original.tmdb.token');
    },
  );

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
