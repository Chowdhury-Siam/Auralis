import 'dart:io';

import 'package:auralis/library_content.dart';
import 'package:auralis/models.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:auralis/video_catalogue.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';
import 'library_phase4_benchmark_test.dart' show median, videos;
import 'library_phase4_test.dart' show projectionRules;

final _enabled = Platform.environment['AURALIS_PHASE5_BENCHMARK'] == '1';

void main() {
  test(
    'cached Video collection restore, first query and repeated queries',
    () async {
      final folder = await Directory.systemTemp.createTemp(
        'auralis-collections',
      );
      addTearDown(() => folder.delete(recursive: true));
      const channel = 12;
      final edits = VideoCatalogueEdits(
        PortableContent(MemorySettings()),
        channel,
      )..setMode(VideoChannelMode.mixedMedia);
      final wire = edits.workerEdits();
      final rules = projectionRules(edits);
      for (final size in [5000, 10000, 50000]) {
        final tracks = videos(size);
        final db = '${folder.path}/$size.sqlite3';
        final seed = VideoCatalogueEngine(channel);
        final writes = <int>[];
        try {
          expect(await seed.update(upserts: tracks, edits: wire), isNotNull);
          for (var trial = 0; trial < 5; trial++) {
            final target = trial == 0
                ? db
                : '${folder.path}/$size-$trial.sqlite3';
            final write = Stopwatch()..start();
            expect(await seed.saveCatalogue(target, rules), isTrue);
            if (trial > 0) writes.add(write.elapsedMicroseconds);
          }
        } finally {
          seed.close();
        }
        final restore = <int>[];
        final initial = <int>[];
        final warm = <int>[];
        final paged = <int>[];
        final selected = <int>[];
        for (var trial = 0; trial < 7; trial++) {
          final engine = VideoCatalogueEngine(channel);
          try {
            final watch = Stopwatch()..start();
            expect(await engine.hasSavedCatalogue(db, rules), isTrue);
            expect(
              await engine.restoreCatalogue(db, rules, tracks, wire),
              isNotNull,
            );
            if (trial > 0) restore.add(watch.elapsedMicroseconds);
            Future<List<String>?> order(String query) => engine.order((
              sort: 'newest',
              filter: CatalogueType.anime,
              query: query,
              titles: const {},
              progress: const {},
            ));
            watch.reset();
            final first = await order('beaconaaawood s01e17');
            if (trial > 0) initial.add(watch.elapsedMicroseconds);
            expect(first, hasLength(1));

            // Let the background in-memory index prepare after a sequence
            // of queries. The first search above measures a fresh worker.
            await order('beaconaaawood s01e18');
            await order('beaconaaawood s01e19');
            await Future<void>.delayed(const Duration(milliseconds: 350));
            for (var i = 1; i <= 20; i++) {
              watch.reset();
              final result = await order('s01e$i');
              if (trial > 0) warm.add(watch.elapsedMicroseconds);
              expect(result, hasLength(size ~/ 20));
            }
          } finally {
            engine.close();
          }
        }
        for (var trial = 0; trial < 7; trial++) {
          final engine = VideoCatalogueEngine(channel);
          try {
            final watch = Stopwatch()..start();
            expect(await engine.hasSavedCatalogue(db, rules), isTrue);
            if (await engine.openCatalogue(db, rules, tracks, wire) == null) {
              break;
            }
            final first = (await engine.catalogueWindow((
              sort: 'title',
              filter: null,
              query: '',
              titles: const {},
              progress: const {},
            ), 0))!;
            if (trial > 0) paged.add(watch.elapsedMicroseconds);
            expect(first.$1, size ~/ 20);
            expect(first.$2, hasLength(VideoCatalogueEngine.pageSize));
            watch.reset();
            final collection = (await engine.collection(first.$2.first))!;
            if (trial > 0) selected.add(watch.elapsedMicroseconds);
            expect(collection.groups.single.entries, hasLength(20));
          } finally {
            engine.close();
          }
        }
        stdout.writeln(
          'catalogue $size save_us=${median(writes)} '
          'restore_us=${median(restore)} first_query_us=${median(initial)} '
          'warm_query_us=${median(warm)}'
          '${paged.isEmpty ? '' : ' paged_open_us=${median(paged)} first_members_us=${median(selected)}'}',
        );
      }
    },
    skip: !_enabled,
    timeout: const Timeout(Duration(minutes: 6)),
  );

  test('offline save from an immediately completed TDLib reply', () async {
    final root = await Directory.systemTemp.createTemp('auralis-bench-offline');
    addTearDown(() => root.delete(recursive: true));
    final times = <int>[];
    final polls = <int>[];
    for (var trial = 0; trial < 7; trial++) {
      final directory = await root.createTemp('trial-');
      final media = await File('${directory.path}/source')
          .writeAsBytes(List<int>.filled(128 * 1024, 7));
      final completed = {
        'local': {'path': media.path, 'is_downloading_completed': true},
      };
      var requested = false;
      var count = 0;
      final td = FakeTd()
        ..onRequest = (call) async {
          if (call['@type'] == 'downloadFile') {
            requested = true;
            return completed;
          }
          if (call['@type'] == 'getFile') {
            count++;
            if (requested) return completed;
          }
          return {};
        };
      final service = TelegramService(directory, MemoryVault(), transport: td)
        ..state = 'authorizationStateReady';
      const track = Track(
        id: '12:24',
        title: 'Fixture',
        artist: '',
        source: 'Offline',
        fileId: 11,
        size: 128 * 1024,
      );
      try {
        final clock = Stopwatch()..start();
        await service.saveOffline(track, video: false);
        clock.stop();
        final uri = service.offline.availableUri(track.id, video: false)!;
        expect(await File.fromUri(uri).length(), track.size);
        if (trial > 0) {
          times.add(clock.elapsedMicroseconds);
          polls.add(count);
        }
      } finally {
        await service.shutdown();
      }
    }
    stdout.writeln(
      'offline completion_us=${median(times)} get_file_calls=${median(polls)}',
    );
  }, skip: !_enabled);
}
