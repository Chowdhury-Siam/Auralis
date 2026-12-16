import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:auralis/channel_metadata.dart';
import 'package:auralis/native/core.dart';
import 'package:auralis/telegram/library_index_cache.dart';
import 'package:flutter_test/flutter_test.dart';

final _enabled = Platform.environment['AURALIS_PHASE3_BENCHMARK'] == '1';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Phase 3 restore, incremental writes, metadata and cached artwork',
    () async {
      final core = NativeCore.instance!;
      final baseline = NativeCore.open(
        Platform.environment['AURALIS_PHASE2_CORE_PATH']!,
      )!;
      final root = await Directory.systemTemp.createTemp(
        'auralis-phase3-bench-',
      );
      addTearDown(() => root.delete(recursive: true));
      for (final count in [5000, 10000, 50000]) {
        final dir = await Directory('${root.path}/$count').create();
        final db = '${dir.path}/snapshots.sqlite3';
        final legacy = '${dir.path}/phase2.sqlite3';
        final cache = LibraryIndexCache(dir);
        final records = [
          for (var i = 0; i < count; i++)
            {
              'id': '41:$i',
              'title': 'Archive 青 Series ${i % 300}',
              'artist': '',
              'source': 'Channel',
              'mime': 'video/mp4',
              'date': 1700000000 + i,
              'size': 50123232,
              'duration': 122000,
              'filename': 'Archive Series S${i % 8 + 1} E${i % 130}.mp4',
              'caption': 'Fixture caption ${i % 200} 🎵',
              'file': i + 1,
            },
        ];
        Uint8List payload() => utf8.encode(
          jsonEncode({'version': 1, 'title': 'Archive', 'tracks': records}),
        );
        final seed = payload();
        expect(core.writeMedia(db, 'video-41', 0, seed), isTrue);
        expect(baseline.writeMedia(legacy, 'video-41', 0, seed), isTrue);

        Future<(int, int)> before() async {
          final clock = Stopwatch()..start();
          final snapshot = (await cache.readVideo(41))!;
          return (clock.elapsedMicroseconds, snapshot.tracks.length);
        }

        Future<(int, int)> after() async {
          final clock = Stopwatch()..start();
          int? first;
          var tracks = 0;
          await for (final page in cache.videoPages(41)) {
            first ??= clock.elapsedMicroseconds;
            tracks += page.tracks.length;
          }
          return (first!, tracks);
        }

        final restores = [<(int, int, int)>[], <(int, int, int)>[]];
        for (var trial = 0; trial < 4; trial++) {
          for (final mode in trial.isEven ? [0, 1] : [1, 0]) {
            final rss = ProcessInfo.currentRss;
            var peak = rss;
            final sampling = Timer.periodic(const Duration(milliseconds: 1), (
              _,
            ) {
              final value = ProcessInfo.currentRss;
              if (value > peak) peak = value;
            });
            final clock = Stopwatch()..start();
            final (first, received) = await (mode == 0 ? before() : after());
            sampling.cancel();
            expect(received, count);
            if (trial != 0) {
              restores[mode].add((
                first,
                clock.elapsedMicroseconds,
                peak - rss,
              ));
            }
          }
        }
        int median(List<int> values) => (values..sort())[values.length ~/ 2];
        for (final (mode, values) in restores.indexed) {
          stdout.writeln(
            '$count restore ${mode == 0 ? "mirror" : "cursor"} '
            'first_us=${median(values.map((r) => r.$1).toList())} '
            'full_us=${median(values.map((r) => r.$2).toList())} '
            'peak_rss_delta_bytes=${median(values.map((r) => r.$3).toList())}',
          );
        }

        final updates = [<int>[], <int>[]];
        for (var trial = 0; trial < 4; trial++) {
          records[count ~/ 2]['caption'] = 'One updated row $trial';
          final bytes = payload();
          for (final mode in trial.isEven ? [0, 1] : [1, 0]) {
            final clock = Stopwatch()..start();
            final result = mode == 0
                ? baseline.writeMedia(legacy, 'video-41', 0, bytes)
                : core.writeMedia(db, 'video-41', 0, bytes);
            expect(result, isTrue);
            if (trial != 0) updates[mode].add(clock.elapsedMicroseconds);
          }
        }
        stdout.writeln(
          '$count changed row legacy_us=${median(updates[0])} '
          'native_delta_us=${median(updates[1])}',
        );

        final candidates = [
          for (var i = 0; i < count; i++)
            ChannelTitle(
              id: '$i',
              title: 'Archive 青 Series ${i % 300}',
              provider: i % 2 == 0 ? 'AniList' : 'TMDB',
              format: i % 2 == 0 ? 'TV' : 'TV series',
              year: 2020 + i % 5,
              aliases: ['Related Series ${i % 300}', 'Named Season ${i % 70}'],
            ),
        ];
        final scoring = [<int>[], <int>[]];
        for (var trial = 0; trial < 4; trial++) {
          List<String>? reference;
          for (final mode in trial.isEven ? [0, 1] : [1, 0]) {
            final clock = Stopwatch()..start();
            final ranked = ChannelTitleMatcher.ranked(
              'Archive 青 Series 11 Season 1',
              candidates,
              useNative: mode == 1,
            );
            final elapsed = clock.elapsedMicroseconds;
            final ids = ranked.map((title) => title.key).toList();
            if (reference != null) expect(ids, reference);
            reference = ids;
            if (trial != 0) scoring[mode].add(elapsed);
          }
        }
        stdout.writeln(
          '$count metadata legacy_us=${median(scoring[0])} '
          'native_us=${median(scoring[1])}',
        );

        final image = await File(
          'assets/branding/video-thumbnail-placeholder.webp',
        ).readAsBytes();
        final file = File('${dir.path}/artwork.webp');
        file.writeAsBytesSync(image, flush: true);
        final artwork = [<int>[], <int>[]];
        var checksum = 0;
        for (var trial = 0; trial < 4; trial++) {
          for (final mode in trial.isEven ? [0, 1] : [1, 0]) {
            final clock = Stopwatch()..start();
            for (var i = 0; i < 1000; i++) {
              checksum += mode == 0
                  ? file.readAsBytesSync().length
                  : core.readCacheFile(
                      file.path,
                      1024 * 1024,
                      (bytes) => bytes.length,
                    )!;
            }
            if (trial != 0) artwork[mode].add(clock.elapsedMicroseconds);
          }
        }
        expect(checksum, image.length * 8000);
        stdout.writeln(
          '$count library, cached artwork Dart_us_per_1000=${median(artwork[0])} '
          'Rust_us_per_1000=${median(artwork[1])}',
        );
      }
    },
    skip: !_enabled,
    timeout: const Timeout(Duration(minutes: 8)),
  );
}
