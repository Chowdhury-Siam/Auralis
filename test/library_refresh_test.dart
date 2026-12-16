import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:auralis/app.dart';
import 'package:auralis/lyrics.dart';
import 'package:auralis/media_cache.dart';
import 'package:auralis/models.dart';
import 'package:auralis/player.dart';
import 'package:auralis/telegram/channel_library.dart';
import 'package:auralis/telegram/library_index_cache.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

class RefreshTelegram extends TelegramService {
  RefreshTelegram(this.disk, this.tracks, this.png)
    : super(Directory('unused'), MemoryVault(), transport: FakeTd());
  final MediaCache disk;
  final List<Track> tracks;
  final Uint8List png;
  final artworkRequests = <String>[], lyricRequests = <String>[];
  Completer<void>? pause;
  int scans = 0, checks = 0;
  @override
  bool get ready => true;
  @override
  MediaCache get mediaCache => disk;
  @override
  Future<MusicChat?> channel(int id) async => const MusicChat(1, 'Music');
  @override
  Future<({List<Track> tracks, int nextMessageId})> music(
    int chatId,
    String title, {
    int before = 0,
    bool documents = false,
  }) async {
    scans++;
    return (
      tracks: documents ? <Track>[] : List<Track>.of(tracks),
      nextMessageId: 0,
    );
  }

  @override
  Future<bool> hasCachedCover(Track track) {
    checks++;
    return super.hasCachedCover(track);
  }

  // Visible rows are independent of the explicit refresh cache job.
  @override
  Future<Uint8List?> cover(Track track) async => null;
  @override
  Future<Uint8List?> cacheCover(
    Track track, {
    required bool Function() active,
  }) async {
    artworkRequests.add(track.id);
    await pause?.future;
    if (!active()) return null;
    await disk.write(track, 'art', png);
    return png;
  }

  @override
  Future<Lyrics?> embeddedLyrics(Track track) async {
    lyricRequests.add(track.id);
    return Lyrics.parse('[00:01]Words for ${track.id}', embedded: true);
  }
}

class _MeasuredBrowseCache extends LibraryIndexCache {
  _MeasuredBrowseCache(super.directory);

  int startupRows = 0;
  final requestedViews = <String>{};
  int returnedRows = 0, largestPage = 0, queueRows = 0, largestQueuePage = 0;

  @override
  Map<String, dynamic>? musicCommand(Map<String, Object?> request) {
    final result = super.musicCommand(request);
    if (result?['rows'] case final List rows
        when request['operation'] == 'queue_window') {
      queueRows += rows.length;
      if (rows.length > largestQueuePage) largestQueuePage = rows.length;
    }
    return result;
  }

  @override
  Stream<LibraryPage> musicPages(List<MusicChat> channels) async* {
    await for (final page in super.musicPages(channels)) {
      startupRows += page.tracks.length;
      yield page;
    }
  }

  @override
  Future<MusicBrowsePage<T>?> queryMusic<T>(
    List<MusicChat> channels,
    Map<String, Object?> request,
  ) async {
    requestedViews.add(request['view'] as String);
    final result = await super.queryMusic<T>(channels, request);
    if (result != null) {
      final size = result.rows.length;
      returnedRows += size;
      if (size > largestPage) largestPage = size;
    }
    return result;
  }
}

class _PendingMusicCache extends LibraryIndexCache {
  _PendingMusicCache() : super(Directory('unused'));

  final requested = Completer<void>();
  final reply = Completer<List<Track>?>();

  @override
  Stream<LibraryPage> musicPages(List<MusicChat> channels) =>
      const Stream.empty();

  @override
  Future<List<Track>?> readMusic(List<MusicChat> channels) {
    requested.complete();
    return reply.future;
  }
}

class _SwitchingTelegram extends RefreshTelegram {
  _SwitchingTelegram(this.current)
    : super(MediaCache(null), const [], Uint8List(0));

  LibraryIndexCache current;

  @override
  LibraryIndexCache get libraryIndex => current;

  void changeAccount(LibraryIndexCache cache) {
    current = cache;
    notifyListeners();
  }
}

class _PublishingTelegram extends RefreshTelegram {
  _PublishingTelegram(List<Track> tracks)
    : super(MediaCache(null), tracks, Uint8List(0));

  final changes =
      StreamController<
        MusicChange
      >.broadcast();

  @override
  Stream<MusicChange>
  get musicChanges => changes.stream;

  @override
  void dispose() {
    unawaited(changes.close());
    super.dispose();
  }
}

class _PublishedCache extends LibraryIndexCache {
  _PublishedCache() : super(Directory('unused'));
  int legacyWrites = 0, remembered = 0;
  var publication = <Track>[];
  int revision = 0;

  @override
  Stream<LibraryPage> musicPages(List<MusicChat> channels) =>
      const Stream.empty();

  @override
  Future<List<Track>?> readMusic(List<MusicChat> channels) async => null;

  @override
  Stream<MusicPublicationPage> publishedMusic(MusicChat channel) async* {
    yield (revision: revision, page:
        (title: channel.title, tracks: publication, offset: 0,
         total: publication.length));
  }

  @override
  Future<void> rememberMusicPublication() async => remembered++;

  @override
  Future<void> writeMusic(List<MusicChat> channels, List<Track> tracks) async =>
      legacyWrites++;
}

class _DurableTelegram extends _PublishingTelegram {
  _DurableTelegram() : super(const []) {
    connection = 'Connected';
  }

  final cache = _PublishedCache();
  final problems = StreamController<int?>.broadcast();
  final attempts = <bool>[];
  bool failWrite = false;
  Track? next;

  @override
  LibraryIndexCache get libraryIndex => cache;

  @override
  bool get usesNativeMusicPublication => true;

  @override
  Stream<int?> get musicSyncProblems => problems.stream;

  @override
  Future<void> publishMusic(MusicChat channel, {required bool restart}) async {
    attempts.add(restart);
    if (failWrite) throw StateError('Database is read-only');
    cache.revision += 10;
    cache.publication = [?next];
  }

  void changeConnection(String state) {
    connection = state;
    notifyListeners();
  }

  @override
  void dispose() {
    unawaited(problems.close());
    super.dispose();
  }
}

void main() {
  final fixture = Platform.environment['AURALIS_MUSIC_QUERY_FIXTURE'];
  testWidgets(
    'production Music Library queries and plays a 100,000-track publication',
    (tester) async {
      final copy = Directory.systemTemp.createTempSync('auralis-music-scale-');
      addTearDown(() => copy.delete(recursive: true));
      await tester.runAsync(
        () => File('$fixture/music-history.sqlite3').copy(
          '${copy.path}/music-history.sqlite3',
        ),
      );
      final initialRss = ProcessInfo.currentRss;
      final stopwatch = Stopwatch()..start();
      final cache = _MeasuredBrowseCache(copy);
      final telegram = _SwitchingTelegram(cache);
      final settings = MemorySettings()
        ..automaticLyrics = false
        ..librarySort = LibrarySort.newest
        ..selectedChannels = [const MusicChat(-1, 'Music')];
      final player = PlayerController(
        FakeAudio(), TelegramStreamProxy((_) async => {}), settings,
        offlineUri: (_) => Uri.file('/fixture.mp3'),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await player.shutdown();
        await telegram.shutdown();
      });

      Future<void> until(bool Function() predicate) async {
        for (var i = 0; i < 2400; i++) {
          if (predicate()) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        fail('Timed out at ${cache.startupRows} startup rows and ${cache.requestedViews}');
      }

      await tester.pumpWidget(AuralisApp(player: player, telegram: telegram));
      await tester.tap(find.byTooltip('Library').first);
      await tester.pump();
      await until(() =>
          cache.requestedViews.contains('songs') &&
          find.text('Track 100000').evaluate().isNotEmpty);
      final startupMs = stopwatch.elapsedMilliseconds;
      final browseRss = ProcessInfo.currentRss - initialRss;
      await tester.tap(find.text('Track 100000').first);
      await until(
        () =>
            player.hasRepositoryQueue &&
            !player.loading &&
            player.audio.playing,
      );
      expect(player.queue.length, 100000);
      expect(player.current?.id, '-1:100000');
      await tester.runAsync(() => player.next());
      expect(player.current?.id, '-1:99999');
      final current = player.current!;
      await tester.runAsync(() => player.toggleFavorite(current));
      await tester.runAsync(() => player.createPlaylist('Cutover test'));
      await tester.runAsync(
        () => player.addToPlaylist('Cutover test', current),
      );
      final favorite = await tester.runAsync(
        () => cache.queryMusic<Track>(settings.selectedChannels, {
          'view': 'favorites',
          'membership': '',
          'offset': 0,
          'limit': 1,
          'sort': 'title',
          'search': '',
        }),
      );
      expect(favorite?.rows.single.id, current.id);
      final playlist = await tester.runAsync(
        () => cache.queryMusic<Track>(settings.selectedChannels, {
          'view': 'ordered',
          'membership': 'Cutover test',
          'offset': 0,
          'limit': 1,
          'sort': 'title',
          'search': '',
        }),
      );
      expect(playlist?.rows.single.id, current.id);
      settings.favoriteIds = {'-1:1'};
      player.refreshSettings();
      final applied = await tester.runAsync(
        () => cache.queryMusic<Track>(settings.selectedChannels, {
          'view': 'favorites',
          'membership': '',
          'offset': 0,
          'limit': 1,
          'sort': 'title',
          'search': '',
        }),
      );
      expect(applied?.rows.single.id, '-1:1');
      await tester.runAsync(() => player.deletePlaylist('Cutover test'));
      await tester.tap(find.byTooltip('Search Library'));
      await tester.pump();
      await tester.enterText(find.byType(TextField).first, 'track 050000');
      await tester.pump(const Duration(milliseconds: 120));
      await until(() => find.text('Track 050000').evaluate().isNotEmpty);
      expect(player.queue.length, 100000);
      await tester.enterText(find.byType(TextField).first, '');
      await tester.pump();
      settings.librarySort = LibrarySort.title;
      player.refreshSettings();
      await until(() => find.text('Track 000001').evaluate().isNotEmpty);
      settings.librarySort = LibrarySort.newest;
      player.refreshSettings();
      await tester.pump();
      await tester.tap(find.byTooltip('Show Artists'));
      await tester.pump();
      await until(() => cache.requestedViews.contains('artists') &&
          find.text('Artist 600').evaluate().isNotEmpty);
      expect(cache.startupRows, 0);
      expect(cache.largestPage, 64);
      expect(cache.returnedRows, lessThan(1000));
      expect(cache.largestQueuePage, lessThanOrEqualTo(128));
      expect(cache.queueRows, lessThan(2000));
      expect(browseRss, lessThan(300 * 1024 * 1024));
      stdout.writeln(
        'Music production integration startup_rows=${cache.startupRows} '
        'browse_rows=${cache.returnedRows} largest_page=${cache.largestPage} '
        'queue_rows=${cache.queueRows} largest_queue_page=${cache.largestQueuePage} '
        'first_songs_ms=$startupMs browse_rss_delta_bytes=$browseRss '
        'rss_delta_bytes=${ProcessInfo.currentRss - initialRss}',
      );
    },
    skip: fixture == null,
  );

  test('native Music keeps its published tracks through failed writes and repairs on reconnect', () async {
    const first = Track(id: '1:1', title: 'First', artist: '', source: 'Music');
    const second = Track(id: '1:2', title: 'Second', artist: '', source: 'Music');
    final telegram = _DurableTelegram()..next = first;
    final settings = MemorySettings()
      ..selectedChannels = [const MusicChat(1, 'Music')];
    final library = ChannelLibrary(telegram, settings);
    addTearDown(telegram.dispose);
    addTearDown(library.dispose);
    await library.refresh();
    expect(library.tracks, [first]);
    expect(telegram.cache.legacyWrites, 0);
    expect(telegram.cache.remembered, 1);

    telegram.failWrite = true;
    final failed = Completer<void>();
    library.addListener(() {
      if (!library.loading && library.error != null && !failed.isCompleted) {
        failed.complete();
      }
    });
    telegram.problems.add(1);
    await failed.future;
    expect(library.tracks, [first]);
    expect(telegram.attempts, [false, true]);
    expect(telegram.cache.remembered, 1);

    telegram
      ..next = second
      ..failWrite = false
      ..changeConnection('Waiting for network');
    final repaired = Completer<void>();
    library.addListener(() {
      if (!library.loading &&
          library.trackById(second.id) != null &&
          !repaired.isCompleted) {
        repaired.complete();
      }
    });
    telegram.changeConnection('Connected');
    await repaired.future;
    expect(library.tracks, [second]);
    expect(telegram.attempts, [false, true, true]);
    expect(telegram.cache.legacyWrites, 0);

    telegram.changes.add((chat: 1, revision: 10, tracks: [first], removed: []));
    await Future<void>.delayed(Duration.zero);
    expect(library.tracks, [second]);
  });

  test(
    'committed Music updates change selected rows without a new scan',
    () async {
      const first = Track(
        id: '1:1',
        title: 'First',
        artist: '',
        source: 'Music',
      );
      const second = Track(
        id: '1:2',
        title: 'Second',
        artist: '',
        source: 'Music',
      );
      final telegram = _PublishingTelegram([first, second]);
      final settings = MemorySettings()
        ..selectedChannels = [const MusicChat(1, 'Music')];
      final library = ChannelLibrary(telegram, settings);
      addTearDown(telegram.dispose);
      addTearDown(library.dispose);
      await library.refresh();
      final scans = telegram.scans;
      final revision = library.trackRevision;

      const edited = Track(
        id: '1:2',
        title: 'Edited',
        artist: '',
        source: 'Music',
      );
      const added = Track(
        id: '1:3',
        title: 'Added',
        artist: '',
        source: 'Music',
      );
      telegram.changes.add((
        chat: 1,
        revision: null,
        tracks: [edited, added],
        removed: [first.id],
      ));
      await Future<void>.delayed(Duration.zero);
      expect(library.tracks.map((track) => track.title), ['Edited', 'Added']);
      expect(library.trackById(first.id), isNull);
      expect(library.trackCount(1), 2);
      expect(library.trackRevision, revision + 1);
      expect(telegram.scans, scans);

      telegram.changes.add((chat: 2, revision: null, tracks: [first], removed: [edited.id]));
      await Future<void>.delayed(Duration.zero);
      expect(library.trackById(edited.id), edited);
      expect(library.trackRevision, revision + 1);
    },
  );

  test(
    'Music ignores a compatibility restore from a previous account',
    () async {
      final first = _PendingMusicCache();
      final second = _PendingMusicCache();
      final telegram = _SwitchingTelegram(first);
      final settings = MemorySettings()
        ..selectedChannels = [const MusicChat(1, 'Music')];
      final library = ChannelLibrary(telegram, settings);
      addTearDown(telegram.dispose);
      addTearDown(library.dispose);
      await first.requested.future;
      telegram.changeAccount(second);
      await second.requested.future;

      const current = Track(
        id: '1:20',
        title: 'Current',
        artist: '',
        source: 'Music',
      );
      const stale = Track(
        id: '1:10',
        title: 'Previous',
        artist: '',
        source: 'Music',
      );
      final loaded = Completer<void>();
      library.addListener(() {
        if (library.trackById(current.id) != null && !loaded.isCompleted) {
          loaded.complete();
        }
      });
      second.reply.complete([current]);
      await loaded.future;
      first.reply.complete([stale]);
      await Future<void>.delayed(Duration.zero);
      expect(library.tracks, [current]);
      expect(library.trackById(stale.id), isNull);
    },
  );

  testWidgets('Telegram Music refreshes only on request after navigation', (
    tester,
  ) async {
    final tracks = [
      const Track(
        id: '1',
        title: 'First song',
        artist: 'Band',
        source: 'Music',
      ),
    ];
    final telegram = RefreshTelegram(MediaCache(null), tracks, Uint8List(0));
    final settings = MemorySettings()
      ..automaticLyrics = false
      ..selectedChannels = [const MusicChat(1, 'Music')];
    final player = PlayerController(
      FakeAudio(),
      TelegramStreamProxy((_) async => {}),
      settings,
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await player.shutdown();
      await telegram.shutdown();
    });

    await tester.pumpWidget(AuralisApp(player: player, telegram: telegram));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Library'));
    await tester.pumpAndSettle();
    final initialScans = telegram.scans;
    expect(initialScans, 2);
    expect(find.text('First song'), findsOneWidget);
    tracks.add(
      const Track(
        id: '2',
        title: 'Second song',
        artist: 'Band',
        source: 'Music',
      ),
    );
    await tester.tap(find.byIcon(Icons.home_rounded).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Library').first);
    await tester.pumpAndSettle();
    expect(find.text('First song'), findsOneWidget);
    expect(find.text('Second song'), findsNothing);
    expect(telegram.scans, initialScans);

    final list = find.byKey(
      const PageStorageKey(('music-collection', 'All songs')),
    );
    await tester.drag(list, const Offset(0, 450));
    await tester.pumpAndSettle();
    expect(find.text('Second song'), findsOneWidget);
    expect(telegram.scans, initialScans + 2);
  });

  testWidgets(
    'refresh queues only missing media and preserves saved files across repeats and restart',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final png = File('test/fixtures/cover.png').readAsBytesSync();
      Track song(int i) => Track(
        id: '$i',
        title: 'Song $i',
        artist: 'Artist',
        source: 'Music',
        fileId: i + 1,
      );
      final tracks = List.generate(43, song);
      late Directory directory;
      late MediaCache disk;
      final stamps = <String, DateTime>{};
      await tester.runAsync(() async {
        directory = await Directory.systemTemp.createTemp('auralis-refresh-');
        disk = MediaCache(directory);
        final writer = LyricsRepository(cache: () => disk);
        for (var i = 0; i < 43; i++) {
          if (i < 40 || i == 41) {
            await disk.write(tracks[i], 'art', png);
          }
          if (i < 40 || i == 40) {
            await writer.persist(tracks[i], Lyrics.parse('[00:01]Saved $i'));
          }
        }
        writer.close();
        await for (final file in directory.list()) {
          await File(file.path).setLastModified(DateTime(2000));
          stamps[file.path] = await File(file.path).lastModified();
        }
      });
      final settings = MemorySettings()
        ..automaticLyrics = false
        ..selectedChannels = [const MusicChat(1, 'Music')];
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy((_) async => {}),
        settings,
      );
      final telegram = RefreshTelegram(disk, tracks, png);
      addTearDown(() async {
        if (telegram.pause?.isCompleted == false) telegram.pause!.complete();
        await tester.pumpWidget(const SizedBox());
        var closed = false;
        // Keep pumping until shutdown itself finishes; disk completion can
        // schedule more work after a momentarily empty pending-file set.
        final cleanup = Future.wait([
          player.shutdown(),
          telegram.shutdown(),
          MediaCache.drain(directory),
        ]).whenComplete(() => closed = true);
        for (var i = 0; i < 1500 && !closed; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(
          closed,
          isTrue,
          reason: 'Shutdown did not drain the media cache',
        );
        await cleanup;
        await tester.runAsync(() => directory.delete(recursive: true));
      });
      final counts = <String>[];
      Future<void> refresh() async {
        await tester.pumpAndSettle();
        await tester.drag(
          find.byKey(const PageStorageKey('music-browse-grid')),
          const Offset(0, 320),
        );
        await tester.pump();
      }

      Future<void> until(bool Function() complete) async {
        for (var i = 0; i < 1500; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump(const Duration(milliseconds: 50));
          final label = find.byKey(const ValueKey('browse-cache-status'));
          if (label.evaluate().isNotEmpty) {
            counts.add(tester.widget<Text>(label).data!);
          }
          if (complete()) return;
        }
        fail(
          'Refresh did not finish: scans=${telegram.scans}, checks=${telegram.checks}, artwork=${telegram.artworkRequests}, lyrics=${telegram.lyricRequests}, counts=${counts.isEmpty ? '' : counts.last}',
        );
      }

      bool caching() => tester
          .widget<Text>(find.byKey(const ValueKey('browse-cache-status')))
          .data!
          .startsWith('Caching');
      await tester.pumpWidget(AuralisApp(player: player, telegram: telegram));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Browse'));
      await tester.pumpAndSettle();
      telegram.pause = Completer<void>();
      await refresh();
      await until(() => telegram.artworkRequests.isNotEmpty);
      expect(find.text('Caching 0 / 3'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.byType(RefreshProgressIndicator), findsNothing);
      telegram.pause!.complete();
      await until(() => telegram.lyricRequests.length == 2 && !caching());
      expect(telegram.artworkRequests, ['40', '42']);
      expect(telegram.lyricRequests, ['41', '42']);
      await until(() => !MediaCache.hasPending(directory));
      for (final entry in stamps.entries) {
        expect(
          await tester.runAsync(() => File(entry.key).lastModified()),
          entry.value,
        );
      }
      Future<void> fullyCachedRefresh() async {
        counts.clear();
        final scans = telegram.scans, checks = telegram.checks;
        await refresh();
        final total = tracks.length;
        final summary = find.text(
          'Artwork $total/$total · Lyrics $total/$total',
        );
        await until(
          () =>
              telegram.scans > scans &&
              telegram.checks >= checks + total &&
              summary.evaluate().isNotEmpty,
        );
        expect(counts.where((text) => text.startsWith('Caching')), isEmpty);
        expect(telegram.artworkRequests, ['40', '42']);
        expect(telegram.lyricRequests, ['41', '42']);
      }

      await fullyCachedRefresh();
      expect(find.text('Artwork 43/43 · Lyrics 43/43'), findsOneWidget);
      // Recreate the repository, then verify all 43 disk entries (beyond its 32-item memory limit).
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(AuralisApp(player: player, telegram: telegram));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Browse'));
      await tester.pumpAndSettle();
      await fullyCachedRefresh();
      tracks.add(song(43));
      telegram.pause = Completer<void>();
      await refresh();
      await until(() => telegram.artworkRequests.length == 3);
      expect(find.text('Caching 0 / 1'), findsOneWidget);
      telegram.pause!.complete();
      await until(() => telegram.lyricRequests.length == 3 && !caching());
      expect(telegram.artworkRequests.last, '43');
      expect(telegram.lyricRequests.last, '43');
      final blocked = song(44);
      final lyricPath = Directory(
        '${directory.path}/${disk.key(blocked)}.lyrics',
      );
      await tester.runAsync(() => lyricPath.create());
      tracks.add(blocked);
      await refresh();
      await until(
        () => find.text('Artwork 45/45 · Lyrics 44/45').evaluate().isNotEmpty,
      );
      expect(await tester.runAsync(() => lyricPath.exists()), isTrue);
      await tester.tap(find.byKey(const ValueKey('browse-cache-status')));
      await tester.pumpAndSettle();
      expect(find.text('Library cache'), findsOneWidget);
      expect(find.text('Artist\nCouldn’t save lyrics'), findsOneWidget);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      await tester.runAsync(() => lyricPath.delete());
      await refresh();
      await until(
        () => find.text('Artwork 45/45 · Lyrics 45/45').evaluate().isNotEmpty,
      );
      expect(
        await tester.runAsync(() => File(lyricPath.path).exists()),
        isTrue,
      );
      expect(telegram.lyricRequests.where((id) => id == '44'), hasLength(1));
      expect(tester.takeException(), isNull);
      // Exercise teardown with disk work that originates in the fake clock too.
      unawaited(disk.write(song(999), 'art', png));
      expect(MediaCache.hasPending(directory), isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
