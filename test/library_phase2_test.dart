import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:auralis/library_content.dart';
import 'package:auralis/models.dart';
import 'package:auralis/music_library_order.dart';
import 'package:auralis/native/core.dart';
import 'package:auralis/storage.dart';
import 'package:auralis/telegram/library_index_cache.dart';
import 'package:auralis/video_catalogue.dart';
import 'package:flutter_test/flutter_test.dart';

final _native = Platform.environment.containsKey('AURALIS_CORE_PATH');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('UTF-16 ties, absent metrics and all Music orders match Dart', () {
    const names = ['Zulu', '東京', '🪩', 'Ａ', 'alpha', 'ALPHA', 'Å', 'Cafe'];
    final tracks = [
      for (var i = 0; i < 3000; i++)
        Track(
          id: '42:$i',
          title: names[i % names.length],
          artist: names[i % 7],
          source: 'Source ${i % 112}',
          date: [0, 123, -1, 5][i % 4],
          duration: Duration(microseconds: [0, 120002, 120001, 40][i % 4]),
        ),
    ];
    final counts = {
      for (final (slot, track) in tracks.indexed) track.id: slot % 29,
    };
    final index = NativeCore.instance!.openLibrary()!;
    addTearDown(index.close);
    expect(index.apply(upsert: musicOrderRows(tracks)), isTrue);
    for (final sort in LibrarySort.values) {
      for (final query in ['', 'source 8', 'alpha', '東京', '🪩', 'not-found']) {
        final wanted =
            tracks
                .where(
                  (track) => '${track.title} ${track.artist} ${track.source}'
                      .toLowerCase()
                      .contains(query),
                )
                .toList()
              ..sort(
                (a, b) =>
                    sort.compare(a, b, playCount: (id) => counts[id] ?? 0),
              );
        final got = index.select(
          sort.name,
          query,
          tracks.length,
          played: counts,
        )!;
        expect(
          got.map((slot) => tracks[slot].id),
          wanted.map((track) => track.id),
        );
      }
    }
  }, skip: !_native);

  test(
    'Music worker drops superseded requests and accepts appended rows',
    () async {
      var signal = Completer<void>();
      final worker = MusicLibraryOrder(() {
        if (!signal.isCompleted) signal.complete();
      });
      addTearDown(worker.close);
      final rows = [
        for (var i = 0; i < 2200; i++)
          Track(id: '62:$i', title: 'Song $i', artist: 'A', source: 'Library'),
      ];
      MusicOrder order(String query) =>
          (sort: LibrarySort.title, version: LibrarySort.title, query: query);
      expect(worker.request(rows, 1, 1, order('song 100'), () => {}), isNull);
      expect(worker.request(rows, 1, 1, order('song 2199'), () => {}), isNull);
      await signal.future.timeout(const Duration(seconds: 10));
      final selected = worker.request(rows, 1, 1, order('song 2199'), () => {});
      expect(selected?.single.id, '62:2199');
      worker.request(rows, 1, 1, order('song 20'), () => {});
      expect(
        worker.request(rows, 1, 1, order('song 2199'), () => {})?.single.id,
        '62:2199',
      );
      expect(worker.preparing, isFalse);

      signal = Completer<void>();
      rows.add(
        const Track(
          id: '62:2200',
          title: 'New album',
          artist: 'B',
          source: 'Library',
        ),
      );
      worker.invalidate(2);
      expect(worker.request(rows, 2, 1, order('new album'), () => {}), isNull);
      await signal.future.timeout(const Duration(seconds: 10));
      expect(
        worker.request(rows, 2, 1, order('new album'), () => {})?.single.id,
        '62:2200',
      );

      signal = Completer<void>();
      worker.clear();
      worker.request(
        rows.take(2200).toList(),
        3,
        2,
        order('new album'),
        () => {},
      );
      await signal.future.timeout(const Duration(seconds: 10));
      expect(
        worker.request(
          rows.take(2200).toList(),
          3,
          2,
          order('new album'),
          () => {},
        ),
        isEmpty,
      );
    },
    skip: !_native,
  );

  test(
    'Rust parser preserves catalogue identity and caption behavior',
    () async {
      final sources = <(String, String)>[
        ('[SubsPlease] Archive Adventure Beacon S01E012 [1080p].mkv', ''),
        ('Archive Adventure Beacon S2E15.mp4', ''),
        ('[HorribleSubs] Archive Adventure Beacon S01E11 [720p][AAC].MP4', ''),
        ('[Erai-raws] Archive Adventure Beacon S02E01 [2160p HEVC].mkv', ''),
        ('[Unknown] 東京 Season 2 - S02E03-E05 [SubsPlease].mkv', ''),
        ('The Lego Movie (2014).mkv', '🌊 Film: The Lego Movie'),
        ('Series [OVA] Episode 2.mkv', ''),
        ('Documentary Worlds S12E003.mkv', ''),
        ('001.Missing Chapter S1E13.mp4', 'Join us\nAnime: Separate show'),
        (
          'Telegram video.mkv',
          '# Heading\nFilm: Named Movie (2025)\nEpisode 2',
        ),
        ('Untitled', '\t@ Film : The Last City (2024)\r\nEpisode 5\n'),
        ('Show Name S01E03 [unknown].mkv', ''),
        ('No Road S00E02.mkv', ''),
        ('Ongoing Story S03E01 [480p].mkv', ''),
        ('Anime Time S03E01.mkv', ''),
        ('Four and Twenty S1E2.mkv', ''),
        ('Archive Adventure Beacon - OVA.mkv', ''),
        ('Archive Adventure Beacon - Movie.mkv', ''),
        ('Archive Adventure Beacon - Special.mkv', ''),
      ];
      final tracks = [
        for (final (slot, (name, caption)) in sources.indexed)
          Track(
            id: '9:$slot',
            title: name,
            originalFilename: name,
            source: 'Archive',
            artist: '',
            videoCaption: caption,
          ),
      ];
      final hints = NativeCore.instance!.identifyMedia(sources)!;
      expect(hints.first.episode?.episode, 12);
      expect(hints[9].caption?.title, 'Named Movie (2025)');
      expect(hints[4].episode, isNull);
      VideoCatalogueIndex catalogue(PreparedVideoCatalogueBatch batch) =>
          VideoCatalogueIndex(
            VideoCatalogueEdits(
              PortableContent(AppSettings(File('unused'))),
              9,
            ),
          )..addPrepared(batch);
      final before = catalogue(
        await PreparedVideoCatalogueBatch.parse(tracks, useNative: false),
      );
      final after = catalogue(await PreparedVideoCatalogueBatch.parse(tracks));
      for (final track in tracks) {
        final id = track.id;
        final old = before.entry(id)!, found = after.entry(id)!;
        expect(
          (
            after.groupId(id),
            found.name,
            found.autoKey,
            found.type,
            found.strong,
            found.year,
            found.season,
            found.episode,
            found.part,
            found.edition,
          ),
          (
            before.groupId(id),
            old.name,
            old.autoKey,
            old.type,
            old.strong,
            old.year,
            old.season,
            old.episode,
            old.part,
            old.edition,
          ),
          reason: track.title,
        );
      }
    },
    skip: !_native,
  );

  test(
    'account SQLite windows and downgrade writes preserve scope and data',
    () async {
      final root = await Directory.systemTemp.createTemp('auralis-phase2-');
      addTearDown(() => root.delete(recursive: true));
      final cache = LibraryIndexCache(Directory('${root.path}/one'));
      final other = LibraryIndexCache(Directory('${root.path}/two'));
      final tracks = [
        for (var i = 0; i < 20; i++)
          Track(
            id: '82:$i',
            title: 'Track $i',
            artist: 'A',
            source: 'C',
            originalFilename: '$i.mp4',
            videoCaption: 'Caption $i',
          ),
      ];
      const channel = MusicChat(82, 'Archive');
      await cache.writeVideo(channel, tracks);
      final header = (await cache.readVideoHeader(channel.id))!;
      expect(header.title, channel.title);
      expect(header.tracks, isEmpty);
      final page = (await cache.readVideo(channel.id, offset: 12, limit: 2))!;
      expect(page.tracks.map((track) => track.id), ['82:12', '82:13']);
      expect(page.tracks.first.videoCaption, 'Caption 12');
      expect((await cache.readVideo(channel.id))?.tracks.length, 20);
      expect(await other.readVideoHeader(channel.id), isNull);

      final core = NativeCore.instance!;
      final db = '${cache.directory.path}/snapshots.sqlite3';
      final old = core.readSnapshot(
        db,
        'video-82',
        0,
        (bytes) => bytes.toList(),
      )!;
      expect(
        core.writeSnapshot(db, 'video-82', 0, Uint8List.fromList(old)),
        isTrue,
      );
      expect(await cache.readVideoHeader(channel.id), isNull);
      expect(
        (await cache.readVideo(
          channel.id,
          offset: 12,
          limit: 2,
        ))?.tracks.first.id,
        '82:12',
      );

      await cache.writeVideo(channel, tracks.take(8).toList());
      expect(
        (await cache.readVideo(channel.id, offset: 12, limit: 2))?.tracks,
        isEmpty,
      );
      expect((await cache.readVideo(channel.id))?.tracks.length, 8);
    },
    skip: !_native,
  );
}
