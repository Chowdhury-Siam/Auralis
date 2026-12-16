import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:auralis/library_content.dart';
import 'package:auralis/library_widgets.dart';
import 'package:auralis/models.dart';
import 'package:auralis/native/core.dart';
import 'package:auralis/native/library_queue.dart';
import 'package:auralis/native/video_publication.dart';
import 'package:auralis/player.dart';
import 'package:auralis/storage.dart';
import 'package:auralis/telegram/channel_library.dart';
import 'package:auralis/telegram/library_index_cache.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:auralis/telegram_video_view.dart';
import 'package:auralis/video_catalogue.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'channel_library_test.dart' show message;
import 'fakes.dart';
import 'telegram_video_test.dart' show channel, post;

class _TelegramWithIndex extends TelegramService {
  _TelegramWithIndex(Directory directory, FakeTd td)
    : libraryIndex = _ObservedLibraryIndex(directory),
      super(directory, MemoryVault(), transport: td) {
    state = 'authorizationStateReady';
  }

  @override
  final _ObservedLibraryIndex libraryIndex;

  final videoHints = StreamController<TelegramVideoPost>.broadcast(sync: true);
  @override
  Stream<TelegramVideoPost> get videoPosts => videoHints.stream;

  final videoUpdates = StreamController<MusicChange>.broadcast();
  @override
  Stream<MusicChange> get committedVideoChanges => videoUpdates.stream;

  @override
  Future<void> shutdown() async {
    await videoHints.close();
    await videoUpdates.close();
    await super.shutdown();
  }

  Future<void> Function()? videoRepair;
  int videoRepairs = 0;

  @override
  bool get usesNativeVideoRepair => videoRepair != null;

  @override
  Future<void> repairVideoHistory(MusicChat channel) async {
    videoRepairs++;
    await videoRepair!();
  }

  void reconnect() {
    connection = 'Connected';
    notifyListeners();
  }
}

class _ObservedLibraryIndex extends LibraryIndexCache {
  _ObservedLibraryIndex(super.directory);

  int videoPageReads = 0;
  int completedVideoBindings = 0;

  @override
  Future<VideoPublicationTracks?> videoPublication(int channel) async {
    final reply = await super.videoPublication(channel);
    completedVideoBindings++;
    return reply;
  }

  @override
  Stream<LibraryPage> videoPages(int channelId) {
    videoPageReads++;
    return super.videoPages(channelId);
  }
}

void main() {
  test('music restores its last scan and only updates after Refresh', () async {
    final root = await Directory.systemTemp.createTemp('auralis-library-index');
    addTearDown(() => root.delete(recursive: true));
    final td = FakeTd();
    final telegram = _TelegramWithIndex(root, td);
    addTearDown(telegram.shutdown);
    const source = MusicChat(-1, 'One');
    var id = 1;
    td.onRequest = (request) async => switch (request['@type']) {
      'getChat' => {
        '@type': 'chat',
        'id': -1,
        'title': 'One',
        'type': {'@type': 'chatTypeSupergroup', 'is_channel': true},
      },
      'searchChatMessages' => {
        'messages': [message(-1, id)],
        'next_from_message_id': 0,
      },
      _ => null,
    };
    final settings = MemorySettings()..selectedChannels = [source];
    final first = ChannelLibrary(telegram, settings);
    await first.refresh();
    expect(first.tracks.single.id, '-1:1');
    first.dispose();
    td.requests.clear();
    id = 2;

    final reopened = ChannelLibrary(telegram, settings);
    addTearDown(reopened.dispose);
    final saved = Completer<void>();
    reopened.addListener(() {
      if (!saved.isCompleted) saved.complete();
    });
    await saved.future.timeout(const Duration(seconds: 3));
    expect(reopened.tracks.single.id, '-1:1');
    expect(td.requests, isEmpty);
    await reopened.refresh();
    expect(reopened.tracks.single.id, '-1:2');
    expect(
      td.requests.any((request) => request['@type'] == 'searchChatMessages'),
      isTrue,
    );
  });

  testWidgets(
    'video opens a cached Library without indexing the channel again',
    (tester) async {
      final td = FakeTd();
      final root = Directory.systemTemp.createTempSync('auralis-video-index');
      addTearDown(() => root.delete(recursive: true));
      final telegram = _TelegramWithIndex(root, td);
      final track = Track.fromVideoMessage(
        post(1, 'Cached library clip.mkv'),
        channel.title,
      )!;
      await tester.runAsync(
        () => telegram.libraryIndex.writeVideo(channel, [track]),
      );
      final settings = MemorySettings()
        ..videoChannelId = channel.id
        ..libraryScrollDirection = LibraryScrollDirection.horizontal;
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(telegram.request),
        settings,
      );
      addTearDown(telegram.shutdown);
      addTearDown(player.shutdown);
      await tester.pumpWidget(
        MaterialApp(
          home: TelegramVideoView(telegram: telegram, music: player),
        ),
      );
      await tester.tap(find.byTooltip('Library'));
      await pumpUntil(
        tester,
        () => find.text('Cached library clip').evaluate().isNotEmpty,
        reason: 'Cached video did not reappear in the Library.',
      );
      expect(
        td.requests.where(
          (r) =>
              r['@type'] == 'searchChatMessages' ||
              r['@type'] == 'getChatHistory',
        ),
        isEmpty,
      );
      expect(
        tester
            .widgetList<CustomScrollView>(find.byType(CustomScrollView))
            .any((view) => view.scrollDirection == Axis.horizontal),
        isTrue,
      );
      expect(find.byTooltip('Refresh Library'), findsOneWidget);
      td.onRequest = (request) async => switch (request['@type']) {
        'searchChatMessages' => {
          'messages': [post(2, 'Updated library clip.mkv')],
          'next_from_message_id': 0,
        },
        _ => null,
      };
      await tester.tap(find.byTooltip('Refresh Library'));
      await pumpUntil(
        tester,
        () =>
            find.text('Updated library clip').evaluate().isNotEmpty &&
            find.text('Cached library clip').evaluate().isEmpty,
        reason: 'Manual Refresh did not replace the saved video list.',
      );
      expect(
        td.requests.any((r) => r['@type'] == 'searchChatMessages'),
        isTrue,
      );
      await pumpUntil(
        tester,
        () => find
            .byWidgetPredicate(
              (widget) =>
                  widget is IconButton &&
                  widget.tooltip == 'Refresh Library' &&
                  widget.onPressed != null,
            )
            .evaluate()
            .isNotEmpty,
        reason: 'Library refresh did not finish saving the updated list.',
      );
      final saved = await tester.runAsync(
        () => telegram.libraryIndex.readVideo(channel.id),
      );
      expect(saved?.tracks.single.id, '${channel.id}:2');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Video Library opens a saved Rust catalogue without restoring Dart track pages',
    (tester) async {
      final root = Directory.systemTemp.createTempSync(
        'auralis-saved-video-index',
      );
      final td = FakeTd();
      final telegram = _TelegramWithIndex(root, td);
      telegram.videoRepair = () async {};
      final index = telegram.libraryIndex;
      final settings = MemorySettings()
        ..videoChannelId = channel.id
        ..libraryScrollDirection = LibraryScrollDirection.horizontal;
      final edits = VideoCatalogueEdits(PortableContent(settings), channel.id)
        ..setMode(VideoChannelMode.mixedMedia);
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(telegram.request),
        settings,
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.shutdown();
        await telegram.shutdown();
        root.deleteSync(recursive: true);
      });
      Future<Track> publish(int id, String name, {int? fileId}) async {
        final repository = (await index.prepareVideoRepository())!;
        final track = Track.fromVideoMessage(post(id, name), channel.title)!;
        final fixture = File('${root.path}/history.json');
        final channels = [
          [channel.id, channel.title],
        ];
        await fixture.writeAsString(
          jsonEncode({
            'version': 1,
            'title': jsonEncode(channels),
            'tracks': [
              {
                ...RepositoryQueue.record(track),
                'filename': track.originalFilename,
                'file': ?fileId,
              },
            ],
          }),
        );
        expect(
          NativeCore.instance!.queryMusic(repository, {
            'operation': 'import_legacy',
            'database': '${root.path}/absent.sqlite3',
            'file': fixture.path,
            'stamp': 0,
            'channels': channels,
          })?['imported'],
          true,
        );
        return track;
      }

      await tester.runAsync(() async {
        final track = await publish(7, 'Saved screening.mkv');
        final writer = VideoCatalogueEngine(channel.id);
        try {
          final compiled = edits.workerEdits();
          final rules = videoCatalogueRules(
            compiled,
            sources: edits.metadataSources,
            providerRevision: 0,
            providerConfigured: false,
            providersAvailable: false,
          );
          expect(
            await writer.update(upserts: [track], edits: compiled),
            isNotNull,
          );
          expect(
            await writer.saveCatalogue(index.catalogueDatabase, rules),
            isTrue,
          );
        } finally {
          writer.close();
        }
      });
      await tester.pumpWidget(
        MaterialApp(
          home: TelegramVideoView(telegram: telegram, music: player),
        ),
      );
      await tester.tap(find.byTooltip('Library'));
      await pumpUntil(
        tester,
        () => find.text('Saved screening').evaluate().isNotEmpty,
        reason: 'The saved native catalogue did not render.',
      );
      await tester.tap(find.byTooltip('Refresh Library'));
      final refreshReady = find.byWidgetPredicate(
        (widget) =>
            widget is IconButton &&
            widget.tooltip == 'Refresh Library' &&
            widget.onPressed != null,
      );
      await pumpUntil(
        tester,
        () => telegram.videoRepairs == 1 && refreshReady.evaluate().isNotEmpty,
        reason: 'The saved catalogue did not finish its native refresh.',
      );
      telegram.reconnect();
      await pumpUntil(
        tester,
        () => telegram.videoRepairs == 2 && refreshReady.evaluate().isNotEmpty,
        reason: 'The saved catalogue did not recover on reconnect.',
      );
      expect(find.text('Saved screening'), findsOneWidget);
      expect(index.videoPageReads, 0);
      final uncommitted = Track.fromVideoMessage(
        post(12, 'Uncommitted clip.mkv'),
        channel.title,
      )!;
      telegram.videoHints.add((
        chatId: channel.id,
        video: uncommitted,
        fromMessageUpdate: true,
      ));
      await tester.pump();

      final unchangedBindings = index.completedVideoBindings;
      final replacement = (await tester.runAsync(() async {
        await publish(7, 'Saved screening.mkv', fileId: 901);
        return (await index.videoPublication(channel.id))!;
      }))!;
      expect(replacement.latest?.fileId, 901);
      final committed = (
        chat: channel.id,
        revision: replacement.revision,
        tracks: [replacement.latest!],
        removed: const <String>[],
      );
      for (var event = 0; event < 256; event++) {
        telegram.videoUpdates.add(committed);
      }
      await pumpUntil(
        tester,
        () => index.completedVideoBindings > unchangedBindings + 1,
        reason:
            'The live refresh did not check the current native publication.',
      );
      await tester.tap(find.byTooltip('Refresh Library'));
      await pumpUntil(
        tester,
        () =>
            telegram.videoRepairs == 3 &&
            refreshReady.evaluate().isNotEmpty &&
            find.text('Saved screening').evaluate().isNotEmpty,
        reason: 'The file-reference update did not settle.',
      );
      expect(index.videoPageReads, 0);
      expect(find.text('Saved screening'), findsOneWidget);
      expect(find.text('Uncommitted clip'), findsNothing);

      telegram.videoRepair = () async {
        await publish(8, 'Edited screening.mkv');
      };
      await tester.tap(find.byTooltip('Refresh Library'));
      await pumpUntil(
        tester,
        () =>
            find.text('Edited screening').evaluate().isNotEmpty &&
            refreshReady.evaluate().isNotEmpty,
        reason: 'The updated Video publication did not replace the saved view.',
      );
      expect(telegram.videoRepairs, 4);
      expect(index.videoPageReads, 1);
      expect(find.text('Saved screening'), findsNothing);

      expect(
        td.requests.where(
          (request) => request['@type'] == 'searchChatMessages',
        ),
        isEmpty,
      );
    },
    skip: NativeCore.instance?.supportsVideoScan != true,
  );

  testWidgets(
    'Video Library builds and reconciles an explicit catalogue without Dart track pages',
    (tester) async {
      final root = Directory.systemTemp.createTempSync('auralis-cold-video');
      final td = FakeTd();
      final telegram = _TelegramWithIndex(root, td);
      final index = telegram.libraryIndex;
      final settings = MemorySettings()..videoChannelId = channel.id;
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(telegram.request),
        settings,
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.shutdown();
        await telegram.shutdown();
        root.deleteSync(recursive: true);
      });
      Future<void> publish(String secondSeries) async {
        final fixture = File('${root.path}/cold-history.json');
        final repository = (await index.prepareVideoRepository())!;
        final channels = [
          [channel.id, channel.title],
        ];
        final tracks = [
          for (final (group, name) in [
            'Archive Adventure',
            secondSeries,
          ].indexed)
            for (var episode = 1; episode <= 8; episode++)
              Track.fromVideoMessage(
                post(group * 100 + episode, '$name S01E$episode.mkv'),
                channel.title,
              )!,
        ];
        await fixture.writeAsString(
          jsonEncode({
            'version': 1,
            'title': jsonEncode(channels),
            'tracks': [
              for (final track in tracks)
                {
                  ...RepositoryQueue.record(track),
                  'filename': track.originalFilename,
                },
            ],
          }),
        );
        expect(
          NativeCore.instance!.queryMusic(repository, {
            'operation': 'import_legacy',
            'database': '${root.path}/absent.sqlite3',
            'file': fixture.path,
            'stamp': 0,
            'channels': channels,
          })?['imported'],
          true,
        );
      }

      await tester.runAsync(() async {
        await publish('Hidden Valley');
        expect(await index.hasCatalogueDatabase(), isFalse);
      });
      await tester.pumpWidget(
        MaterialApp(
          home: TelegramVideoView(telegram: telegram, music: player),
        ),
      );
      await tester.tap(find.byTooltip('Library'));
      await pumpUntil(
        tester,
        () => find.text('Archive Adventure').evaluate().isNotEmpty,
        reason: 'The cold Rust catalogue did not render.',
      );
      expect(find.text('Hidden Valley'), findsOneWidget);
      expect(index.videoPageReads, 0);
      final replacement = (await tester.runAsync(() async {
        await publish('Quiet Forest');
        return (await index.videoPublication(channel.id))!;
      }))!;
      telegram.videoUpdates.add((
        chat: channel.id,
        revision: replacement.revision,
        tracks: [replacement.latest!],
        removed: const <String>[],
      ));
      await pumpUntil(
        tester,
        () => find.text('Quiet Forest').evaluate().isNotEmpty,
        reason: 'Rust did not rebuild the changed explicit catalogue.',
      );
      expect(find.text('Hidden Valley'), findsNothing);
      expect(index.videoPageReads, 0);
      expect(tester.takeException(), isNull);
    },
    skip: NativeCore.instance?.supportsVideoScan != true,
  );

  for (final axis in Axis.values) {
    testWidgets('$axis long scrolls can jump to both ends', (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibraryRefresh(
              horizontal: axis == Axis.horizontal,
              jumpButton: true,
              child: ListView.builder(
                controller: controller,
                scrollDirection: axis,
                itemCount: 40,
                itemExtent: 110,
                itemBuilder: (_, i) => Center(child: Text('Item $i')),
              ),
            ),
          ),
        ),
      );
      final list = find.byType(ListView);
      final vertical = axis == Axis.vertical;
      final delta = vertical ? const Offset(0, 520) : const Offset(550, 0);
      await tester.drag(list, -delta);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byTooltip(vertical ? 'Jump to top' : 'Jump to start'),
      );
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(0, .01));
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      await tester.drag(list, delta);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byTooltip(vertical ? 'Jump to bottom' : 'Jump to end'),
      );
      await tester.pumpAndSettle();
      expect(
        controller.offset,
        closeTo(controller.position.maxScrollExtent, .01),
      );
    });
  }

  test('Library scroll preference survives restarting settings', () async {
    final root = await Directory.systemTemp.createTemp(
      'auralis-library-direction',
    );
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/settings.json');
    final settings = AppSettings(file)
      ..libraryScrollDirection = LibraryScrollDirection.horizontal;
    await settings.save();
    final reopened = AppSettings(file);
    await reopened.load();
    expect(reopened.libraryScrollDirection, LibraryScrollDirection.horizontal);
  });
}
