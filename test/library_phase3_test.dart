import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:auralis/channel_metadata.dart';
import 'package:auralis/listening.dart';
import 'package:auralis/listening_analysis.dart';
import 'package:auralis/models.dart';
import 'package:auralis/native/core.dart';
import 'package:auralis/telegram/library_index_cache.dart';
import 'package:flutter_test/flutter_test.dart';

final _native = Platform.environment.containsKey('AURALIS_CORE_PATH');

List<Track> _tracks(int channel, int count, String title) => [
  for (var i = 0; i < count; i++)
    Track(
      id: '$channel:$i',
      title: '$title 東京 $i',
      artist: 'Artist',
      source: 'Archive',
      coverFileId: i,
      remoteFileUniqueId: 'remote-$i',
      duration: const Duration(milliseconds: 123456),
      originalFilename: 'Episode $i.mkv',
      videoCaption: 'Full caption 🎵',
      videoWidth: 1920,
      videoHeight: 1080,
    ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'paged restore keeps one generation through concurrent refresh and cancel',
    () async {
      final root = await Directory.systemTemp.createTemp('auralis-paged-');
      addTearDown(() => root.delete(recursive: true));
      final cache = LibraryIndexCache(root);
      const before = MusicChat(10, 'Before'), after = MusicChat(10, 'After');
      final first = _tracks(10, 1050, 'Old');
      await cache.writeVideo(before, first);
      final iterator = StreamIterator(cache.videoPages(10));
      addTearDown(iterator.cancel);
      expect(await iterator.moveNext(), isTrue);
      expect(iterator.current.total, 1050);
      expect(iterator.current.tracks.length, 512);
      final page = iterator.current.tracks.first;
      expect(
        (
          page.id,
          page.remoteFileUniqueId,
          page.coverFileId,
          page.duration,
          page.originalFilename,
          page.videoCaption,
          page.videoWidth,
          page.videoHeight,
        ),
        (
          '10:0',
          'remote-0',
          0,
          const Duration(milliseconds: 123456),
          'Episode 0.mkv',
          'Full caption 🎵',
          1920,
          1080,
        ),
      );
      await cache.writeVideo(after, _tracks(10, 19, 'New'));
      final snapshot = (await cache.readVideo(10))!;
      expect(snapshot.title, 'After');
      expect(snapshot.tracks.length, 19);
      expect(await iterator.moveNext(), isTrue);
      expect(iterator.current.offset, 512);
      expect(iterator.current.title, 'Before');
      expect(iterator.current.tracks.last.id, '10:1023');
      await iterator.cancel();
      final latest = await cache.videoPages(10).single;
      expect(latest.total, 19);
      expect(latest.tracks.last.title, 'New 東京 18');
      final other = LibraryIndexCache(Directory('${root.path}/another'));
      expect(await other.videoPages(10).isEmpty, isTrue);
    },
    skip: !_native,
  );

  test(
    'storage budget evicts old mirrors but protects the active view and Music',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'auralis-cache-budget-',
      );
      addTearDown(() => root.delete(recursive: true));
      final cache = LibraryIndexCache(root, diskBudget: 100);
      const channels = [MusicChat(22, 'Music')];
      await cache.writeMusic(channels, _tracks(22, 20, 'Music'));
      await cache.writeVideo(
        const MusicChat(10, 'First'),
        _tracks(10, 20, 'Old'),
      );
      await cache.writeVideo(
        const MusicChat(11, 'Second'),
        _tracks(11, 20, 'New'),
      );
      expect(await cache.readVideo(10), isNull);
      expect((await cache.videoPages(11).single).total, 20);
      expect((await cache.musicPages(channels).single).total, 20);
      expect(
        await cache.musicPages(const [MusicChat(21, 'Wrong')]).isEmpty,
        isTrue,
      );
    },
    skip: !_native,
  );

  test('AniList and TMDB metadata ranking stays identical across title and edition inputs', () {
    final rows = [
      for (var i = 0; i < 80; i++)
        ChannelTitle(
          id: '$i',
          provider: i.isOdd ? 'TMDB' : 'AniList',
          format: i.isOdd ? 'TV series' : 'TV',
          title: [
            'Archive City',
            'Archive City Season 3',
            'A. City Part 2',
            '東京 Archive',
            'Arctic City',
            'Archive 2024',
            'Archive City Season 1',
          ][i % 7],
          nativeTitle: i % 4 == 0 ? '東京シリーズ' : null,
          aliases: i % 5 == 0 ? ['Alternate Archive City', 'AC City'] : [],
          year: i % 3 == 0 ? 2024 : 2025,
        ),
    ];
    for (final query in [
      'Archive City Season 1',
      'Archive City Season 3',
      'Archive City 2024',
      'AC City',
      '東京 Archive',
      '東京シリーズ',
      'Arctic City',
      'Archive 2025',
    ]) {
      final wanted = ChannelTitleMatcher.ranked(query, rows, useNative: false);
      final got = ChannelTitleMatcher.ranked(query, rows);
      expect(
        got.map((title) => title.key),
        wanted.map((title) => title.key),
        reason: query,
      );
    }
    expect(
      NativeCore.instance?.metadataScores([
        {
          'query': 'sample season 1',
          'aliases': ['sample'],
        },
      ]),
      [1],
    );
  }, skip: !_native);

  test('private Telegram thumbnails cannot cross account scope', () async {
    final root = await Directory.systemTemp.createTemp(
      'auralis-thumbnail-scope-',
    );
    addTearDown(() => root.delete(recursive: true));
    final legacy = ChannelMetadataRepository(root);
    const id = '42:100';
    await legacy.cacheVideoThumbnailArtwork(
      id,
      () async => Uint8List.fromList([1]),
    );
    legacy.close();
    String? scope = 'first';
    final repository = ChannelMetadataRepository(
      root,
      thumbnailScope: () => scope,
    );
    addTearDown(repository.close);
    expect(await repository.videoThumbnailArtwork(id), isNull);
    expect(await repository.recoverVerifiedVideoThumbnail(id), [1]);
    expect(
      await repository.videoThumbnailArtwork(
        id,
        () async => Uint8List.fromList([2]),
      ),
      [2],
    );
    scope = 'second';
    expect(await repository.videoThumbnailArtwork(id), isNull);
    expect(
      await repository.videoThumbnailArtwork(
        id,
        () async => Uint8List.fromList([3]),
      ),
      [3],
    );
    scope = null;
    expect(await repository.videoThumbnailArtwork(id), isNull);
    expect(await repository.recoverVerifiedVideoThumbnail(id), isNull);
    scope = 'first';
    expect(await repository.videoThumbnailArtwork(id), [2]);
  });

  test('Rust statistics preserve totals, artist spelling, and ties', () {
    final stats = ListeningStats();
    for (var i = 0; i < 600; i++) {
      stats.tracks['41:$i'] = ListeningTrack(
        title: ['Flutter', '🪩', '東京', 'Ａ'][i % 4],
        artist: [' Ensemble', 'ensemble', ' ', 'ユニット'][i % 4],
        source: 'Fixture',
        milliseconds: i % 98,
        plays: i % 12,
      );
    }
    final summary = ListeningAnalysis.calculate(stats)!;
    expect(summary.milliseconds, stats.milliseconds);
    expect(summary.plays, stats.plays);
    expect(
      summary.timeOrder.map((e) => e.key),
      stats.topTracks.map((e) => e.key),
    );
    expect(
      summary.playOrder.map((e) => e.key),
      stats.mostPlayedTracks.map((e) => e.key),
    );
    expect(
      summary.artistsByTime.map((e) => (e.key, e.value)),
      stats.topArtists.map((e) => (e.key, e.value)),
    );
    expect(
      summary.artistsByPlays.map((e) => (e.key, e.value)),
      stats.mostPlayedArtists.map((e) => (e.key, e.value)),
    );
  }, skip: !_native);
}
