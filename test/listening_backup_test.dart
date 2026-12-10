import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:auralis/app.dart';
import 'package:auralis/data_backup.dart';
import 'package:auralis/data_files.dart';
import 'package:auralis/listening.dart';
import 'package:auralis/models.dart';
import 'package:auralis/player.dart';
import 'package:auralis/stats_view.dart';
import 'package:auralis/storage.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:auralis/video_playback_data.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'fakes.dart';

const song = Track(
  id: '-1:1',
  title: 'Evening waves',
  artist: 'Original artist',
  source: 'Music',
  fileId: 1,
  size: 100,
  duration: Duration(minutes: 2),
);

class SampleAudio extends FakeAudio {
  @override
  Future<void> open(String uri, {bool play = true, Duration? start}) async {
    position = Duration.zero;
    await super.open(uri, play: play, start: start);
  }

  void sample({
    Duration advance = Duration.zero,
    bool? isPlaying,
    bool? isBuffering,
  }) {
    position += advance;
    if (isPlaying != null) playing = isPlaying;
    if (isBuffering != null) buffering = isBuffering;
    notifyListeners();
  }
}

class MemoryDataSettings extends MemorySettings {
  List<int>? recovery;
  @override
  Future<void> replaceSnapshot(
    Map<String, dynamic> data,
    List<int> backup,
  ) async {
    recovery = backup;
    applyJson(data);
  }
}

class ChosenFiles extends DataFiles {
  String? chosenSave = testExportPath('export.json'), chosenOpen;
  final contents = <String, String>{};
  @override
  Future<String?> savePath(String name) async => chosenSave;
  @override
  Future<String?> openBackup() async => chosenOpen;
  @override
  Future<String> read(String path) async => contents[path]!;
  @override
  Future<void> write(String path, String text) async {
    contents[path] = text;
  }
}

void main() {
  setUpAll(() async {
    final font = File(
      Platform.isWindows
          ? 'C:/Windows/Fonts/segoeui.ttf'
          : '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
    );
    if (font.existsSync()) {
      await (FontLoader('Segoe UI')
            ..addFont(font.readAsBytes().then((b) => ByteData.sublistView(b))))
          .load();
    }
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  test('media preferences round-trip and old backups retain safe defaults', () {
    final direction = TranslationDirection.between(
      TranslationLanguage.korean,
      TranslationLanguage.bengali,
    )!;
    final settings = MemorySettings()
      ..libraryScrollDirection = LibraryScrollDirection.horizontal
      ..translationDirection = direction
      ..lyricsFirst = LyricsSource.lyricsOvh
      ..lyricsFallback = LyricsSource.lrclib
      ..translationFirst = TranslationSource.myMemory
      ..translationFallback = TranslationSource.google;
    final saved = DataBackup.parse(
      DataBackup.create(settings, DateTime.now()).encode(),
    );
    final restored = MemorySettings()..applyJson(saved.snapshot);
    expect(restored.libraryScrollDirection, LibraryScrollDirection.horizontal);
    expect(
      () => DataBackup.validateSnapshot({
        ...saved.snapshot,
        'libraryScrollDirection': 'diagonal',
      }),
      throwsFormatException,
    );
    final navigationBackup = DataBackup.parse(
      DataBackup.create(
        settings,
        DateTime.now(),
        sections: {BackupSection.preferences},
      ).encode(),
    );
    expect(navigationBackup.snapshot['libraryScrollDirection'], 'horizontal');
    expect(restored.translationDirection, direction);
    expect(saved.snapshot['translationDirection'], 'ko:bn');
    expect(
      () => DataBackup.validateSnapshot({
        ...saved.snapshot,
        'translationDirection': 'ko:unknown',
      }),
      throwsFormatException,
    );
    expect(restored.lyricsFirst, LyricsSource.lyricsOvh);
    expect(restored.translationFirst, TranslationSource.myMemory);
    restored.applyJson({
      ...saved.snapshot,
      'artworkPreload': 50,
      'keepArtwork': false,
    });
    expect(restored.toJson().containsKey('artworkPreload'), isFalse);
    expect(restored.toJson().containsKey('keepArtwork'), isFalse);
    final legacy = {...saved.snapshot}
      ..removeWhere(
        (key, _) => const {
          'automaticLyrics',
          'automaticTranslation',
          'keepArtwork',
          'artworkPreload',
          'lyricsFirst',
          'lyricsFallback',
          'translationFirst',
          'translationFallback',
          'translationDirection',
          'libraryScrollDirection',
        }.contains(key),
      );
    DataBackup.validateSnapshot(legacy);
    restored.applyJson(legacy);
    expect(restored.libraryScrollDirection, LibraryScrollDirection.vertical);
    expect(restored.automaticLyrics && restored.automaticTranslation, isTrue);
    expect(
      () => DataBackup.validateSnapshot({
        ...saved.snapshot,
        'artworkPreload': -1,
      }),
      throwsFormatException,
    );
  });

  test('observed active playback counts; seeks, buffering, pauses and long gaps do not inflate time', () async {
    final audio = SampleAudio()..duration = song.duration;
    var elapsed = Duration.zero;
    final base = DateTime(2026, 10, 20, 12);
    final settings = MemorySettings();
    final player = PlayerController(
      audio,
      TelegramStreamProxy((_) async => {}),
      settings,
      now: () => base.add(elapsed),
      elapsed: () => elapsed,
    );
    addTearDown(player.shutdown);
    await player.play(song);
    void tick({
      bool? playing,
      bool? buffering,
      int milliseconds = 1000,
      bool advance = true,
    }) {
      elapsed += Duration(milliseconds: milliseconds);
      audio.sample(
        advance: advance ? Duration(milliseconds: milliseconds) : Duration.zero,
        isPlaying: playing,
        isBuffering: buffering,
      );
    }

    for (var i = 0; i < 40; i++) {
      tick();
    }
    expect(settings.listening.milliseconds, 40000);
    expect(settings.listening.plays, 1);
    audio.sample(isPlaying: false);
    tick(milliseconds: 10000, advance: false);
    audio.sample(isPlaying: true);
    for (var i = 0; i < 5; i++) {
      tick();
    }
    audio.sample(isBuffering: true);
    tick(milliseconds: 3000, advance: false);
    audio.sample(isBuffering: false);
    expect(settings.listening.milliseconds, 45000);
    await player.seek(const Duration(hours: 1));
    expect(settings.listening.milliseconds, 45000);
    tick();
    await player.seek(const Duration(seconds: 2));
    tick();
    tick(milliseconds: 3600000);
    expect(settings.listening.milliseconds, 47000);
    tick();
    expect(settings.listening.milliseconds, 48000);
    expect(settings.listening.plays, 1);
    await player.flushListeningStats();
  });

  test('short tracks qualify at half duration and a repeated track can qualify again', () async {
    final audio = SampleAudio()..duration = const Duration(seconds: 10);
    var elapsed = Duration.zero;
    final settings = MemorySettings();
    final player = PlayerController(
      audio,
      TelegramStreamProxy((_) async => {}),
      settings,
      now: () => DateTime(2026, 10, 20).add(elapsed),
      elapsed: () => elapsed,
    );
    addTearDown(player.shutdown);
    await player.play(song);
    for (var i = 0; i < 5; i++) {
      elapsed += const Duration(seconds: 1);
      audio.sample(advance: const Duration(seconds: 1));
    }
    expect(settings.listening.plays, 1);
    player.toggleRepeat();
    player.toggleRepeat();
    audio.onCompleted!();
    await Future<void>.delayed(Duration.zero);
    for (var i = 0; i < 5; i++) {
      elapsed += const Duration(seconds: 1);
      audio.sample(advance: const Duration(seconds: 1));
    }
    expect(settings.listening.plays, 2);
    expect(settings.listening.milliseconds, 10000);
    player.toggleRepeat();
    audio.sample(isPlaying: false);
    audio.onCompleted!();
    await Future<void>.delayed(Duration.zero);
    await player.seek(Duration.zero);
    audio.sample(isPlaying: true);
    for (var i = 0; i < 5; i++) {
      elapsed += const Duration(seconds: 1);
      audio.sample(advance: const Duration(seconds: 1));
    }
    expect(settings.listening.plays, 3);
    expect(settings.listening.milliseconds, 15000);
  });

  test('day splitting, metadata and JSON statistics round-trip', () {
    const tricky = Track(
      id: '-9:1',
      title: '=HYPERLINK("test")\nwords',
      artist: '@Artist',
      source: 'Music, channel',
    );
    final stats = ListeningStats()
      ..record(tricky, 2000, 1, DateTime(2026, 10, 21, 0, 0, 1));
    expect(stats.days['2026-10-20']!.milliseconds, 1000);
    expect(stats.days['2026-10-21']!.milliseconds, 1000);
    expect(stats.days['2026-10-21']!.plays, 1);
    final restored = ListeningStats.fromJson(
      jsonDecode(jsonEncode(stats.toJson())),
    );
    expect(restored.toJson(), stats.toJson());
    expect(restored.topArtists.single.key, '@Artist');
    final longStats = ListeningStats()
      ..record(
        Track(
          id: 'long',
          title: 'x' * 2000,
          artist: 'y' * 2000,
          source: 'z' * 2000,
        ),
        1000,
        0,
        DateTime(2026, 10, 21),
      );
    expect(
      ListeningStats.fromJson(longStats.toJson()).tracks['long']!.title.length,
      1000,
    );
    final invalid = stats.toJson();
    (invalid['days'] as Map)['2026-10-20']['milliseconds'] = -1;
    expect(() => ListeningStats.fromJson(invalid), throwsFormatException);
  });

  test('backup integrity and schema are validated before playback or settings change', () async {
    final settings = MemorySettings()..favoriteIds = {song.id};
    final audio = FakeAudio()..playing = true;
    final player =
        PlayerController(audio, TelegramStreamProxy((_) async => {}), settings)
          ..queue.add(song)
          ..index = 0;
    addTearDown(player.shutdown);
    final good = DataBackup.create(settings, DateTime(2026, 10, 20));
    final encoded = good.encode();
    expect(DataBackup.parse(encoded).snapshot, settings.toJson());
    expect(encoded, isNot(contains('apiHash')));
    expect(encoded, isNot(contains('fileId')));
    expect(
      () => DataBackup.parse(
        encoded.replaceFirst('"volume": 70.0', '"volume": 71.0'),
      ),
      throwsFormatException,
    );
    final json = jsonDecode(encoded) as Map<String, dynamic>;
    json['version'] = 99;
    expect(() => DataBackup.parse(jsonEncode(json)), throwsFormatException);
    good.snapshot['volume'] = 400;
    await expectLater(player.restoreBackup(good), throwsFormatException);
    expect(settings.favoriteIds, {song.id});
    expect(settings.volume, 70);
    expect(player.queue, [song]);
    expect(audio.playing, isTrue);
  });

  test(
    'expanded backups restore only selected settings and activity on disk',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'auralis-backup-options-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final settings = AppSettings(File('${dir.path}/settings.json'))
        ..volume = 31
        ..lyricsFirst = LyricsSource.lrclib
        ..recentIds = ['-7:1'];
      settings.hiddenMusicChannelIds.add(-7);
      settings.videoPlayback.seekSeconds = 17;
      settings.videoPlayback.gpuNext = true;
      settings.musicVisualizer.palette = 'sunset';
      final candidate = MemorySettings()
        ..volume = 80
        ..lyricsFirst = LyricsSource.lyricsOvh
        ..lyricsFallback = null
        ..recentIds = ['-9:1'];
      candidate.hiddenMusicChannelIds.add(-9);
      candidate.videoPlayback.seekSeconds = 24;
      candidate.musicVisualizer.palette = 'ocean';
      final source = VideoSource.telegram(song);
      final now = DateTime.utc(2026, 12, 6);
      settings.videoPlayback.recordWatching(
        source,
        const Duration(seconds: 2),
        newPlay: true,
        at: now,
      );
      candidate.videoPlayback
        ..recordVideo(source, at: now)
        ..setWatched(source, true)
        ..recordWatching(
          source,
          const Duration(seconds: 32),
          newPlay: true,
          at: now,
        );

      final backup = DataBackup.parse(
        DataBackup.create(
          candidate,
          now,
          sections: {
            BackupSection.lyrics,
            BackupSection.videoHistory,
            BackupSection.videoControls,
            BackupSection.hiddenChannels,
          },
        ).encode(),
      );
      expect(
        backup.sections,
        unorderedEquals([
          BackupSection.lyrics,
          BackupSection.videoHistory,
          BackupSection.videoControls,
          BackupSection.hiddenChannels,
        ]),
      );
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy((_) async => {}),
        settings,
      );
      addTearDown(player.shutdown);
      await player.restoreBackup(backup);

      final disk = AppSettings(settings.file);
      await disk.load();
      for (final restored in [settings, disk]) {
        expect(restored.volume, 31);
        expect(restored.recentIds, ['-7:1']);
        expect(restored.musicVisualizer.palette, 'sunset');
        expect(restored.lyricsFirst, LyricsSource.lyricsOvh);
        expect(restored.hiddenMusicChannelIds, {-9});
        expect(restored.videoPlayback.seekSeconds, 24);
        expect(restored.videoPlayback.gpuNext, isTrue);
        expect(restored.videoPlayback.isWatched(source), isTrue);
        expect(restored.videoPlayback.watchTime, const Duration(seconds: 2));
      }
      final recovery = DataBackup.parse(
        await File('${dir.path}/auralis-before-restore.json').readAsString(),
      );
      await player.restoreBackup(recovery);
      expect(settings.videoPlayback.seekSeconds, 17);
      expect(settings.videoPlayback.isWatched(source), isFalse);
      expect(settings.hiddenMusicChannelIds, {-7});
      final watching = DataBackup.parse(
        DataBackup.create(
          candidate,
          now,
          sections: {BackupSection.watching},
        ).encode(),
      );
      expect(watching.sections.single, BackupSection.watching);
      await player.restoreBackup(watching);
      final watchingDisk = AppSettings(settings.file);
      await watchingDisk.load();
      expect(watchingDisk.videoPlayback.watchTime, const Duration(seconds: 32));
      expect(
        watchingDisk.videoPlayback.watchingDays,
        candidate.videoPlayback.watchingDays,
      );
      expect(watchingDisk.videoPlayback.isWatched(source), isFalse);
    },
  );

  test('restore writes valid data atomically and leaves a portable UTF-8 recovery backup', () async {
    final dir = await Directory.systemTemp.createTemp('auralis-restore-');
    addTearDown(() => dir.delete(recursive: true));
    final settings = AppSettings(File('${dir.path}/settings.json'))
      ..volume = 23
      ..favoriteIds = {song.id}
      ..playlists = {
        '夜の音楽': [song.id],
      };
    settings.listening.record(song, 5000, 0, DateTime(2026, 10, 20));
    await settings.save();
    final candidate = MemorySettings()
      ..volume = 82
      ..favoriteIds = {'-2:2'}
      ..selectedChannels = [const MusicChat(-2, 'New channel')];
    candidate.listening.record(song, 60000, 1, DateTime(2026, 10, 21));
    final audio = FakeAudio()..playing = true;
    final player =
        PlayerController(audio, TelegramStreamProxy((_) async => {}), settings)
          ..queue.add(song)
          ..index = 0;
    addTearDown(player.shutdown);
    await player.restoreBackup(
      DataBackup.create(candidate, DateTime(2026, 10, 21)),
    );
    expect(settings.toJson(), candidate.toJson());
    expect(player.queue, isEmpty);
    expect(audio.playing, isFalse);
    expect(audio.volumes.last, 82);
    final disk = AppSettings(settings.file);
    await disk.load();
    expect(disk.toJson(), candidate.toJson());
    final recovery = DataBackup.parse(
      await File('${dir.path}/auralis-before-restore.json').readAsString(),
    );
    expect(recovery.snapshot['playlists'], {
      '夜の音楽': [song.id],
    });
    expect(recovery.snapshot['volume'], 23);
    await player.restoreBackup(recovery);
    expect(settings.volume, 23);
    expect(settings.listening.milliseconds, 5000);
  });

  test(
    'a failed restore write leaves current settings and on-disk data intact',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'auralis-failed-restore-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final settings = AppSettings(File('${dir.path}/settings.json'))
        ..volume = 23;
      await settings.save();
      final original = await settings.file.readAsString();
      await Directory('${dir.path}/auralis-before-restore.json').create();
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy((_) async => {}),
        settings,
      );
      addTearDown(player.shutdown);
      await expectLater(
        player.restoreBackup(
          DataBackup.create(MemorySettings()..volume = 90, DateTime.now()),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(settings.volume, 23);
      expect(await settings.file.readAsString(), original);
    },
  );

  test(
    'real export files preserve Unicode and backup reads reject invalid bytes',
    () async {
      final dir = await Directory.systemTemp.createTemp('auralis-data-files-');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/backup.json';
      const files = DataFiles();
      final settings = MemorySettings()
        ..playlists = {
          '音楽': [song.id],
        };
      final text = DataBackup.create(settings, DateTime.now()).encode();
      await files.write(path, text);
      expect(DataBackup.parse(await files.read(path)).snapshot['playlists'], {
        '音楽': [song.id],
      });
      await File(path).writeAsBytes([255, 255]);
      await expectLater(files.read(path), throwsFormatException);
    },
  );

  testWidgets('open listening stats refresh when synced settings arrive', (
    tester,
  ) async {
    final settings = MemorySettings();
    final player = PlayerController(
      FakeAudio(),
      TelegramStreamProxy((_) async => {}),
      settings,
    );
    addTearDown(player.shutdown);
    await tester.pumpWidget(
      MaterialApp(home: StatsDataDialog(player: player, fullscreen: true)),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Your listening timeline will appear here.'),
      findsOneWidget,
    );

    final synced = MemorySettings();
    synced.listening.record(song, 125000, 2, DateTime.now());
    settings.applyJson(synced.toJson());
    player.refreshSettings();
    await tester.pumpAndSettle();
    expect(
      find.text('Your listening timeline will appear here.'),
      findsNothing,
    );
    expect(find.text('2m 5s'), findsWidgets);
    expect(find.text(song.title), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('monthly bars show every value at large text sizes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final points = [
      for (var i = 0; i < months.length; i++)
        (
          label: months[i],
          day: ListeningDay(milliseconds: i * 3600000, plays: i * 51),
        ),
    ];

    for (final plays in [false, true]) {
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ListeningBars(
                points: points,
                plays: plays,
                showValues: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (var i = 0; i < months.length; i++) {
        final value = plays ? '${i * 51}' : listeningTime(i * 3600000);
        final period = find.byTooltip(
          '${months[i]} · ${plays ? '$value plays' : value}',
        );
        expect(
          find.descendant(of: period, matching: find.text(value)),
          findsOneWidget,
        );
      }
      expect(
        tester.getTopLeft(find.text('Dec')).dy,
        greaterThan(tester.getTopLeft(find.text('Jan')).dy),
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'compact stats show the overview and keep rankings usable with large text',
    (tester) async {
      final settings = MemoryDataSettings()..reducedMotion = true;
      settings.listening.record(song, 125000, 2, DateTime.now());
      final before = jsonEncode(settings.listening.toJson());
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy((_) async => {}),
        settings,
      );
      addTearDown(player.shutdown);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      for (final (size, scale) in [
        (const Size(360, 480), 1.0),
        (const Size(320, 568), 2.0),
        (const Size(1280, 800), 1.0),
      ]) {
        tester.view.physicalSize = size;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(
              textTheme: ThemeData.dark().textTheme.apply(
                fontFamily: 'Segoe UI',
              ),
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: StatsDataDialog(player: player, files: ChosenFiles()),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Listened'), findsOneWidget);
        await tester.ensureVisible(find.text('7 days'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('7 days'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Play count'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Play count'));
        await tester.pumpAndSettle();
        expect(find.text('Daily activity in the last 7 days'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(ListeningBars),
            matching: find.text('2'),
          ),
          findsOneWidget,
        );
        final tabs = find.byKey(const ValueKey('stats-ranking-tabs'));
        await tester.ensureVisible(tabs);
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(of: tabs, matching: find.text('Artists')),
        );
        await tester.pumpAndSettle();
        expect(find.text(song.artist), findsOneWidget);
        expect(find.text(song.title), findsNothing);
        await tester.tap(
          find.descendant(of: tabs, matching: find.text('Tracks')),
        );
        await tester.pumpAndSettle();
        expect(find.text(song.title), findsOneWidget);
        expect(find.text('Export backup'), findsNothing);
        expect(jsonEncode(settings.listening.toJson()), before);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }
      // An empty history must also render a finite, zero-valued activity chart.
      settings.listening = ListeningStats();
      await tester.pumpWidget(
        MaterialApp(home: StatsDataDialog(player: player)),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Play some music'), findsOneWidget);
      expect(find.byKey(const ValueKey('stats-ranking-tabs')), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'stats layouts and dedicated backup export, restore preview and cancellation',
    (tester) async {
      final settings = MemoryDataSettings()
        ..reducedMotion = true
        ..favoriteIds = {song.id};
      settings.listening.record(song, 125000, 2, DateTime.now());
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy((_) async => {}),
        settings,
      );
      addTearDown(player.shutdown);
      final files = ChosenFiles();
      final boundary = GlobalKey();
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      Widget view({bool backup = false}) => MaterialApp(
        theme: ThemeData.dark().copyWith(
          textTheme: ThemeData.dark().textTheme.apply(fontFamily: 'Segoe UI'),
        ),
        home: Scaffold(
          body: RepaintBoundary(
            key: boundary,
            child: StatsDataDialog(
              player: player,
              files: files,
              openBackupSection: backup,
            ),
          ),
        ),
      );
      await tester.pumpWidget(view());
      await tester.pumpAndSettle();
      for (final size in [const Size(1280, 800), const Size(360, 480)]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(find.text('2m 5s'), findsWidgets);
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final render =
              boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await render.toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File('docs/screenshots/stats-${size.width.toInt()}.png')
              .writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      Future<void> click(String label) async {
        await tester.ensureVisible(find.text(label));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      expect(find.text('Export CSV'), findsNothing);
      expect(find.text('Export JSON'), findsNothing);
      expect(find.text('Backup & Restore'), findsNothing);

      await tester.pumpWidget(view(backup: true));
      await tester.pumpAndSettle();
      final submit = find.byKey(const ValueKey('export-backup-submit'));
      files.chosenSave = settings.file.absolute.path;
      await click('Export backup');
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(files.contents, isEmpty);
      expect(
        find.text(
          'Choose a destination outside Auralis’s internal app-data folder.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Close export'));
      await tester.pumpAndSettle();

      files.chosenSave = testExportPath('backup.json');
      await click('Export backup');
      final sectionCount = BackupSection.values.length;
      expect(
        find.text('$sectionCount of $sectionCount sections selected'),
        findsOneWidget,
      );
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(
        DataBackup.parse(files.contents[testExportPath('backup.json')]!)
            .snapshot['favoriteIds'],
        [song.id],
      );

      files.chosenSave = testExportPath('favorites-only.json');
      await click('Export backup');
      await tester.tap(find.byTooltip('Deselect all'));
      await tester.pumpAndSettle();
      expect(find.text('0 of $sectionCount sections selected'), findsOneWidget);
      expect(tester.widget<FilledButton>(submit).onPressed, isNull);
      await tester.tap(find.byTooltip('Select all'));
      await tester.pumpAndSettle();
      expect(
        find.text('$sectionCount of $sectionCount sections selected'),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Deselect all'));
      await tester.pumpAndSettle();
      await click('Favorites');
      final summary = find.text('1 of $sectionCount sections selected');
      await tester.ensureVisible(summary);
      await tester.pumpAndSettle();
      expect(summary.hitTestable(), findsOneWidget);
      await tester.tap(submit);
      await tester.pumpAndSettle();
      final partial = DataBackup.parse(files.contents[files.chosenSave]!);
      expect(partial.isPartial, isTrue);
      expect(partial.snapshot, {
        'favoriteIds': [song.id],
      });
      final previousListening = settings.listening.toJson();
      settings
        ..favoriteIds = {'-3:3'}
        ..volume = 36
        ..playlists = {
          'Keep this list': [song.id],
        };
      files.chosenOpen = files.chosenSave;
      await click('Restore backup');
      expect(find.textContaining('Sections: Favorites.'), findsOneWidget);
      expect(find.textContaining('Other sections are kept.'), findsOneWidget);
      await tester.tap(find.text('Restore'));
      await tester.pumpAndSettle();
      expect(settings.favoriteIds, {song.id});
      expect(settings.volume, 36);
      expect(settings.playlists, {
        'Keep this list': [song.id],
      });
      expect(settings.listening.toJson(), previousListening);

      files.chosenSave = null;
      final before = files.contents.length;
      await click('Export backup');
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(
        submit,
        findsOneWidget,
        reason: 'Cancel keeps the section picker open',
      );
      expect(files.contents.length, before);
      await tester.tap(find.byTooltip('Close export'));
      await tester.pumpAndSettle();
      final candidate = MemorySettings()
        ..favoriteIds = {'-9:9'}
        ..volume = 55;
      files.chosenOpen = testExportPath('restore.json');
      files.contents[files.chosenOpen!] = DataBackup.create(
        candidate,
        DateTime.now(),
      ).encode();
      await click('Restore backup');
      expect(
        find.textContaining('Telegram sign-in: not included.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(settings.favoriteIds, {song.id});
      await click('Restore backup');
      await tester.tap(find.text('Restore'));
      await tester.pumpAndSettle();
      expect(settings.favoriteIds, {'-9:9'});
      expect(settings.volume, 55);
      expect(settings.recovery, isNotNull);
      expect(
        find.textContaining('This backup has no Telegram sign-in'),
        findsOneWidget,
      );
      files.contents[files.chosenOpen!] = '{broken';
      await click('Restore backup');
      expect(settings.favoriteIds, {'-9:9'});
      expect(find.textContaining('Unexpected'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Android restore reports provider errors, retries and keeps committed settings after refresh fails',
    (tester) async {
      const channel = MethodChannel('app.auralis/platform');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final settings = MemoryDataSettings()..volume = 23;
      final candidate = MemorySettings()..volume = 55;
      final bytes = utf8.encode(
        DataBackup.create(candidate, DateTime.now()).encode(),
      );
      var denied = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'openDocument') {
          return 'content://test.documents/backup.json';
        }
        if (call.method == 'readDocument') {
          if (denied) {
            throw PlatformException(
              code: 'document_permission',
              message: 'Select the backup again using the system file picker.',
            );
          }
          return bytes;
        }
        throw StateError('Unexpected call: ${call.method}');
      });
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy((_) async => {}),
        settings,
      );
      addTearDown(player.shutdown);
      await tester.pumpWidget(
        MaterialApp(
          home: StatsDataDialog(
            player: player,
            files: const AndroidDataFiles(),
            openBackupSection: true,
            onRestored: () async => throw StateError('Refresh failed'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restore backup'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Restore failed (document_permission)'),
        findsOneWidget,
      );
      expect(settings.volume, 23);
      expect(settings.recovery, isNull);
      denied = false;
      await tester.tap(find.text('Restore backup'));
      await tester.pumpAndSettle();
      expect(find.text('Restore this backup?'), findsOneWidget);
      await tester.tap(find.text('Restore'));
      await tester.pumpAndSettle();
      expect(settings.volume, 55);
      expect(settings.recovery, isNotNull);
      expect(find.textContaining('Settings restored.'), findsOneWidget);
      expect(find.textContaining('Reopen the Library'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('backup actions fit compact Settings, desktop, and large text', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync(
      'auralis-backup-menu',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    final settings = AppSettings(File(p.join(directory.path, 'settings.json')))
      ..reducedMotion = true;
    final recovery = File(
      p.join(settings.file.parent.path, 'auralis-before-restore.json'),
    );
    final backup = DataBackup.create(settings, DateTime.now()).encode();
    recovery.writeAsStringSync(backup);
    final files = ChosenFiles()..contents[recovery.path] = backup;
    final player = PlayerController(
      FakeAudio(),
      TelegramStreamProxy((_) async => {}),
      settings,
    );
    final td = TelegramService(
      Directory('unused'),
      MemoryVault(),
      transport: FakeTd(),
    );
    addTearDown(player.shutdown);
    addTearDown(td.shutdown);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 480);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: AuralisApp(player: player, telegram: td, dataFiles: files),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('Listening stats'), findsNothing);
    await tester.tap(find.byTooltip('Library'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Settings').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-search')), findsOneWidget);
    await tester.ensureVisible(find.text('Storage & backup'));
    await tester.tap(find.text('Storage & backup'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Listening stats'));
    await tester.tap(find.text('Listening stats'));
    await tester.pumpAndSettle();
    expect(find.byType(StatsDataDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(StatsDataDialog), findsNothing);
    await tester.ensureVisible(find.text('Backup & Restore'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Backup & Restore'));
    await tester.pumpAndSettle();
    final export = find.widgetWithText(ListTile, 'Export backup');
    final restore = find.widgetWithText(ListTile, 'Restore backup');
    final recoveryAction = find.widgetWithText(
      ListTile,
      'Restore recovery copy',
    );
    for (final size in [const Size(1280, 720), const Size(360, 480)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(export.hitTestable(), findsOneWidget);
      expect(restore.hitTestable(), findsOneWidget);
      expect(recoveryAction.hitTestable(), findsOneWidget);
      final exportRect = tester.getRect(export);
      final restoreRect = tester.getRect(restore);
      expect(exportRect.center.dx, closeTo(size.width / 2, 1));
      expect(exportRect.width, lessThan(460));
      expect(exportRect.bottom, lessThan(restoreRect.top));
      expect(tester.takeException(), isNull);
    }
    await tester.runAsync(() async {
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('docs/screenshots/backup-360.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
    tester.view.physicalSize = const Size(320, 480);
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    await tester.ensureVisible(recoveryAction);
    await tester.pumpAndSettle();
    expect(recoveryAction.hitTestable(), findsOneWidget);
    await tester.tap(recoveryAction);
    await tester.pumpAndSettle();
    expect(find.text('Restore this backup?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(recoveryAction.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
