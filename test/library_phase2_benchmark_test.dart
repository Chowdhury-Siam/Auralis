import 'dart:io';

import 'package:auralis/library_content.dart';
import 'package:auralis/models.dart';
import 'package:auralis/storage.dart';
import 'package:auralis/video_catalogue.dart';
import 'package:flutter_test/flutter_test.dart';

String _letters(int value) => String.fromCharCodes([
  97 + value ~/ (26 * 26),
  97 + value ~/ 26 % 26,
  97 + value % 26,
]);

void main() {
  test(
    'compares native and Dart media identification at three library sizes',
    () async {
      for (final size in [5000, 10000, 50000]) {
        final tracks = [
          for (var i = 0; i < size; i++)
            Track(
              id: '513:$i',
              source: 'Archive',
              artist: '',
              title: 'Video $i',
              originalFilename: i % 8 == 0
                  ? 'Archive Chapter${_letters(i ~/ 20)} S02E${i % 20 + 1}-E22.mp4'
                  : '[SubsPlease] Archive Chapter${_letters(i ~/ 20)} S02E${i % 20 + 1} [1080p].mkv',
            ),
        ];
        List<(String?, String, int?, int?, String?)>? reference;
        final times = [<int>[], <int>[]];
        for (var trial = 0; trial < 3; trial++) {
          for (final mode in trial.isEven ? [false, true] : [true, false]) {
            final clock = Stopwatch()..start();
            final batch = await PreparedVideoCatalogueBatch.parse(
              tracks,
              useNative: mode,
            );
            final index = VideoCatalogueIndex(
              VideoCatalogueEdits(
                PortableContent(AppSettings(File('unused'))),
                513,
              ),
            )..addPrepared(batch);
            clock.stop();
            final records = [
              for (final track in tracks)
                if (index.entry(track.id) case final entry?)
                  (
                    index.groupId(track.id),
                    entry.type.name,
                    entry.season,
                    entry.episode,
                    entry.edition,
                  ),
            ];
            if (reference == null) {
              reference = records;
            } else if (records.length != size ||
                records.indexed.any((r) => r.$2 != reference![r.$1])) {
              fail('Catalogue facts differ at $size entries');
            }
            times[mode ? 1 : 0].add(clock.elapsedMilliseconds);
          }
        }
        for (final samples in times) {
          samples.sort();
        }
        stdout.writeln(
          '$size Video catalogue entries | median parse and group '
          'Dart=${times[0][1]} ms | native-assisted=${times[1][1]} ms',
        );
      }
    },
    timeout: const Timeout(Duration(minutes: 5)),
    skip: Platform.environment['AURALIS_LIBRARY_BENCHMARK'] != '1',
  );
}
