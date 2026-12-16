import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:auralis/models.dart';
import 'package:auralis/native/core.dart';
import 'package:auralis/player.dart';
import 'package:auralis/storage.dart';
import 'package:auralis/sync/merge_replica.dart';
import 'package:auralis/telegram/library_index_cache.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

void main() {
  final supportsApplication = NativeApplication.open();
  final hasApplication = supportsApplication != null;
  final hasProduction = supportsApplication?.supportsProduction ?? false;
  supportsApplication?.close();

  test(
    'Rust preferences survive projection lag and import a downgrade edit',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'auralis-preference-upgrade',
      );
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/settings.json');
      final database = '${root.path}/application.sqlite3';
      final legacy = AppSettings(file)..volume = 21;
      await legacy.save();

      var app = NativeApplication.open(storage: database)!;
      addTearDown(() => app.close());
      final imported = AppSettings(file, application: app);
      await imported.load();
      expect(imported.volume, 21);
      await imported.save();
      // Model a native preference update followed by an exit before the mirror.
      app.command({'op': 'set_volume', 'volume': 42});
      app.close();

      app = NativeApplication.open(storage: database)!;
      final recovered = AppSettings(file, application: app);
      await recovered.load();
      expect(recovered.volume, 42);
      final downgraded = AppSettings(file)..volume = 13;
      await downgraded.save();
      await recovered.load();
      expect(recovered.volume, 13);
      expect(app.query({'op': 'preferences'})?['volume'], 13);
    },
    skip: !hasProduction,
  );

  test(
    'Scheduler reserves streaming capacity and cancels on account switch',
    () async {
      final core = NativeApplication.open()!;
      addTearDown(core.close);
      final jobs = core.jobs;
      final release = Completer<void>();
      final running = Completer<void>();
      var started = 0;
      final background = List.generate(
        7,
        (i) => jobs.run(ApplicationJobKind.metadata, () async {
          if (++started == 6) running.complete();
          await release.future;
          return i;
        }),
      );
      final cancelled = Future.wait([
        for (final request in background)
          expectLater(request, throwsA(isA<ApplicationJobCancelled>())),
      ]);
      await running.future;
      expect(started, 6);
      expect(await jobs.run(ApplicationJobKind.stream, () async => 73), 73);
      final oldGeneration = core.generation;
      final transition = core.events.firstWhere(
        (event) => event.generation > oldGeneration,
      );
      core.command({'op': 'set_telegram_account', 'account': 'b'});
      await cancelled;
      expect((await transition).change['telegram_account'], 'b');
      expect(started, 6);
      release.complete();
      expect(await jobs.run(ApplicationJobKind.artwork, () async => 20), 20);
    },
    skip: !hasProduction,
  );

  test('An old loopback capability is revoked when Telegram changes', () async {
    final core = NativeApplication.open()!;
    addTearDown(core.close);
    core.command({'op': 'set_telegram_account', 'account': 'a'});
    var calls = 0;
    final proxy = TelegramStreamProxy((_) async {
      calls++;
      return {};
    }, jobs: core.jobs);
    addTearDown(proxy.close);
    const track = Track(
      id: '-1:1',
      title: 'Song',
      artist: 'A',
      source: 'Test',
      fileId: 4,
      size: 256,
    );
    final old = await proxy.uri(track);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    var response = await (await client.headUrl(old)).close();
    expect(response.statusCode, HttpStatus.ok);
    await response.drain<void>();
    core.command({'op': 'set_telegram_account', 'account': 'b'});
    response = await (await client.getUrl(old)).close();
    expect(response.statusCode, HttpStatus.forbidden);
    await response.drain<void>();
    expect(calls, 0);
  }, skip: !hasProduction);

  test(
    'Legacy sync checkpoints preserve deletes and receipt ids across reopen',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'auralis-replica-upgrade',
      );
      addTearDown(() => root.delete(recursive: true));
      final database = '${root.path}/application.sqlite3';
      var core = NativeApplication.open(storage: database)!;
      addTearDown(() => core.close());
      final replica = MergeReplica(
        account: mergeId('worker-a'),
        device: mergeNonce(),
      );
      final setting = MergeField(['favorite', '-1:8'], true);
      replica.edit(setting);
      final initial = replica.copy();
      final revision = replica.checkpoint(core)!;
      expect(revision, 1);
      replica.edit(setting, deleted: true);
      final id = replica.pending[setting.id]!.opId;
      final query = {
        'op': 'sync_checkpoint_page',
        'account': replica.account,
        'device': replica.device,
        'limit': 10,
      };
      expect(
        replica.checkpoint(core, previous: initial, revision: revision),
        2,
      );
      core.close();
      core = NativeApplication.open(storage: database)!;
      final rows = core.query(query)!['records'] as List;
      expect(rows.single['field'], isNull);
      expect(rows.single['pending']['operationId'], id);
      expect(rows.single['pending']['operation'], 'delete');
      expect(core.query({...query, 'device': 'wrong-device'}), isNull);
      expect(
        initial.checkpoint(core, previous: replica, revision: revision),
        isNull,
      );
    },
    skip: !hasProduction,
  );

  test('Flutter queue and settings use the Rust application handle', () async {
    final root = await Directory.systemTemp.createTemp('auralis-app-test');
    final core = NativeApplication.open()!;
    addTearDown(() async {
      core.close();
      await root.delete(recursive: true);
    });
    final settings = AppSettings(
      File('${root.path}/settings.json'),
      application: core,
    );
    final player = PlayerController(
      FakeAudio(),
      TelegramStreamProxy((_) async => {}),
      settings,
    );
    addTearDown(player.shutdown);
    final first = Track(
      id: '-1:10',
      title: 'A',
      artist: 'Band',
      source: 'Channel',
    );
    final second = Track(
      id: '-1:11',
      title: 'B',
      artist: 'Band',
      source: 'Channel',
    );
    player.enqueue(first);
    player.enqueue(second);
    player.playNext(second);
    player.reorder(0, 2);
    final queue = core.query({'op': 'queue', 'offset': 0, 'limit': 8})!;
    expect(queue['ids'], player.queue.map((track) => track.id).toList());
    expect(queue['selected'], isNull);
    await player.setVolume(27);
    expect(core.query({'op': 'preferences'})?['volume'], 27);
    final legacy = AppSettings(settings.file);
    await legacy.load();
    expect(legacy.volume, 27);
  }, skip: !hasApplication);

  test('Flutter reads the shared Library window lease', () async {
    final root = await Directory.systemTemp.createTemp('auralis-app-library');
    final core = NativeApplication.open()!;
    addTearDown(() async {
      core.close();
      await root.delete(recursive: true);
    });
    final cache = LibraryIndexCache(root, application: core);
    final tracks = [
      for (var i = 0; i < 525; i++)
        Track(
          id: '-1:$i',
          title: 'Track $i',
          artist: 'Band',
          source: 'Channel',
        ),
    ];
    await cache.writeMusic([MusicChat(-1, 'Channel')], tracks);
    final pages = await cache.musicPages([MusicChat(-1, 'Channel')]).toList();
    expect(pages.map((page) => page.offset), [0, 512]);
    expect(
      pages.expand((page) => page.tracks).map((track) => track.id),
      tracks.map((track) => track.id),
    );
  }, skip: !hasApplication);

  test(
    'Rust and Dart reconcile repeated Worker records and counter maxima',
    () {
      final core = NativeApplication.open()!;
      addTearDown(core.close);
      final device = 'device-local-0001';
      final replica = MergeReplica(account: 'account', device: device);
      final setting = MergeField([
        'preference',
        'translationDirection',
      ], 'en:ja');
      final listening = MergeField(
        ['listenTrack', '-1:9', device],
        {'milliseconds': 49, 'plays': 3, 'lastListened': '2025-01-02'},
      );
      replica.edit(setting);
      replica.edit(listening);
      Map<String, Object?> incoming(MergeField field, int seq, int version) => {
        'sequence': seq,
        'version': version,
        'deviceId': 'device-remote-001',
        'operationId': 'operation-remote-$seq',
        'operation': 'upsert',
        'entityType': 'merge',
        'entityId': field.id.substring('merge:'.length),
        'payload': {'path': field.path, 'value': field.value, 'editedAt': seq},
      };
      final page = {
        'ok': true,
        'cursor': 9,
        'hasMore': false,
        'changes': [
          incoming(MergeField(setting.path, 'auto:ja'), 7, 1),
          incoming(
            MergeField(listening.path, {'milliseconds': 90, 'plays': 1}),
            8,
            1,
          ),
          incoming(MergeField(setting.path, 'englishJapanese'), 9, 2),
        ],
      };
      final native = replica.copy();
      final legacy = replica.copy();
      final dartChanges = legacy.receive(page, (_, _) {});
      final rustChanges = native.receive(page, (_, _) {}, application: core);
      expect(rustChanges, dartChanges);
      expect(native.cursor, legacy.cursor);
      expect(native.versions, legacy.versions);
      expect(
        native.records.map((id, field) => MapEntry(id, field.toJson())),
        legacy.records.map((id, field) => MapEntry(id, field.toJson())),
      );
      expect(native.pending.keys, legacy.pending.keys);
      expect(native.pending[listening.id]?.field.value, {
        'milliseconds': 90,
        'plays': 3,
        'lastListened': '2025-01-02',
      });
      final previous = native.toJson();
      expect(
        () => native.receive(
          {...page, 'cursor': 10},
          (_, _) {},
          application: core,
        ),
        throwsFormatException,
      );
      expect(native.toJson(), previous);
    },
    skip: !hasApplication,
  );

  test('restoring large Music queues matches ordered identity removal', () {
    final random = Random(19);
    final tracks = List.generate(300, (_) => Object());
    for (var trial = 0; trial < 20; trial++) {
      final current = List.generate(500, (_) => tracks[random.nextInt(250)]);
      final saved = List.generate(400, (_) => tracks[random.nextInt(300)]);
      final unmatched = [...current];
      final expected = <Object>[];
      for (final item in saved) {
        final index = unmatched.indexWhere((entry) => identical(entry, item));
        if (index >= 0) expected.add(unmatched.removeAt(index));
      }
      expect(restoreQueueOrder(current, saved), [...expected, ...unmatched]);
    }
  });

  test('room clock and drift keep existing seek boundaries', () {
    const end = Duration(milliseconds: 1000);
    expect(roomPlaybackPosition(900, 200, 400, end, playing: true), end);
    expect(
      roomPlaybackPosition(900, 200, 400, end, playing: false),
      const Duration(milliseconds: 900),
    );
    expect(
      roomPlaybackPosition(900, 200, 100, end, playing: true),
      const Duration(milliseconds: 900),
    );
    expect(
      roomPlaybackPosition(0, 0, 100000000, Duration.zero, playing: true),
      const Duration(days: 1),
    );

    for (final changed in [false, true]) {
      for (final buffering in [false, true]) {
        for (final completed in [false, true]) {
          for (final since in [1999, 2000]) {
            for (final drift in [180999, 181000, 650999, 651000]) {
              final expected =
                  !buffering &&
                      !completed &&
                      (changed || since >= 2000) &&
                      drift ~/ 1000 > (changed ? 180 : 650)
                  ? RoomCorrection.drift
                  : completed && changed
                  ? RoomCorrection.completed
                  : RoomCorrection.none;
              expect(
                roomPlaybackCorrection(
                  Duration(microseconds: drift),
                  Duration.zero,
                  end,
                  since,
                  changed: changed,
                  buffering: buffering,
                  completed: completed,
                ),
                expected,
              );
            }
          }
        }
      }
    }
  });

  test(
    'ordinary sync conflicts preserve pending delete and timestamp rules',
    () {
      for (var flags = 0; flags < 32; flags++) {
        final seed = flags & 1 != 0;
        final same = flags & 2 != 0;
        final remoteDelete = flags & 4 != 0;
        final localDelete = flags & 8 != 0;
        final actorTie = flags & 16 != 0;
        for (final time in [9, 10, 11]) {
          expect(
            keepLocalSyncEdit(
              time,
              10,
              seed: seed,
              sameDevice: same,
              remoteDeleted: remoteDelete,
              localDeleted: localDelete,
              deviceAfterActor: actorTie,
            ),
            !seed &&
                (same ||
                    (!remoteDelete &&
                        (localDelete ||
                            time > 10 ||
                            (time == 10 && actorTie)))),
          );
        }
      }
    },
  );
}
