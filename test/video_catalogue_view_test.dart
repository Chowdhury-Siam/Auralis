import 'dart:io';

import 'package:auralis/channel_metadata.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:auralis/telegram_video_view.dart';
import 'package:auralis/player.dart';
import 'package:auralis/video_playback.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';
import 'telegram_video_test.dart' show channel, post;
import 'video_playback_test.dart'
    show createFakeVideoController, drainVideoWork;

class _CatalogueMetadata extends ChannelMetadataRepository {
  _CatalogueMetadata() : super(Directory('unused'));

  final artwork = <String>{};

  @override
  Future<File?> image(String url) async {
    artwork.add(url);
    return null;
  }

  @override
  Future<List<ChannelTitle>> catalogueSearch(
    String query, {
    required MetadataKind kind,
  }) => search(query, kind: kind);

  @override
  Future<MetadataMatch> identify(int id, String name) async =>
      const MetadataMatch();

  @override
  Future<List<ChannelTitle>> search(
    String name, {
    MetadataKind kind = MetadataKind.any,
  }) async => [
    if (name.startsWith('The Expanse'))
      const ChannelTitle(
        id: 'tt3230854',
        provider: 'Cinemeta',
        title: 'The Expanse',
        format: 'TV series',
        description: 'A series about a solar system in conflict.',
      ),
    if (name.startsWith('Dune'))
      const ChannelTitle(
        id: 'tt1160419',
        provider: 'Cinemeta',
        title: 'Dune',
        format: 'Film',
        year: 2021,
        rating: 8.2,
        cover: 'https://example.com/dune-poster.jpg',
        banner: 'https://example.com/dune-backdrop.jpg',
        minutes: 155,
        genres: ['Science Fiction'],
      ),
  ];

  @override
  Future<ChannelTitle> titleDetails(ChannelTitle title) async => title;
}

void main() {
  for (final size in [const Size(390, 844), const Size(1280, 800)]) {
    testWidgets('mixed channel catalogue and scoped playback at $size', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final posts = [
        post(1001, 'The Expanse S01E01.mkv'),
        post(1002, 'The Expanse S02E01.mkv'),
        post(1003, 'Dune (2021).mkv'),
        post(1004, 'VID_20260101.mkv'),
      ];
      final metadata = _CatalogueMetadata();
      final td = FakeTd()
        ..onRequest = (request) async => switch (request['@type']) {
          'searchChatMessages' => {
            'messages':
                request['filter']?['@type'] == 'searchMessagesFilterVideo'
                ? posts
                : [],
            'next_from_message_id': 0,
          },
          'getChatHistory' => {'messages': []},
          'getMessage' => posts.firstWhere(
            (item) => item['id'] == request['message_id'],
          ),
          _ => null,
        };
      final telegram = TelegramService(
        Directory('unused'),
        MemoryVault(),
        transport: td,
      )..state = 'authorizationStateReady';
      final settings = MemorySettings()
        ..reducedMotion = true
        ..selectedChannels = [channel]
        ..videoChannelId = channel.id;
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(telegram.request),
        settings,
      );
      addTearDown(metadata.close);
      addTearDown(telegram.shutdown);
      addTearDown(player.shutdown);

      Future<void> tap(Finder target) async {
        if (target.hitTestable().evaluate().isEmpty) {
          await tester.ensureVisible(target);
        }
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(
        MaterialApp(
          home: TelegramVideoView(
            telegram: telegram,
            music: player,
            channelMetadata: metadata,
            createVideoController: createFakeVideoController,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tap(find.byTooltip('Library'));
      expect(find.text('All Videos'), findsOneWidget);
      expect(find.text('The Expanse'), findsOneWidget);
      expect(find.text('Dune'), findsOneWidget);
      await tap(find.byTooltip('Sort collections: Title (A–Z)'));
      await tap(find.text('Title (Z–A)'));
      expect(
        tester.getTopLeft(find.text('The Expanse')).dx,
        lessThan(tester.getTopLeft(find.text('Dune')).dx),
      );
      await tap(find.byTooltip('Sort collections: Title (Z–A)'));
      await tap(find.text('Highest rated'));
      expect(
        tester.getTopLeft(find.text('Dune')).dx,
        lessThan(tester.getTopLeft(find.text('The Expanse')).dx),
      );
      final search = find.byType(TextFormField);
      await tester.enterText(search, 'dune');
      await tester.pumpAndSettle();
      expect(find.text('The Expanse'), findsNothing);
      await tester.enterText(search, '');
      await tester.pumpAndSettle();
      expect(
        metadata.artwork,
        containsAll([
          'https://example.com/dune-poster.jpg',
          'https://example.com/dune-backdrop.jpg',
        ]),
      );
      await tap(find.text('Dune'));
      final hero = find.byKey(const ValueKey('channel-metadata-title'));
      final poster = find.byKey(const ValueKey('channel-metadata-poster'));
      final film = find.byKey(ValueKey('${channel.id}:1003'));
      expect(tester.widget<Text>(hero).data, 'Dune');
      expect(find.text('2021 · Film · 8.2/10'), findsOneWidget);
      expect(find.text('155 min'), findsOneWidget);
      expect(find.text('Science Fiction'), findsOneWidget);
      expect(find.text('Change title'), findsOneWidget);
      expect(
        tester.getTopLeft(film).dy,
        greaterThan(tester.getTopLeft(poster).dy),
      );
      if (size.width == 1280) {
        expect(tester.getSize(poster), const Size(126, 184));
        expect(
          find.byKey(const ValueKey('channel-metadata-desktop-banner')),
          findsOneWidget,
        );
      }
      expect(search, findsNothing);
      await tap(find.byTooltip('Search videos'));
      await tester.enterText(search, 'no such video');
      await tester.pumpAndSettle();
      expect(film, findsNothing);
      await tap(find.byTooltip('Close video search'));
      expect(film, findsOneWidget);
      await tap(find.byTooltip('Back to catalogue'));
      await tap(find.text('The Expanse'));
      expect(
        find.text('A series about a solar system in conflict.'),
        findsOneWidget,
      );
      expect(find.text('Season 1'), findsOneWidget);
      expect(find.text('Season 2'), findsOneWidget);
      expect(find.byKey(ValueKey('${channel.id}:1003')), findsNothing);

      await tap(find.byTooltip('Collection actions'));
      await tap(find.text('Split collection'));
      await tester.enterText(
        find.widgetWithText(TextField, 'New collection title'),
        'Extras',
      );
      await tap(find.widgetWithText(CheckboxListTile, 'The Expanse S02E01'));
      await tap(find.widgetWithText(FilledButton, 'Split'));
      expect(find.text('Extras'), findsOneWidget);
      expect(find.byKey(ValueKey('${channel.id}:1002')), findsOneWidget);
      await tap(find.byTooltip('Collection actions'));
      await tap(find.text('Merge into another collection'));
      await tap(find.widgetWithText(ListTile, 'The Expanse'));

      await tap(find.byTooltip('Back to catalogue'));
      await tap(find.text('Uncategorized'));
      final unknown = find.byKey(ValueKey('${channel.id}:1004'));
      expect(unknown, findsOneWidget);
      await tap(
        find.descendant(
          of: unknown,
          matching: find.byTooltip('Video actions for VID_20260101'),
        ),
      );
      await tap(find.text('Move to collection'));
      await tap(find.widgetWithText(ListTile, 'Dune'));
      expect(unknown, findsNothing);

      await tap(find.byTooltip('Channel organization'));
      await tap(find.text('Single Series'));
      expect(find.text('All Videos'), findsNothing);
      await tap(find.byTooltip('Channel organization'));
      await tap(find.text('Mixed Media'));
      if (find.byTooltip('Back to catalogue').evaluate().isNotEmpty) {
        await tap(find.byTooltip('Back to catalogue'));
      }
      await tap(find.text('All Videos'));
      final first = find.byKey(ValueKey('${channel.id}:1001'));
      await tester.ensureVisible(first);
      await tester.tap(first);
      try {
        await tester.pump();
        await tester.pump();
        final playback = tester.widget<VideoPlayback>(
          find.byType(VideoPlayback),
        );
        expect(playback.sources.map((source) => source.id), [
          'telegram:${channel.id}:1001',
          'telegram:${channel.id}:1002',
        ]);
        expect(tester.takeException(), isNull);
      } finally {
        final playback = tester
            .widgetList<VideoPlayback>(find.byType(VideoPlayback))
            .singleOrNull;
        final closed = playback?.proxy.errors.drain<void>();
        await tester.pumpWidget(const SizedBox.shrink());
        if (closed != null) await drainVideoWork(tester, closed);
      }
    });
  }
}
