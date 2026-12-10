import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:auralis/app.dart';
import 'package:auralis/discovery_widgets.dart';
import 'package:auralis/models.dart';
import 'package:auralis/player.dart';
import 'package:auralis/storage.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:auralis/updater.dart';

import 'fakes.dart';

import 'package:auralis/media_cache.dart';

import 'fixtures/cover_data.dart';

void main() {
  setUpAll(() async {
    final font = File(
      Platform.isWindows
          ? 'C:/Windows/Fonts/segoeui.ttf'
          : '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
    );
    if (await font.exists()) {
      await (FontLoader('Segoe UI')
            ..addFont(font.readAsBytes().then((b) => ByteData.sublistView(b))))
          .load();
    }
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  testWidgets(
    'select two channels, play their combined Library with covers, and deselect a source',
    (tester) async {
      late Directory dir;
      final td = FakeTd();
      late TelegramService telegram;
      await tester.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('auralis-ui-channels-');
        telegram = TelegramService(dir, MemoryVault(), transport: td);
        await telegram.start(
          apiId: 12345,
          apiHash: 'abcdef0123456789abcdef0123456789',
        );
      });
      telegram.state = 'authorizationStateReady';
      for (final id in [-1, -2]) {
        td.events.add({
          '@type': 'updateNewChat',
          'chat': {
            'id': id,
            'title': 'Channel $id',
            'type': {'@type': 'chatTypeSupergroup', 'is_channel': true},
            'photo': {
              'small': {'id': 90},
            },
          },
        });
      }
      final photoPath = File('test/fixtures/cover.png').absolute.path;
      final coverPng = File(photoPath).readAsBytesSync();
      final fileBytes = id3(coverPng);
      td.onRequest = (r) async {
        if (r['@type'] == 'getChatMessageCount') {
          return {'count': r['chat_id'] == -1 ? 3 : 1};
        }
        if (r['@type'] == 'getFileDownloadedPrefixSize') {
          return {'size': fileBytes.length - (r['offset'] as int)};
        }
        if (r['@type'] == 'readFilePart') {
          final offset = r['offset'] as int;
          return {
            'data': base64Encode(
              fileBytes.sublist(offset, offset + (r['count'] as int)),
            ),
          };
        }
        if (r['@type'] == 'downloadFile') {
          return {
            'local': {'path': photoPath, 'is_downloading_completed': true},
          };
        }
        if (r['@type'] == 'searchChatMessages') {
          return {
            'next_from_message_id': 0,
            'messages': r['filter']['@type'] == 'searchMessagesFilterDocument'
                ? []
                : [
                    {
                      'chat_id': r['chat_id'],
                      'id': 1,
                      'date': r['chat_id'] == -1 ? 200 : 100,
                      'content': {
                        '@type': 'messageAudio',
                        'audio': {
                          'title': 'Song ${r['chat_id']}',
                          'performer': 'Artist',
                          'file_name': 'song.mp3',
                          'audio': {'id': 1, 'size': fileBytes.length},
                        },
                      },
                    },
                  ],
          };
        }
        return null;
      };
      final audio = FakeAudio();
      final player = PlayerController(
        audio,
        TelegramStreamProxy((_) async => {}),
        MemorySettings(),
      );
      telegram.isStreaming = player.proxy.isStreaming;
      addTearDown(() async {
        await player.shutdown();
        await telegram.shutdown();
        await dir.delete(recursive: true);
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final boundary = GlobalKey();
      final firstSong = find.byTooltip('Track actions for Song -1');
      final secondSong = find.byTooltip('Track actions for Song -2');
      final loadingLibrary = find.byWidgetPredicate(
        (widget) => widget is LinearProgressIndicator && widget.value == null,
      );
      Future<void> openLoadedLibrary({required bool bothChannels}) async {
        await tester.tap(find.byTooltip('Library'));
        await pumpUntil(
          tester,
          () =>
              secondSong.evaluate().isNotEmpty &&
              firstSong.evaluate().isNotEmpty == bothChannels &&
              loadingLibrary.evaluate().isEmpty,
          reason: 'Library did not finish loading its selected channels.',
        );
        await tester.pumpAndSettle();
      }

      void expectSortPosition() {
        final button = tester.getRect(
          find.byType(PopupMenuButton<LibrarySort>),
        );
        final first = tester.getRect(
          find.widgetWithText(PopupMenuItem<LibrarySort>, 'Newest first'),
        );
        final last = tester.getRect(
          find.widgetWithText(
            PopupMenuItem<LibrarySort>,
            'Duration (shortest first)',
          ),
        );
        expect(first.top, greaterThanOrEqualTo(button.bottom));
        expect(first.left, greaterThanOrEqualTo(0));
        expect(first.right, lessThanOrEqualTo(tester.view.physicalSize.width));
        expect(last.bottom, lessThanOrEqualTo(tester.view.physicalSize.height));
      }

      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: AuralisApp(player: player, telegram: telegram),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Library'));
      await tester.pumpAndSettle();
      expect(find.text('Choose your music channels'), findsOneWidget);
      // Original test artwork is embedded in an MP3 with no Telegram thumbnail.
      await tester.runAsync(() async {
        expect(await telegram.image(90), await File(photoPath).readAsBytes());
        final bytes = await telegram.cover(
          Track(
            id: 'fixture',
            title: 'Fixture',
            artist: 'Artist',
            source: 'Channel',
            fileId: 1,
            size: fileBytes.length,
          ),
        );
        expect(bytes, coverPng);
        final context = tester.element(find.byType(MaterialApp));
        await precacheImage(
          ResizeImage(MemoryImage(bytes!), width: 96),
          context,
        );
        if (!context.mounted) return;
        await precacheImage(
          ResizeImage(MemoryImage(bytes), width: 640),
          context,
        );
      });
      expect(find.byTooltip('Telegram'), findsNothing);
      await tester.tap(find.text('Choose channels'));
      await tester.pumpAndSettle();
      final channelSearch = find.widgetWithText(TextField, 'Search channels');
      final searchButton = find.byTooltip('Search channels');
      expect(channelSearch, findsNothing);
      expect(searchButton, findsOneWidget);
      expect(find.text('Artists'), findsNothing);
      await pumpUntil(
        tester,
        () =>
            find.text('≈ 3 tracks').evaluate().isNotEmpty &&
            find.text('≈ 1 track').evaluate().isNotEmpty,
        reason: 'Browse did not load the filtered channels and track counts',
      );
      expect(find.text('≈ 3 tracks'), findsOneWidget);
      expect(find.text('≈ 1 track'), findsOneWidget);
      await tester.tap(searchButton);
      await tester.pumpAndSettle();
      await tester.enterText(channelSearch, 'channel -2');
      await tester.pumpAndSettle();
      expect(find.text('Channel -1'), findsNothing);
      await tester.tap(find.text('Channel -2'));
      await tester.pumpAndSettle();
      expect(find.text('1 track'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear channel search'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(channelSearch).controller!.text, isEmpty);
      await tester.enterText(channelSearch, 'channel -2');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(channelSearch, findsNothing);
      expect(find.text('Channel -1'), findsOneWidget);
      expect(telegram.channels.map((c) => c.photoFileId), [90, 90]);
      expect(find.byType(DiscoveryTile), findsNWidgets(2));
      await tester.tap(find.text('Channel -1'));
      await tester.pumpAndSettle();
      expect(find.text('1 track'), findsNWidgets(2));
      expect(player.settings.selectedChannels, hasLength(2));
      await openLoadedLibrary(bothChannels: true);
      expect(firstSong, findsOneWidget);
      expect(secondSong, findsOneWidget);
      expect(find.text('Choose audio files'), findsNothing);
      expect(find.text('2 tracks · 2 channels'), findsNothing);
      expect(find.byTooltip('Add Song -1 to queue'), findsNothing);
      expect(find.byTooltip('Refresh library'), findsNothing);
      expect(find.byTooltip('Shuffle collection'), findsNothing);
      final scansBeforeRefresh = td.requests
          .where((r) => r['@type'] == 'searchChatMessages')
          .length;
      await tester.tap(find.byTooltip('Browse'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Refresh library'), findsNothing);
      int chatRefreshes() =>
          td.requests.where((r) => r['@type'] == 'loadChats').length;
      final chatsBeforeRefresh = chatRefreshes();
      await tester.drag(
        find.byKey(const PageStorageKey('music-browse-grid')),
        const Offset(0, 320),
      );
      await pumpUntil(
        tester,
        () =>
            chatRefreshes() > chatsBeforeRefresh &&
            find.byType(RefreshProgressIndicator).evaluate().isEmpty,
        reason: 'Pull-to-refresh did not finish reloading Music Browse.',
      );
      await tester.pumpAndSettle();
      expect(chatRefreshes(), chatsBeforeRefresh + 2);
      expect(
        td.requests.where((r) => r['@type'] == 'searchChatMessages').length,
        greaterThan(scansBeforeRefresh),
      );
      expect(find.text('1 track'), findsNWidgets(2));
      await tester.tap(find.byTooltip('Library'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Track actions for Song -1'), findsOneWidget);
      expect(find.byTooltip('Track actions for Song -2'), findsOneWidget);
      await tester.tap(find.byTooltip('Sort Library'));
      await tester.pumpAndSettle();
      expectSortPosition();
      await tester.tap(
        find.widgetWithText(PopupMenuItem<LibrarySort>, 'Oldest first'),
      );
      await tester.pumpAndSettle();
      expect(player.settings.librarySort, LibrarySort.oldest);
      expect(
        tester.getTopLeft(find.text('Song -2')).dx,
        lessThan(tester.getTopLeft(find.text('Song -1')).dx),
      );
      await tester.tap(find.byTooltip('Sort Library'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(PopupMenuItem<LibrarySort>, 'Title (A–Z)'),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('Song -1')).dx,
        lessThan(tester.getTopLeft(find.text('Song -2')).dx),
      );
      player.settings.listening.record(
        const Track(
          id: '-2:1',
          title: 'Song -2',
          artist: 'Artist',
          source: 'Channel -2',
        ),
        1000,
        5,
        DateTime(2026, 11, 21),
      );
      await tester.tap(find.byTooltip('Sort Library'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(PopupMenuItem<LibrarySort>, 'Most played'),
      );
      await tester.pumpAndSettle();
      expect(player.settings.librarySort, LibrarySort.mostPlayed);
      expect(
        tester.getTopLeft(find.text('Song -2')).dx,
        lessThan(tester.getTopLeft(find.text('Song -1')).dx),
      );
      await tester.tap(find.byTooltip('Sort Library'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(PopupMenuItem<LibrarySort>, 'Title (A–Z)'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Search Library'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Channel -2');
      await tester.pumpAndSettle();
      expect(find.byTooltip('Track actions for Song -1'), findsNothing);
      expect(find.byTooltip('Track actions for Song -2'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear search'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Track actions for Song -1'));
      await tester.pumpAndSettle();
      final addToQueue = find.byKey(const ValueKey('media-action-queue'));
      await tester.ensureVisible(addToQueue);
      await tester.tap(addToQueue);
      await tester.pumpAndSettle();
      await tester.runAsync(() => player.playAt(0));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(audio.uri, startsWith('http://127.0.0.1:'));
      expect(player.current?.title, 'Song -1');
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Sort Library'));
      await tester.pumpAndSettle();
      expectSortPosition();
      await tester.runAsync(() async {
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await render.toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('docs/screenshots/sort-menu.png')
            .writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
      await tester.tap(
        find.widgetWithText(PopupMenuItem<LibrarySort>, 'Artist (A–Z)'),
      );
      await tester.pumpAndSettle();
      expect(player.settings.librarySort, LibrarySort.artist);
      expect(player.current?.title, 'Song -1');
      expect(player.queue, hasLength(1));
      // Two library covers and the bottom player; artwork may arrive from disk.
      for (
        var attempt = 0;
        attempt < 100 && find.byType(Image).evaluate().length < 3;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(find.byType(Image), findsNWidgets(3));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('player-bar')),
          matching: find.byType(Image),
        ),
        findsOneWidget,
      );
      expect(
        tester.getRect(find.byKey(const ValueKey('player-bar'))).left,
        greaterThanOrEqualTo(202),
        reason: 'The desktop dock stays clear of the sidebar',
      );
      expect(find.byKey(const ValueKey('open-current-track')), findsOneWidget);
      expect(
        tester.getRect(find.byTooltip('Settings')).center.dy,
        greaterThan(
          tester.getRect(find.byKey(const ValueKey('player-bar'))).top,
        ),
        reason: 'Sidebar Settings stays beside the bottom player',
      );
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await render.toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('docs/screenshots/channel-library.png')
            .writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
      for (final size in [const Size(760, 650), const Size(520, 560)]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.byTooltip('Sort Library'));
        await tester.pumpAndSettle();
        expectSortPosition();
        expect(find.text('Duration (shortest first)'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(
          find.widgetWithText(
            PopupMenuItem<LibrarySort>,
            'Duration (shortest first)',
          ),
        );
        await tester.pumpAndSettle();
        expect(player.settings.librarySort, LibrarySort.duration);
        await tester.tap(find.byTooltip('Browse'));
        await tester.pumpAndSettle();
        expect(find.byType(DiscoveryTile), findsNWidgets(2));
        expect(tester.takeException(), isNull);
        await tester.tap(find.byTooltip('Library').first);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byTooltip('Search Library'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Song -2');
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('track-title--2:1')));
        for (var attempt = 0; attempt < 100 && player.loading; attempt++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      expect(player.loading, isFalse);
      await tester.pumpAndSettle();
      expect(player.queue.map((track) => track.title), ['Song -2']);
      expect(player.current?.title, 'Song -2');
      await tester.tap(find.byTooltip('Browse'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Channel -1').first);
      await tester.pumpAndSettle();
      expect(find.text('1 track'), findsOneWidget);
      expect(player.settings.selectedChannels.map((channel) => channel.id), [
        -2,
      ]);
      await openLoadedLibrary(bothChannels: false);
      expect(firstSong, findsNothing);
      expect(secondSong, findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      telegram.clearImageCache();
      // File completions run on the real clock; their Dart continuations must
      // also be pumped before leaving the widget test's fake async zone.
      for (
        var attempt = 0;
        attempt < 500 && MediaCache.hasPending(dir);
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(MediaCache.hasPending(dir), isFalse);
    },
  );
  testWidgets(
    'responsive library, Telegram and settings have no layout errors',
    (tester) async {
      final audio = FakeAudio();
      final player = PlayerController(
        audio,
        TelegramStreamProxy((_) async => {}),
        AppSettings(File('unused')),
      );
      final td = FakeTd();
      final telegram = TelegramService(
        Directory('unused'),
        MemoryVault(),
        transport: td,
      );
      final updater = AppUpdater(
        currentVersion: '0.1.0',
        directory: Directory('unused'),
        settings: player.settings,
      );
      addTearDown(updater.dispose);
      final boundary = GlobalKey();
      addTearDown(() async {
        await player.shutdown();
      });
      for (final size in [
        const Size(1280, 800),
        const Size(760, 650),
        const Size(520, 560),
      ]) {
        tester.view.resetPhysicalSize();
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: AuralisApp(
              player: player,
              telegram: telegram,
              updater: updater,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Library'));
        await tester.pumpAndSettle();
        expect(find.text('Connect Telegram for your music'), findsOneWidget);
        expect(find.text('Choose audio files'), findsNothing);
        expect(find.text('Add music'), findsNothing);
        expect(tester.takeException(), isNull, reason: '$size Library');
        if (size.width == 1280) {
          final render =
              boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          await tester.runAsync(() async {
            final image = await render.toImage();
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            final file = File('docs/screenshots/library.png');
            await file.parent.create(recursive: true);
            await file.writeAsBytes(data!.buffer.asUint8List());
            image.dispose();
          });
        }
        await tester.ensureVisible(find.text('Connect Telegram'));
        await tester.pumpAndSettle();
        expect(find.text('Connect Telegram').hitTestable(), findsOneWidget);
        await tester.tap(find.text('Connect Telegram'));
        await tester.pumpAndSettle();
        expect(find.text('Telegram API ID'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await telegram.action(() async {
          telegram.state = 'authorizationStateReady';
        });
        await tester.pumpAndSettle();
        expect(find.text('Telegram connected'), findsOneWidget);
        await tester.tap(find.text('Choose channels'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Search channels'), findsOneWidget);
        expect(find.text('No Telegram channels available'), findsOneWidget);
        expect(find.byTooltip('Refresh library'), findsNothing);
        final before = td.requests
            .where((r) => r['@type'] == 'loadChats')
            .length;
        await tester.drag(
          find.descendant(
            of: find.byType(RefreshIndicator),
            matching: find.byType(ListView),
          ),
          const Offset(0, 320),
        );
        await tester.pumpAndSettle();
        expect(
          td.requests.where((r) => r['@type'] == 'loadChats'),
          hasLength(before + 2),
        );
        expect(tester.takeException(), isNull);
        telegram.state = 'disconnected';
        expect(find.byTooltip('Now playing'), findsNothing);
        expect(find.byKey(const ValueKey('player-bar')), findsNothing);
        await tester.tap(find.byTooltip('Library'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();
        expect(find.text('Reduce motion'), findsNothing);
        expect(find.text('Use instant page transitions'), findsNothing);
        expect(find.text('Storage & backup'), findsOneWidget);
        expect(find.text('Lyrics & translation'), findsOneWidget);
        expect(find.text('Check automatically'), findsNothing);
        await tester.scrollUntilVisible(
          find.text('About & updates'),
          200,
          scrollable: find
              .descendant(
                of: find.byKey(const ValueKey('settings-page')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await Scrollable.ensureVisible(
          tester.element(find.text('About & updates')),
          alignment: .1,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('About & updates'));
        await tester.pumpAndSettle();
        expect(find.text('Check automatically'), findsOneWidget);
        expect(tester.takeException(), isNull);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byKey(const ValueKey('settings-page')), findsOneWidget);
        await tester.tap(find.byTooltip('Back to Settings'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Back to Library'));
        await tester.pumpAndSettle();
      }
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
