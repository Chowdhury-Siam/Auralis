import 'package:auralis/library_content.dart';
import 'package:auralis/models.dart';
import 'package:auralis/video_catalogue.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

List<Track> _fixture() => [
  for (var collection = 0; collection < 250; collection++)
    for (var episode = 1; episode <= 20; episode++)
      Track(
        id: '-100:${collection * 20 + episode}',
        title:
            'Archive ${String.fromCharCodes([65 + collection ~/ 26, 65 + collection % 26])} Tale S01E${episode.toString().padLeft(2, '0')} [1080p WEB-DL HEVC]',
        artist: '',
        source: 'Catalogue scale fixture',
      ),
];

void main() {
  test('indexes 5000 videos in Telegram-sized pages into 250 collections', () {
    final tracks = _fixture();
    final trials = <int>[];
    for (var trial = 0; trial < 4; trial++) {
      final index = VideoCatalogueIndex(
        VideoCatalogueEdits(PortableContent(MemorySettings()), -100),
      );
      final watch = Stopwatch()..start();
      for (var offset = 0; offset < tracks.length; offset += 40) {
        index.addAll(tracks.getRange(offset, offset + 40));
      }
      final groups = index.groups.toList();
      watch.stop();
      expect(groups, hasLength(250));
      expect(groups.every((group) => group.entries.length == 20), isTrue);
      expect(index.entries, hasLength(5000));
      if (trial > 0) trials.add(watch.elapsedMicroseconds);
    }
    trials.sort();
    debugPrint(
      'CATALOGUE workload 5000/250: median_us=${trials[1]} trials_us=$trials',
    );
  });
}
