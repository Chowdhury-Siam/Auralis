import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:auralis/app.dart';
import 'package:auralis/models.dart';
import 'package:auralis/player.dart';
import 'package:auralis/storage.dart';
import 'package:auralis/sync/sync_coverage.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

const a = Track(
  id: '-1:1',
  title: 'Evening waves',
  artist: 'Original test artist',
  source: 'Music',
  fileId: 1,
  size: 100,
);
const b = Track(
  id: '-1:2',
  title: 'Morning light',
  artist: 'Original test artist',
  source: 'Music',
  fileId: 2,
  size: 100,
);

PlayerController makePlayer({AudioBackend? audio, AppSettings? settings}) =>
    PlayerController(
      audio ?? FakeAudio(),
      TelegramStreamProxy((_) async => {}),
      settings ?? (MemorySettings()..reducedMotion = true),
    );

class PendingAudio extends FakeAudio {
  final started = Completer<void>();
  final opening = Completer<void>();
  @override
  Future<void> open(String uri, {bool play = true, Duration? start}) async {
    started.complete();
    await opening.future;
    await super.open(uri, play: play, start: start);
  }
}

class PendingListeningSave extends MemorySettings {
  var saving = Completer<void>();

  @override
  Future<void> save() => saving.future;
}

class UnwritableSettings extends MemorySettings {
  @override
  Future<void> save() async =>
      throw const FileSystemException('Read-only fixture');
}

void main() {
  setUpAll(() async {
    // Use the checked-in CI font on every host: system font metrics can hide
    // off-screen action buttons on Windows while the Linux runner exposes them.
    await (FontLoader('Segoe UI')..addFont(
          rootBundle.load('assets/fonts/DejaVuSans.ttf'),
        ))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  test('shuffle toggles visibly active mode and restores the upcoming order without dropping additions', () async {
    final player = makePlayer()
      ..queue.addAll([a, b, a, b])
      ..index = 0;
    addTearDown(player.shutdown);
    player.shuffle();
    expect(player.shuffleEnabled, isTrue);
    expect(player.current, a);
    expect(player.queue.skip(1), unorderedEquals([b, a, b]));
    const added = Track(
      id: 'added',
      title: 'Added',
      artist: 'Artist',
      source: 'Music',
    );
    player.enqueue(added);
    player.shuffle();
    expect(player.shuffleEnabled, isFalse);
    expect(player.queue, [a, b, a, b, added]);
    await player.clear();
    expect(player.shuffleEnabled, isFalse);
  });

  test('favorites, ordered playlists, recent history and repeat mode survive real settings writes', () async {
    final dir = await Directory.systemTemp.createTemp('auralis-collections-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/settings.json');
    final player = makePlayer(settings: AppSettings(file));
    addTearDown(player.shutdown);
    await player.toggleFavorite(a);
    final name = await player.createPlaylist('  Night drive  ');
    await player.addToPlaylist(name, b);
    await player.addToPlaylist(name, a);
    await player.addToPlaylist(name, b);
    await expectLater(
      player.createPlaylist('night DRIVE'),
      throwsArgumentError,
    );
    expect(await player.renamePlaylist(name, 'Evening'), 'Evening');
    player.enqueue(a);
    player.enqueue(b);
    await player.playAt(0);
    await player.next();
    await player.playAt(0);
    player.toggleRepeat();
    player.toggleRepeat();
    await player.settings.save();
    final restored = AppSettings(file);
    await restored.load();
    expect(restored.favoriteIds, {a.id});
    expect(restored.playlists, {
      'Evening': [b.id, a.id],
    });
    expect(restored.recentIds, [a.id, b.id]);
    expect(restored.repeatMode, PlaybackRepeat.one);
    await player.removeFromPlaylist('Evening', b);
    await player.toggleFavorite(a);
    await player.deletePlaylist('Evening');
    await restored.load();
    expect(restored.favoriteIds, isEmpty);
    expect(restored.recentIds, [a.id, b.id]);
    expect(restored.playlists, isEmpty);
  });

  test(
    'song selections and queue navigation start over despite saved positions',
    () async {
      final settings = MemorySettings()
        ..portableMedia['musicPositions'] = {a.id: 12000, b.id: 34000};
      final audio = FakeAudio();
      final player = makePlayer(audio: audio, settings: settings);
      addTearDown(player.shutdown);

      await player.play(a, from: [a, b]);
      expect(audio.position, Duration.zero);
      expect(settings.portableMedia['musicPositions']?[a.id], 0);

      const position = Duration(seconds: 26);
      await player.seek(position);
      await player.setPlayback(false);
      await player.setPlayback(true);
      expect(audio.position, position);

      await player.next();
      expect(player.current, b);
      expect(audio.position, Duration.zero);
      expect(settings.portableMedia['musicPositions']?[b.id], 0);

      await player.previous();
      expect(player.current, a);
      expect(audio.position, Duration.zero);

      await player.seek(position);
      await player.play(a);
      expect(audio.position, Duration.zero);
    },
  );

  test(
    'transport resume restores the last played song after queue changes',
    () async {
      const position = Duration(seconds: 34);
      final settings = MemorySettings()
        ..portableMedia['musicPositions'] = {
          a.id: 12000,
          b.id: position.inMilliseconds,
        }
        ..portableMedia['musicSession'] = {
          'queue': {
            'tracks': [
              [a.id, a.title, a.source],
              [b.id, b.title, b.source],
            ],
            'current': b.id,
          },
        };
      final audio = FakeAudio();
      final player = PlayerController(
        audio,
        TelegramStreamProxy((_) async => {}),
        settings,
        offlineUri: (_) => Uri.file('/music/song.mp3'),
      );
      addTearDown(player.shutdown);

      player.reorder(0, 1);
      expect(player.queuedResumeTrack?.id, b.id);
      await player.setPlayback(true);
      expect(player.current?.id, b.id);
      expect(audio.position, position);
      await player.next(automatic: true);
      expect(player.current?.id, a.id);
      expect(audio.position, Duration.zero);
    },
  );

  test('a queue with no last played song starts from zero', () async {
    final settings = MemorySettings()
      ..portableMedia['musicPositions'] = {a.id: 12000};
    final player = makePlayer(settings: settings)..enqueue(a);
    addTearDown(player.shutdown);

    expect(player.queuedResumeTrack, isNull);
    await player.setPlayback(true);
    expect(player.current, a);
    expect(player.audio.position, Duration.zero);
  });

  test('a long queue saves the last played song for resume', () async {
    final settings = MemorySettings();
    final tracks = List.generate(
      SyncCoverage.maxQueue + 1,
      (index) => Track(
        id: '-1:${index + 1}',
        title: 'Track ${index + 1}',
        artist: '',
        source: 'Music',
      ),
    );
    PlayerController openPlayer() => PlayerController(
      FakeAudio(),
      TelegramStreamProxy((_) async => {}),
      settings,
      offlineUri: (_) => Uri.file('/music/song.mp3'),
    );

    final player = openPlayer();
    await player.play(tracks.last, from: tracks);
    const position = Duration(seconds: 23);
    await player.seek(position);
    await player.shutdown();

    final restored = openPlayer();
    addTearDown(restored.shutdown);
    expect(restored.queue, hasLength(SyncCoverage.maxQueue));
    expect(restored.queuedResumeTrack?.id, tracks.last.id);
    await restored.setPlayback(true);
    expect(restored.audio.position, position);
  });

  test('Undo does not replace a queue started after the dismissal', () async {
    final player = makePlayer();
    addTearDown(player.shutdown);
    await player.play(a, from: [a, b]);
    final undo = await player.dismissQueue();
    expect(undo, isNotNull);
    expect(player.queue, isEmpty);

    await player.play(b, from: [b]);
    await undo!();
    expect(player.queue, [b]);
    expect(player.current, b);
    expect(player.audio.playing, isTrue);
  });

  test('malformed collection fields are bounded and cannot supply stale playback file IDs', () async {
    final dir = await Directory.systemTemp.createTemp(
      'auralis-collection-input-',
    );
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/settings.json');
    await file.writeAsString(
      jsonEncode({
        'favoriteIds': ['', null, 12, a.id, a.id, 'x' * 201],
        'recentIds': List.generate(120, (i) => 'track-$i'),
        'repeatMode': 'unknown',
        'playlists': {
          '': [],
          'x' * 61: [],
          'Valid': [b.id, b.id, 4],
          'valid': [a.id],
        },
      }),
    );
    final settings = AppSettings(file);
    await settings.load();
    expect(settings.favoriteIds, {a.id});
    expect(settings.recentIds.length, 100);
    expect(settings.playlists, {
      'Valid': [b.id],
    });
    expect(settings.repeatMode, PlaybackRepeat.off);
    await settings.save();
    expect(await file.readAsString(), isNot(contains('fileId')));
  });

  test(
    'play next preserves the current queue entry even when IDs repeat',
    () async {
      final player = makePlayer();
      addTearDown(player.shutdown);
      player.enqueue(a);
      player.enqueue(b);
      await player.playAt(0);
      player.playNext(a);
      expect(player.queue, [a, a, b]);
      expect(player.index, 0);
      await player.next();
      expect(player.index, 1);
      await player.next();
      expect(player.current, b);
    },
  );

  test(
    'repeat one restarts a completed track but manual Next still advances',
    () async {
      final audio = FakeAudio();
      final player = makePlayer(audio: audio);
      addTearDown(player.shutdown);
      player.enqueue(a);
      player.enqueue(b);
      await player.playAt(0);
      player.toggleRepeat();
      player.toggleRepeat();
      audio.position = const Duration(minutes: 2);
      audio.playing = false;
      audio.onCompleted!();
      await Future<void>.delayed(Duration.zero);
      expect(player.index, 0);
      expect(audio.position, Duration.zero);
      expect(audio.playing, isTrue);
      await player.next();
      expect(player.index, 1);
      player.toggleRepeat();
      expect(player.repeatMode, PlaybackRepeat.off);
    },
  );

  test('a delayed track completion cannot skip a manually selected song', () async {
    final audio = FakeAudio();
    final settings = PendingListeningSave();
    var elapsed = Duration.zero;
    final player = PlayerController(
      audio,
      TelegramStreamProxy((_) async => {}),
      settings,
      elapsed: () => elapsed,
    )..queue.addAll([a, b, a]);
    addTearDown(() async {
      if (!settings.saving.isCompleted) settings.saving.complete();
      await player.shutdown();
    });
    // The initial history save must finish. Block the listening checkpoint
    // separately so an old completion overlaps a new manual selection.
    settings.saving.complete();
    await player.playAt(0);
    settings.saving = Completer<void>();
    elapsed = const Duration(seconds: 1);
    audio.position = elapsed;
    audio.notifyListeners();
    audio.playing = false;
    audio.onCompleted!();
    final selected = player.playAt(1);
    settings.saving.complete();
    await selected;
    await Future<void>.delayed(Duration.zero);
    expect(player.index, 1);
    expect(player.current, b);
  });

  test('stopping while a track opens leaves playback stopped', () async {
    final audio = PendingAudio();
    final player = makePlayer(audio: audio)..enqueue(a);
    addTearDown(player.shutdown);
    final playing = player.playAt(0);
    await audio.started.future;
    final stopping = player.clear();
    await Future<void>.delayed(Duration.zero);
    audio.opening.complete();
    await Future.wait([playing, stopping]);
    expect(player.queue, isEmpty);
    expect(audio.playing, isFalse);
    expect(player.proxy.hasActiveSource, isFalse);
  });

  test('a repeated selection and stale completion do not restart an opening song', () async {
    final audio = PendingAudio();
    final player = makePlayer(audio: audio)..queue.addAll([a, b]);
    addTearDown(player.shutdown);
    final playing = player.playAt(0);
    await audio.started.future;
    await player.play(a);
    await player.playAt(0);
    audio.onCompleted!();
    audio.opening.complete();
    await playing;
    expect(player.current, a);
    expect(audio.playing, isTrue);
  });

  testWidgets(
    'sleep timer pauses, never resumes paused audio, cancels and overrides repeat one',
    (tester) async {
      final audio = FakeAudio()..playing = true;
      final player = makePlayer(audio: audio)
        ..queue.add(a)
        ..index = 0;
      addTearDown(player.shutdown);
      player.setSleepTimer(const Duration(minutes: 15));
      await tester.pump(const Duration(minutes: 15));
      expect(audio.playing, isFalse);
      expect(player.sleepActive, isFalse);
      player.setSleepTimer(const Duration(minutes: 15));
      await tester.pump(const Duration(minutes: 15));
      expect(audio.playing, isFalse);
      audio.playing = true;
      player.setSleepTimer(const Duration(minutes: 15));
      player.cancelSleepTimer();
      await tester.pump(const Duration(minutes: 16));
      expect(audio.playing, isTrue);
      player.toggleRepeat();
      player.toggleRepeat();
      player.sleepAtTrackEnd();
      audio.onCompleted!();
      await tester.pump();
      expect(audio.playing, isFalse);
      expect(player.index, 0);
      expect(player.sleepActive, isFalse);
      expect(() => player.setSleepTimer(Duration.zero), throwsArgumentError);
      expect(
        () => player.setSleepTimer(const Duration(hours: 25)),
        throwsArgumentError,
      );
    },
  );

  test('sleep expiry during a pending open still pauses when the source becomes ready', () async {
    final audio = PendingAudio();
    final player = makePlayer(audio: audio)..enqueue(a);
    addTearDown(player.shutdown);
    final pending = player.playAt(0);
    player.setSleepTimer(const Duration(milliseconds: 5));
    await Future<void>.delayed(const Duration(milliseconds: 25));
    audio.opening.complete();
    await pending;
    expect(audio.playing, isFalse);
    expect(player.sleepActive, isFalse);
  });

  test(
    'collection save failure keeps the session state and reports it',
    () async {
      final player = makePlayer(settings: UnwritableSettings());
      addTearDown(player.shutdown);
      await player.toggleFavorite(a);
      expect(player.settings.favoriteIds, {a.id});
      expect(player.settingsSaveFailed, isTrue);
      expect(player.error, isNull);
    },
  );

  testWidgets(
    'collection actions, playlist editing and sleep controls work in compact and wide layouts',
    (tester) async {
      final td = FakeTd();
      td.onRequest = (r) async {
        if (r['@type'] == 'getChat') {
          return {
            'id': -1,
            'title': 'Music',
            'type': {'@type': 'chatTypeSupergroup', 'is_channel': true},
          };
        }
        if (r['@type'] == 'searchChatMessages') {
          return {
            'next_from_message_id': 0,
            'messages': r['filter']['@type'] == 'searchMessagesFilterDocument'
                ? []
                : [
                    for (final (id, title) in [(1, a.title), (2, b.title)])
                      {
                        'id': id,
                        'chat_id': -1,
                        'content': {
                          '@type': 'messageAudio',
                          'audio': {
                            'title': title,
                            'performer': 'Original test artist',
                            'audio': {'id': id, 'size': 100},
                          },
                        },
                      },
                  ],
          };
        }
        return null;
      };
      final telegram = TelegramService(
        Directory('unused'),
        MemoryVault(),
        transport: td,
      )..state = 'authorizationStateReady';
      final settings = MemorySettings()
        ..reducedMotion = true
        ..selectedChannels = [const MusicChat(-1, 'Music')]
        ..recentIds = [b.id, a.id];
      final player = makePlayer(settings: settings);
      addTearDown(player.shutdown);
      addTearDown(telegram.shutdown);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: AuralisApp(player: player, telegram: telegram),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Library'));
      await tester.pumpAndSettle();
      Future<void> selectCollection(String name) async {
        await tester.tap(find.byTooltip('Show $name'));
        await tester.pumpAndSettle();
      }

      Future<void> tapSheetItem(Finder item) async {
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
        expect(item.hitTestable(), findsOneWidget);
        await tester.tap(item);
        await tester.pumpAndSettle();
      }

      await selectCollection('Recently played');
      expect(
        tester.getTopLeft(find.text(b.title)).dx,
        lessThan(tester.getTopLeft(find.text(a.title)).dx),
      );
      await selectCollection('All songs');
      await tester.tap(find.byTooltip('Track actions for ${a.title}'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('media-item-sheet')), findsOneWidget);
      await tapSheetItem(find.text('Info'));
      expect(find.text('Artist'), findsOneWidget);
      expect(find.text('Channel'), findsOneWidget);
      await tapSheetItem(find.text('Options'));
      await tapSheetItem(find.byKey(const ValueKey('media-action-favorite')));
      expect(settings.favoriteIds, {a.id});
      await tester.tap(find.byTooltip('Track actions for ${a.title}'));
      await tester.pumpAndSettle();
      await tapSheetItem(find.byKey(const ValueKey('media-action-next')));
      expect(player.queue.single.id, a.id);
      expect(player.index, -1);
      await selectCollection('Favorites');
      expect(find.byKey(ValueKey('track-title-${a.id}')), findsOneWidget);
      expect(find.text(b.title), findsNothing);
      await tester.tap(find.byTooltip('Track actions for ${a.title}'));
      await tester.pumpAndSettle();
      await tapSheetItem(find.byKey(const ValueKey('media-action-playlist')));
      await tester.tap(find.text('Create playlist'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), 'Night drive');
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      expect(settings.playlists, {
        'Night drive': [a.id],
      });
      await selectCollection('Playlists');
      await tester.tap(find.text('Night drive'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Rename playlist'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), 'Evening mix');
      await tester.tap(find.text('Rename'));
      await tester.pumpAndSettle();
      expect(settings.playlists.keys, ['Evening mix']);
      ScaffoldMessenger.of(tester.element(find.byType(Scaffold).first))
          .clearSnackBars();
      await tester.pumpAndSettle();
      for (final size in [const Size(1280, 800), const Size(360, 480)]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(
          find.byKey(ValueKey('track-title-${a.id}')).hitTestable(),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final render =
              boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await render.toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File('docs/screenshots/collections-${size.width.toInt()}.png')
              .writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      await tester.tap(find.byTooltip('Track actions for ${a.title}'));
      await tester.pumpAndSettle();
      await tapSheetItem(find.byKey(const ValueKey('media-action-remove')));
      expect(settings.playlists['Evening mix'], isEmpty);
      await tester.tap(find.byTooltip('Delete playlist'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(settings.playlists, isEmpty);
      player.index = 0;
      player.refreshSettings();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('open-current-track')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('sleep-timer-control')));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await render.toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('docs/screenshots/sleep-timer-360.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
      await tester.tap(find.text('30 min'));
      await tester.pumpAndSettle();
      expect(player.sleepActive, isTrue);
      await tester.tap(find.byKey(const ValueKey('sleep-timer-control')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel timer'));
      await tester.pumpAndSettle();
      expect(player.sleepActive, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
