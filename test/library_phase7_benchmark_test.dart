import 'dart:io';

import 'package:auralis/channel_metadata.dart';
import 'package:auralis/library_content.dart';
import 'package:auralis/video_catalogue.dart';
import 'package:auralis/video_playback_data.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';
import 'library_phase4_benchmark_test.dart' show median, videos;
import 'library_phase4_test.dart' show projectionRules;

void main() {
  test(
    'saved catalogue first poster page and fresh cache writes',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'auralis-poster-bench',
      );
      addTearDown(() => root.delete(recursive: true));
      final edits = VideoCatalogueEdits(PortableContent(MemorySettings()), 12)
        ..setMode(VideoChannelMode.mixedMedia);
      final wire = edits.workerEdits(), rules = projectionRules(edits);
      for (final count in [5000, 10000, 50000]) {
        final dataset = videos(count);
        final writes = <int>[], windows = <int>[], queues = <int>[];
        final snapshots = <int>[], deltas = <int>[];
        final dense = Platform.environment['AURALIS_PHASE9_BENCHMARK'] == '1';
        final tracks = {for (final track in dataset) track.id: track};
        final activity = (
          progress: {
            for (final track in dataset.where((t) => t.date % 41 == 0))
              track.id: 1.0,
          },
          watched: [
            for (final track in dataset.where((t) => t.date % 41 == 0))
              track.id,
          ],
        );
        const order = (
          sort: 'title',
          filter: null,
          query: '',
          titles: <String, ChannelTitle>{},
          progress: <String, double>{},
        );
        final writer = VideoCatalogueEngine(12);
        try {
          expect(await writer.update(upserts: dataset, edits: wire), isNotNull);
          for (var trial = 0; trial < 5; trial++) {
            final db = '${root.path}/$count-$trial.sqlite3';
            final clock = Stopwatch()..start();
            expect(await writer.saveCatalogue(db, rules), isTrue);
            if (trial > 0) writes.add(clock.elapsedMicroseconds);
            final reader = VideoCatalogueEngine(12);
            try {
              final header = (await reader.openCatalogue(
                db,
                rules,
                dataset,
                wire,
              ))!;
              clock.reset();
              if (header.hasPosters) {
                final page = (await reader.posterWindow(order, activity, 0))!;
                expect(page.$1, count ~/ 20);
                expect(page.$2, hasLength(32));
                expect(page.$2.every((poster) => poster.total == 20), isTrue);
              } else {
                final page = (await reader.catalogueWindow(order, 0))!;
                expect(page.$1, count ~/ 20);
                final groups = await Future.wait(
                  page.$2.map(reader.collection),
                );
                expect(groups, hasLength(32));
                expect(
                  groups.every(
                    (group) => group!.groups.single.entries.length == 20,
                  ),
                  isTrue,
                );
              }
              if (trial > 0) windows.add(clock.elapsedMicroseconds);
              if (dense && header.hasPosters) {
                final playback = VideoPlaybackData();
                for (final track in dataset.take(count * 9 ~/ 10)) {
                  playback.applySyncWatched(track.id, true);
                }
                const progressOrder = (
                  sort: 'progress',
                  filter: null,
                  query: '',
                  titles: <String, ChannelTitle>{},
                  progress: <String, double>{},
                );
                Future<VideoCataloguePosterWindow?> full() =>
                    reader.posterWindow(progressOrder, (
                      progress: playback.catalogueProgress(tracks),
                      watched: playback.catalogueWatched(tracks),
                    ), 0);
                await full();
                playback.applySyncWatched(dataset.first.id, false);
                clock.reset();
                final fullWindow = await full();
                if (trial > 0) snapshots.add(clock.elapsedMicroseconds);
                playback.applySyncWatched(dataset.first.id, true);
                await reader.activityWindow(
                  progressOrder,
                  playback,
                  tracks,
                  0,
                  0,
                );
                playback.applySyncWatched(dataset.first.id, false);
                clock.reset();
                final deltaWindow = await reader.activityWindow(
                  progressOrder,
                  playback,
                  tracks,
                  0,
                  0,
                );
                if (trial > 0) deltas.add(clock.elapsedMicroseconds);
                expect(deltaWindow?.$2, fullWindow?.$2);
              }
              final chosen = dataset.last.id;
              clock.reset();
              final group = header.hasPosters
                  ? (await reader.collectionForMedia(chosen))?.groups.single
                  : (await reader.materializeCatalogue())?.delta.groups
                        .firstWhere(
                          (group) => group.entries.any(
                            (entry) => entry.track.id == chosen,
                          ),
                        );
              if (trial > 0) queues.add(clock.elapsedMicroseconds);
              expect(group?.entries, hasLength(20));
            } finally {
              reader.close();
            }
          }
        } finally {
          writer.close();
        }
        stdout.writeln(
          'posters $count save_us=${median(writes)} page_us=${median(windows)} queue_us=${median(queues)}',
        );
        if (snapshots.isNotEmpty) {
          stdout.writeln(
            'activity $count full_us=${median(snapshots)} delta_us=${median(deltas)}',
          );
        }
      }
    },
    skip: Platform.environment['AURALIS_PHASE7_BENCHMARK'] != '1',
    timeout: const Timeout(Duration(minutes: 6)),
  );
}
