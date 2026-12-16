import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:auralis/library_search_cache.dart';
import 'package:auralis/models.dart';
import 'package:auralis/music_library_order.dart';
import 'package:auralis/native/core.dart';

const _queries = ['', 'source 1', '東京', 'artist 10', 'archive 18', 'missing'];

void main(List<String> args) {
  final core = args.length == 1 ? NativeCore.open(args.single) : null;
  if (core == null) {
    throw ArgumentError('Pass the absolute path to the Rust library.');
  }
  for (final size in [5000, 10000, 50000]) {
    final fixture = Random(2026);
    final tracks = [
      for (var i = 0; i < size; i++)
        Track(
          id: '54:$i',
          title:
              'Archive ${fixture.nextInt(size)} ${i % 7 == 0 ? '東京' : 'Live'}',
          artist: 'Artist ${i % 412}',
          source: 'Source ${i % 19}',
          date: i % 151 == 0 ? 0 : 20000 + fixture.nextInt(size),
          duration: Duration(milliseconds: i % 939 == 0 ? 0 : i + 145001),
        ),
    ];
    _music(core, tracks);
    _video(core, tracks);
    _storage(core, tracks);
  }
}

void _music(NativeCore core, List<Track> tracks) {
  final length = tracks.length;
  final setup = Stopwatch()..start();
  final index = core.openLibrary()!;
  if (!index.apply(upsert: musicOrderRows(tracks))) {
    throw StateError('Music upload failed');
  }
  setup.stop();
  try {
    final slots = {for (final (slot, track) in tracks.indexed) track.id: slot};
    final cache = LibrarySearchCache<Track>(
      (track) => '${track.title} ${track.artist} ${track.source}'.toLowerCase(),
    );
    List<int> dart(String query) => [
      for (final track in cache.select(
        tracks,
        revision: 1,
        order: LibrarySort.newest,
        compare: LibrarySort.newest.compare,
        query: query,
      ))
        slots[track.id]!,
    ];
    List<int> rust(String query) => index.select('newest', query, length)!;
    stdout.writeln(
      '$length music slots | native preparation=${setup.elapsedMicroseconds} µs',
    );
    _compareSearch('$length Music Library', dart, rust);
  } finally {
    index.close();
  }
}

void _video(NativeCore core, List<Track> tracks) {
  final groups = [
    for (var offset = 0; offset < tracks.length; offset += 10)
      tracks.sublist(offset, min(offset + 10, tracks.length)),
  ];
  final names = [
    for (final (i, group) in groups.indexed)
      '${group.first.title.toLowerCase()} $i',
  ];
  final docs = [
    for (final group in groups)
      [
        for (final track in group)
          '${track.title} ${track.artist} ${track.source}'.toLowerCase(),
      ],
  ];
  final entries = docs.expand((items) => items).toList();
  final flat = core.searchIndex(entries.length, entries)!;
  final setup = Stopwatch()..start();
  final index = core.openLibrary()!;
  final ok = index.apply(
    upsert: [
      for (final (i, group) in groups.indexed)
        {
          'slot': i,
          'id': 'c$i',
          'name': names[i],
          'kind': i % 3,
          'search': [names[i], ...docs[i]],
          'date': group.fold<int>(0, (value, track) => max(value, track.date)),
          'oldest': group.map((track) => track.date).reduce(min),
          'members': [for (final track in group) track.id],
        },
    ],
  );
  if (!ok) throw StateError('Video upload failed');
  setup.stop();
  try {
    List<int> phase1(String query) {
      final matched = query.isEmpty
          ? null
          : flat.withMatches(
              query,
              (matches) => {for (final slot in matches) slot ~/ 10},
            );
      return [
        for (var i = 0; i < groups.length; i++)
          if (query.isEmpty || names[i].contains(query) || matched!.contains(i))
            i,
      ]..sort((a, b) => names[a].compareTo(names[b]));
    }

    List<int> rust(String query) =>
        index.select('title', query, groups.length)!;
    stdout.writeln(
      '${tracks.length} video slots | native preparation=${setup.elapsedMicroseconds} µs',
    );
    _compareSearch(
      '${tracks.length} Video Library (Phase 1 baseline)',
      phase1,
      rust,
    );
  } finally {
    index.close();
    flat.close();
  }
}

void _storage(NativeCore core, List<Track> tracks) {
  final dir = Directory.systemTemp.createTempSync('auralis-media-bench-');
  try {
    final path = '${dir.path}/reviews.sqlite3';
    final payload = utf8.encode(
      jsonEncode({
        'version': 1,
        'title': 'Demo',
        'tracks': [
          for (final track in tracks)
            {
              'id': track.id,
              'title': track.title,
              'artist': track.artist,
              'source': track.source,
              'mime': track.mime,
              'date': track.date,
              'size': track.size,
              'duration': track.duration.inMilliseconds,
            },
        ],
      }),
    );
    if (!core.writeMedia(path, 'music', 0, payload)) {
      throw StateError('Could not seed SQLite');
    }
    List<dynamic>? decode(List<int> raw) =>
        (jsonDecode(utf8.decode(raw)) as Map)['tracks'] as List;
    final middle = tracks.length ~/ 2;
    List<String> legacy() => core.readSnapshot(
      path,
      'music',
      0,
      (raw) => [
        for (final row in decode(raw)!.skip(middle).take(100))
          row['id'] as String,
      ],
    )!;
    List<String> indexed() => core.readMedia(
      path,
      'music',
      0,
      middle,
      100,
      (raw) => [for (final row in decode(raw)!) row['id'] as String],
    )!;
    _equal(legacy(), indexed());
    _compare(
      '${tracks.length} stored rows, 100-row window',
      14,
      () => legacy().last.length,
      () => indexed().last.length,
    );
  } finally {
    dir.deleteSync(recursive: true);
  }
}

void _compareSearch(
  String label,
  List<int> Function(String) before,
  List<int> Function(String) after,
) {
  for (final query in _queries) {
    _equal(before(query), after(query));
  }
  var beforeIndex = 0, afterIndex = 0;
  int checksum(List<int> values) => values.length + (values.firstOrNull ?? 0);
  _compare(
    label,
    60,
    () => checksum(before(_queries[beforeIndex++ % _queries.length])),
    () => checksum(after(_queries[afterIndex++ % _queries.length])),
  );
}

void _equal<T>(List<T> first, List<T> second) {
  if (first.length != second.length ||
      first.indexed.any((e) => e.$2 != second[e.$1])) {
    throw StateError('Rust output differs from the reference');
  }
}

void _compare(
  String label,
  int iterations,
  int Function() before,
  int Function() after,
) {
  final times = [<double>[], <double>[]], operations = [before, after];
  final sums = [0, 0];
  for (var round = 0; round < 7; round++) {
    for (final i in round.isEven ? [0, 1] : [1, 0]) {
      final elapsed = Stopwatch()..start();
      for (var j = 0; j < iterations; j++) {
        sums[i] += operations[i]();
      }
      times[i].add(elapsed.elapsedMicroseconds / iterations);
    }
  }
  if (sums[0] != sums[1]) {
    throw StateError('Benchmarks returned different results');
  }
  for (final sample in times) {
    sample.sort();
  }
  stdout.writeln(
    '$label | baseline=${times[0][3].toStringAsFixed(1)} µs | '
    'Rust=${times[1][3].toStringAsFixed(1)} µs | checksum=${sums[0]}',
  );
}
