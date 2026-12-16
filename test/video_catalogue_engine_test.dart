import 'dart:io';

import 'package:auralis/library_content.dart';
import 'package:auralis/models.dart';
import 'package:auralis/storage.dart';
import 'package:auralis/video_catalogue.dart';
import 'package:flutter_test/flutter_test.dart';

const _channel = 24;

Track video(int group, int episode, {int? fileId}) {
  final suffix = String.fromCharCodes([65 + group ~/ 26, 65 + group % 26]);
  final title = 'Archive Adventure Beacon${suffix}wood S01E$episode';
  return Track(
    id: '$_channel:${group * 100 + episode}',
    title: title,
    originalFilename: '[SubsPlease] $title [1080p].mkv',
    source: 'Anime archive',
    artist: '',
    fileId: fileId,
    date: group * 100 + episode,
  );
}

void main() {
  test(
    'worker reconciles a 5000-video library and retains unaffected groups',
    () async {
      final settings = AppSettings(File('unused'));
      final edits = VideoCatalogueEdits(PortableContent(settings), _channel)
        ..setMode(VideoChannelMode.mixedMedia);
      final worker = VideoCatalogueEngine(_channel);
      addTearDown(worker.close);
      final tracks = [
        for (var group = 0; group < 250; group++)
          for (var episode = 1; episode <= 20; episode++) video(group, episode),
      ];
      final mirror = VideoCatalogueIndex(edits);
      final initialClock = Stopwatch()..start();
      final seed = await worker.update(
        upserts: tracks,
        edits: edits.workerEdits(),
      );
      initialClock.stop();
      mirror.applyWorkerDelta(seed!);
      expect(mirror.entries.length, tracks.length);
      expect(mirror.groups.length, 250);

      final preservedId = mirror.groupId(video(249, 1).id)!;
      final changedId = mirror.groupId(video(0, 1).id)!;
      final preserved = mirror.group(preservedId);
      final replacement = video(0, 1, fileId: 123);
      final removed = video(1, 20).id;

      final previous = VideoCatalogueIndex(edits)..addAll(tracks);
      final changed = await PreparedVideoCatalogueBatch.parse([replacement]);
      final baselineClock = Stopwatch()..start();
      final expected = previous.reconcile([
        for (final track in tracks)
          if (track.id != removed)
            track.id == replacement.id ? replacement : track,
      ], changed);
      baselineClock.stop();
      final workerClock = Stopwatch()..start();
      final update = await worker.update(
        upserts: [replacement],
        removed: {removed},
      );
      workerClock.stop();
      mirror.applyWorkerDelta(update!);
      expect(mirror.entries.length, expected.entries.length);
      expect(mirror.entry(removed), isNull);
      expect(mirror.entry(replacement.id)?.track.fileId, 123);
      expect(mirror.group(preservedId), same(preserved));
      expect(update.changed, contains(changedId));
      expect(update.changed, isNot(contains(preservedId)));
      for (final track in tracks) {
        expect(mirror.groupId(track.id), expected.groupId(track.id));
      }

      final search = await worker.order((
        sort: 'title',
        filter: null,
        query: 'adventure beaconaawood',
        titles: const {},
        progress: const {},
      ));
      expect(search, [changedId]);

      // The worker can prepare its native index after returning the first
      // search. Check the same result while exercising a filename-only query.
      if (Platform.environment.containsKey('AURALIS_CORE_PATH')) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        final indexed = await worker.order((
          sort: 'title',
          filter: null,
          query: 'beaconaawood s01e1',
          titles: const {},
          progress: const {},
        ));
        expect(indexed, [changedId]);
      }
      final progress = await worker.order((
        sort: 'progress',
        filter: null,
        query: '',
        titles: const {},
        progress: {replacement.id: 1},
      ));
      expect(progress?.first, changedId);

      edits.rename(changedId, 'Renamed Archive');
      final manual = await worker.update(edits: edits.workerEdits());
      mirror.applyWorkerDelta(manual!);
      expect(mirror.group(changedId)?.manualName, 'Renamed Archive');
      expect(mirror.group(preservedId), same(preserved));
      // Test output reports wall time. Device frame timings are a separate profile.
      stdout.writeln(
        'CATALOGUE BENCHMARK 5000 videos / 250 collections '
        'seed_worker_us=${initialClock.elapsedMicroseconds} '
        'refresh_inline_us=${baselineClock.elapsedMicroseconds} '
        'refresh_worker_us=${workerClock.elapsedMicroseconds}',
      );
    },
  );

  test('closing a catalogue completes current and queued operations', () async {
    final worker = VideoCatalogueEngine(_channel);
    final current = worker.update(upserts: [video(0, 1)]);
    final queued = worker.update(upserts: [video(0, 2)]);
    final shutdown = worker.close();
    expect(await current, isNull);
    expect(await queued, isNull);
    expect(worker.close(), same(shutdown));
    await shutdown;
  });
}
