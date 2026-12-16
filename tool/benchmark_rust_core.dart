import 'dart:convert';
import 'dart:io';

import 'package:auralis/native/core.dart';

/// Compare matching across catalogue entries, including conversion of results
/// to collection IDs. Test on the same machine and repeat with an AOT build.
void main(List<String> args) {
  if (args.length != 1) {
    throw ArgumentError('Pass the absolute path of the compiled Rust library.');
  }
  final core = NativeCore.open(args.single);
  if (core == null) throw StateError('Rust core ABI 1 is required.');
  for (final length in [2048, 10000, 50000]) {
    final rows = [
      for (var index = 0; index < length; index++)
        '[series ${index ~/ 8}] 東京: edition ${index % 16}, '
            'episode ${index % 51} — episode ${index % 51} 2026 2160p',
    ];
    final groups = [
      for (var index = 0; index < length; index++) 'series ${index ~/ 8}',
    ];
    final build = Stopwatch()..start();
    final rust = core.searchIndex(rows.length, rows)!;
    build.stop();
    final entries = <String, List<String>>{};
    for (final (index, row) in rows.indexed) {
      entries.putIfAbsent(groups[index], () => []).add(row);
    }
    Set<String> before(String query) => {
      for (final group in entries.entries)
        if (group.value.any((row) => row.contains(query))) group.key,
    };
    Set<String> after(String query) => rust.withMatches(
      query,
      (matches) => {for (final index in matches) groups[index]},
    )!;
    const queries = ['東京', 'series 10', 'episode 3', 'missing', '2160p'];
    for (final query in queries) {
      final expected = before(query);
      final actual = after(query);
      if (expected.length != actual.length || !actual.containsAll(expected)) {
        throw StateError('Different collection matches for "$query"');
      }
    }
    var checksum = 0;
    double timed(Set<String> Function(String) search, int repeats) {
      final elapsed = Stopwatch()..start();
      for (var i = 0; i < repeats; i++) {
        checksum += search(queries[i % queries.length]).length;
      }
      return elapsed.elapsedMicroseconds / repeats;
    }

    timed(before, 100);
    timed(after, 100);
    final dartRuns = <double>[], rustRuns = <double>[];
    for (var trial = 0; trial < 7; trial++) {
      if (trial.isEven) {
        dartRuns.add(timed(before, 100));
        rustRuns.add(timed(after, 100));
      } else {
        rustRuns.add(timed(after, 100));
        dartRuns.add(timed(before, 100));
      }
    }
    dartRuns.sort();
    rustRuns.sort();
    stdout.writeln(
      '$length entries | Rust index ${build.elapsedMicroseconds} µs | '
      'Dart ${dartRuns[3].toStringAsFixed(1)} µs/query | '
      'Rust FFI ${rustRuns[3].toStringAsFixed(1)} µs/query | '
      'checksum=$checksum',
    );
    rust.close();
  }
  _benchmarkLrc(core);
  _benchmarkSnapshots(core);
}

void _benchmarkLrc(NativeCore core) {
  final rows = [
    for (var i = 0; i < 800; i++)
      '[00:${(i % 60).toString().padLeft(2, '0')}.${i % 10}]日本語 lyric $i 🎵',
  ];
  final text = rows.join('\n');
  final pattern = RegExp(r'^\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]');
  List<(int, String)> before() => text.split('\n').map((row) {
    final stamp = pattern.firstMatch(row)!;
    final milliseconds =
        int.parse(stamp[1]!) * 60000 +
        int.parse(stamp[2]!) * 1000 +
        int.parse((stamp[3] ?? '').padRight(3, '0'));
    return (milliseconds, row.substring(stamp.end).trim());
  }).toList();
  List<(int, String)> after() =>
      core.scanLrc(text, (milliseconds, line) => (milliseconds, line.trim()))!;
  final left = before(), right = after();
  if (left.length != right.length ||
      left.indexed.any((p) => p.$2 != right[p.$1])) {
    throw StateError('Different lyric cues');
  }
  _compare(
    '800 plain LRC cues',
    500,
    () => before().last.$1,
    () => after().last.$1,
  );
}

void _benchmarkSnapshots(NativeCore core) {
  final directory = Directory.systemTemp.createTempSync('auralis-bench-');
  try {
    final file = File('${directory.path}/music.json');
    final db = '${directory.path}/snapshots.sqlite3';
    final text = List.generate(
      10000,
      (i) => {
        'id': '42:$i',
        'title': 'Track $i',
        'artist': 'Artist ${i % 100}',
        'source': 'Archive',
        'duration': 195000,
      },
    );
    final bytes = utf8.encode(jsonEncode(text));
    file.writeAsBytesSync(bytes, flush: true);
    if (!core.writeSnapshot(db, 'music', 0, bytes)) {
      throw StateError('Could not write benchmark SQLite snapshot.');
    }
    int length(List<int> bytes) =>
        (jsonDecode(utf8.decode(bytes)) as List).length;
    int before() => length(file.readAsBytesSync());
    int after() => core.readSnapshot(db, 'music', 0, length)!;
    if (before() != after()) throw StateError('Different snapshots');
    _compare(
      '10,000-track warm snapshot load and JSON decode',
      30,
      before,
      after,
    );
  } finally {
    directory.deleteSync(recursive: true);
  }
}

void _compare(
  String label,
  int iterations,
  int Function() before,
  int Function() after,
) {
  final samples = [<double>[], <double>[]];
  final work = [before, after];
  var checksum = 0;
  for (var trial = 0; trial < 7; trial++) {
    for (final i in trial.isEven ? [0, 1] : [1, 0]) {
      final elapsed = Stopwatch()..start();
      for (var iteration = 0; iteration < iterations; iteration++) {
        checksum += work[i]();
      }
      samples[i].add(elapsed.elapsedMicroseconds / iterations);
    }
  }
  for (final values in samples) {
    values.sort();
  }
  stdout.writeln(
    '$label | Dart ${samples[0][3].toStringAsFixed(1)} µs/op | '
    'Rust FFI ${samples[1][3].toStringAsFixed(1)} µs/op | checksum=$checksum',
  );
}
