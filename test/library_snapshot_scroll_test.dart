import 'dart:async';
import 'dart:io';

import 'package:auralis/library_widgets.dart';
import 'package:auralis/models.dart';
import 'package:auralis/player.dart';
import 'package:auralis/storage.dart';
import 'package:auralis/telegram/channel_library.dart';
import 'package:auralis/telegram/library_index_cache.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:auralis/telegram_video_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'channel_library_test.dart' show message;
import 'fakes.dart';
import 'telegram_video_test.dart' show channel, post;

class _TelegramWithIndex extends TelegramService {
  _TelegramWithIndex(Directory directory, FakeTd td)
    : libraryIndex = LibraryIndexCache(directory),
      super(directory, MemoryVault(), transport: td) {
    state = 'authorizationStateReady';
  }

  @override
  final LibraryIndexCache libraryIndex;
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
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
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
