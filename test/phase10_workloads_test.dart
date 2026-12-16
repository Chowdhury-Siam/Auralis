import 'dart:io';

import 'package:auralis/lyrics.dart';
import 'package:auralis/models.dart';
import 'package:auralis/video_playback_data.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('offline timed lyrics and large Video queue setup', () {
    final lrc = [
      for (var i = 0; i < 512; i++)
        '[${i ~/ 60}:${(i % 60).toString().padLeft(2, '0')}]'
            '<${i ~/ 60}:${(i % 60).toString().padLeft(2, '0')}>あ'
            '<${i ~/ 60}:${(i % 60).toString().padLeft(2, '0')}.200>🎵',
    ].join('\n');
    final qrc = [
      for (var i = 0; i < 512; i++)
        '[${i * 1000},1000]あ(${i * 1000},200)🎵(${i * 1000 + 200},800)',
    ].join('\n');
    for (final (kind, input) in [('LRC', lrc), ('QRC', qrc)]) {
      var checked = 0;
      final ms = _median(() {
        final lines = Lyrics.parse(input).lines;
        checked += lines.length;
        if (lines.last.text != 'あ🎵' || lines.last.segments.length != 2) {
          throw StateError('Timed lyrics did not round trip');
        }
      });
      expect(checked, 512 * 12 * 15);
      stdout.writeln('$kind 512 lines median ${ms.toStringAsFixed(3)} ms');
    }
    for (final count in [5000, 10000, 50000]) {
      final tracks = [
        for (var i = 0; i < count; i++)
          Track(id: '-100:$i', title: 'Episode $i', artist: '', source: 'TV'),
      ];
      final index = count ~/ 2;
      final eager = _median(() {
        final wrapped = tracks.map(VideoSource.telegram).toList();
        final frozen = List<VideoSource>.unmodifiable(wrapped);
        final queue = List<VideoSource>.of(frozen);
        if (!identical(queue[index].telegram, tracks[index])) {
          throw StateError('Selection changed');
        }
      });
      final lazy = _median(() {
        final queue = VideoSessionQueue(VideoTrackQueue(tracks));
        if (!identical(queue[index].telegram, tracks[index])) {
          throw StateError('Selection changed');
        }
      });
      stdout.writeln(
        'Queue $count entries median '
        '${eager.toStringAsFixed(3)} → ${lazy.toStringAsFixed(3)} ms',
      );
    }
  }, skip: Platform.environment['AURALIS_FINAL_BENCHMARK'] != '1');
}

double _median(void Function() run) {
  const repetitions = 15;
  final samples = <double>[];
  for (var trial = 0; trial < 12; trial++) {
    final timer = Stopwatch()..start();
    for (var repeat = 0; repeat < repetitions; repeat++) {
      run();
    }
    samples.add(timer.elapsedMicroseconds / (1000 * repetitions));
  }
  final sorted = samples.skip(3).toList()..sort();
  return sorted[sorted.length ~/ 2];
}
