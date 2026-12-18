import 'dart:io';

import 'package:auralis/models.dart';
import 'package:auralis/storage.dart';
import 'package:auralis/sync/merge_projection.dart';
import 'package:auralis/sync/merge_replica.dart';

void main() {
  final settings = AppSettings(File('unused'));
  final tracks = List.generate(
    2000,
    (index) => Track(
      id: '-1001:${index + 1}',
      title: 'Song ${index + 1}',
      artist: 'Artist ${index % 50}',
      source: 'Test channel',
    ),
  );
  final ids = tracks.map((track) => track.id).toList();
  settings.favoriteIds = ids.toSet();
  settings.playlists = {
    for (var index = 0; index < 50; index++)
      'Playlist ${index + 1}': ids.sublist(index * 40, (index + 1) * 40),
  };
  settings.portableMedia['musicPositions'] = {for (final id in ids) id: 30000};

  final projection = MergeProjection(settings);
  final replica = MergeReplica(
    account: 'benchmark-account',
    device: 'benchmark-device',
  );
  final date = DateTime.utc(2026, 12, 7);
  projection.capture(replica, settings.toJson(), initial: true);

  void capture(int index) {
    final track = tracks[index % tracks.length];
    settings.listening.record(track, 250, 0, date);
    settings.portableMedia['musicPositions']![track.id] = 30250;
    projection.capture(replica, settings.toJson());
  }

  for (var index = 0; index < 25; index++) {
    capture(index);
  }
  const iterations = 30;
  final samples = <double>[];
  for (var trial = 0; trial < 7; trial++) {
    final timer = Stopwatch()..start();
    for (var index = 0; index < iterations; index++) {
      capture(25 + trial * iterations + index);
    }
    samples.add(timer.elapsedMicroseconds / iterations / 1000);
  }
  samples.sort();
  stdout.writeln(
    'Sync capture with 2,000 favorites, 2,000 playlist entries and '
    '2,000 positions\n'
    'Median ${samples[3].toStringAsFixed(3)} ms, '
    'slowest trial mean ${samples.last.toStringAsFixed(3)} ms\n'
    'Record fingerprint ${mergeId(replica.observed)}',
  );
}
