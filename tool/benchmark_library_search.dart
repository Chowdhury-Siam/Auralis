import 'dart:io';
import 'dart:math';

import 'package:auralis/library_search_cache.dart';

class Song {
  Song(this.id, this.title, this.artist, this.source);

  final int id;
  final String title, artist, source;

  String get searchText => '$title $artist $source'.toLowerCase();
}

int compareSongs(Song a, Song b) {
  final order = a.title.toLowerCase().compareTo(b.title.toLowerCase());
  return order == 0 ? a.id.compareTo(b.id) : order;
}

void main(List<String> arguments) {
  final cacheOnly = arguments.contains('--cache-only');
  final random = Random(37);
  final songs = [
    for (var i = 0; i < 10000; i++)
      Song(
        i,
        'Song ${random.nextInt(5000)}',
        'Artist ${i % 128}',
        'Channel ${i % 16}',
      ),
  ];
  const queries = ['', 'a', 'artist 1', 'artist 12', 'channel 2'];
  final cache = LibrarySearchCache<Song>((song) => song.searchText);
  List<Song> baseline(String query) =>
      songs.where((song) => song.searchText.contains(query)).toList()
        ..sort(compareSongs);
  List<Song> current(String query) => cache.select(
    songs,
    revision: 1,
    order: 'title',
    compare: compareSongs,
    query: query,
  );
  for (final query in queries) {
    final before = baseline(query), after = current(query);
    if (before.length != after.length ||
        before.indexed.any((entry) => !identical(entry.$2, after[entry.$1]))) {
      throw StateError('Different results for query "$query"');
    }
  }

  var checksum = 0;
  void benchmark(String scenario, List<String> input, int iterations) {
    final candidates = [
      if (!cacheOnly) ('reference', baseline),
      ('cache', current),
    ];
    final runs = [for (final _ in candidates) <double>[]];
    final order = [
      for (var index = 0; index < candidates.length; index++) index,
    ];
    for (var trial = 0; trial < 9; trial++) {
      for (final index in trial.isEven ? order : order.reversed) {
        final select = candidates[index].$2;
        final timer = Stopwatch()..start();
        for (var i = 0; i < iterations; i++) {
          final result = select(input[i % input.length]);
          checksum += result.length + (result.firstOrNull?.id ?? 0);
        }
        runs[index].add(timer.elapsedMicroseconds / iterations);
      }
    }
    for (final (index, times) in runs.indexed) {
      times.sort();
      stdout.writeln(
        '$scenario ${candidates[index].$1}: '
        'median ${times[4].toStringAsFixed(2)} µs/query, '
        'slowest trial mean ${times.last.toStringAsFixed(2)} µs/query',
      );
    }
  }

  benchmark('Warm list, unchanged filter', [''], 200);
  benchmark('Warm list, changing filter', queries, 200);
  benchmark('Progressive typing', [
    'artist 1',
    'artist 12',
    'artist 127',
    'artist 2',
    'artist 24',
    'artist 249',
  ], 700);
  stdout.writeln('checksum=$checksum');
}
