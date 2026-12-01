import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:auralis/app_popups.dart';
import 'package:auralis/channel_metadata.dart';
import 'package:auralis/channel_metadata_view.dart';
import 'package:auralis/video_channel_editions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

const title = ChannelTitle(
  id: '12',
  provider: 'AniList',
  title: 'Official title',
  description: 'A full synopsis of the selected anime.',
  nativeTitle: '作品',
  genres: ['Action', 'Drama'],
  episodes: 12,
  minutes: 24,
  year: 2026,
  rating: 85,
);

class FakeMetadata extends ChannelMetadataRepository {
  FakeMetadata() : super(Directory('unused'));
  final requests = <int, Completer<MetadataMatch>>{};
  final searchedKinds = <MetadataKind>[];
  ChannelTitle? selected;
  @override
  Future<MetadataMatch> identify(int id, String name) =>
      requests.putIfAbsent(id, Completer<MetadataMatch>.new).future;
  @override
  Future<File?> image(String url) async => null;

  @override
  Future<List<ChannelTitle>> search(
    String query, {
    MetadataKind kind = MetadataKind.any,
  }) async {
    searchedKinds.add(kind);
    return [title];
  }

  @override
  Future<void> select(int id, String name, ChannelTitle value) async {
    selected = value;
  }

  @override
  Future<MetadataMatch> identifySaved(int id) async =>
      MetadataMatch(selected: selected, manual: true);
}

void main() {
  testWidgets('shows numbered movies and full titles in the edition menu', (
    tester,
  ) async {
    final repository = FakeMetadata();
    addTearDown(repository.close);
    const first = VideoChannelEdition(
      key: 'first movie',
      label: 'Movie · First film title',
      isMovie: true,
    );
    const second = VideoChannelEdition(
      key: 'second movie',
      label: 'Movie · Second film title',
      isMovie: true,
    );
    VideoChannelEdition? chosen;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChannelMetadataHeader(
            channelId: -1,
            channelName: 'Channel name',
            repository: repository,
            editions: const [first, second],
            edition: first,
            onEditionSelected: (edition) => chosen = edition,
          ),
        ),
      ),
    );
    repository.requests[-1]!.complete(const MetadataMatch());
    await tester.pumpAndSettle();

    final selector = find.byKey(const ValueKey('channel-edition-select'));
    final firstRow = find.widgetWithText(AuralisMenuRow, 'Movie 1');
    final secondRow = find.widgetWithText(AuralisMenuRow, 'Movie 2');
    expect(
      find.descendant(of: selector, matching: find.text('Movie 1')),
      findsOneWidget,
    );
    expect(secondRow, findsNothing);
    await tester.tap(selector);
    await tester.pumpAndSettle();
    expect(tester.widget<AuralisMenuRow>(firstRow).selected, isTrue);
    expect(tester.widget<AuralisMenuRow>(secondRow).subtitle, second.label);
    await tester.tap(secondRow);
    await tester.pumpAndSettle();
    expect(chosen, second);
    expect(secondRow, findsNothing);
  });

  for (final (size, scale) in [
    (const Size(390, 844), 1.0),
    (const Size(1280, 800), 1.0),
    (const Size(320, 568), 2.0),
  ]) {
    testWidgets('channel details and manual selection fit $size / $scale', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final repository = FakeMetadata();
      addTearDown(repository.close);
      var plays = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ChannelMetadataHeader(
                channelId: -1,
                channelName: 'Channel name',
                repository: repository,
                onPlay: () => plays++,
              ),
            ),
          ),
        ),
      );
      repository.requests[-1]!.complete(const MetadataMatch(selected: title));
      await tester.pumpAndSettle();
      expect(find.text('Official title'), findsOneWidget);
      expect(find.text('Channel name'), findsNothing);
      expect(find.textContaining('channel videos'), findsNothing);
      expect(find.text('Source: AniList'), findsNothing);
      expect(
        find.text('12 catalogue episodes · 24 min / episode'),
        findsOneWidget,
      );
      final start = find.byKey(const ValueKey('channel-metadata-play'));
      await tester.ensureVisible(start);
      await tester.tap(start);
      expect(plays, 1);
      final choose = find.byKey(const ValueKey('channel-metadata-choose'));
      await tester.ensureVisible(choose);
      await tester.tap(choose);
      await tester.pumpAndSettle();
      expect(find.text('Find the correct title'), findsOneWidget);
      final sourcePicker = find.widgetWithText(ListTile, 'Search in');
      await tester.ensureVisible(sourcePicker);
      await tester.tap(sourcePicker);
      await tester.pumpAndSettle();
      final automatic = find.widgetWithText(
        ListTile,
        'Automatic · AniList first',
      );
      expect(tester.widget<ListTile>(automatic.last).selected, isTrue);
      final films = find.widgetWithText(ListTile, 'Films · Wikipedia');
      await tester.ensureVisible(films);
      await tester.tap(films);
      await tester.pumpAndSettle();
      expect(repository.searchedKinds, [MetadataKind.any, MetadataKind.film]);
      expect(
        find.widgetWithText(ListTile, 'Films · Wikipedia'),
        findsOneWidget,
      );
      if (scale == 1) {
        await tester.tap(find.text('Metadata source'));
        await tester.pumpAndSettle();
        expect(find.text('Source: AniList'), findsOneWidget);
        await tester.tap(find.widgetWithText(TextButton, 'Close'));
        await tester.pumpAndSettle();
      }
      final candidate = find.byKey(
        const ValueKey(('metadata-candidate', 'AniList:12')),
      );
      await tester.ensureVisible(candidate);
      await tester.tap(candidate);
      await tester.pumpAndSettle();
      expect(repository.selected, title);
      expect(find.text('Find the correct title'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('desktop banner blends across its edge at 125% scaling', (
    tester,
  ) async {
    const ratio = 1.25;
    tester.view.devicePixelRatio = ratio;
    tester.view.physicalSize = const Size(1601, 1000);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final repository = FakeMetadata();
    addTearDown(repository.close);
    const capture = ValueKey('capture-channel-metadata');
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          colorScheme: const ColorScheme.dark(
            surfaceContainerLow: Color(0xff181b21),
            surfaceContainerHigh: Colors.white,
          ),
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: RepaintBoundary(
              key: capture,
              child: ChannelMetadataHeader(
                channelId: -1,
                channelName: 'Channel name',
                repository: repository,
              ),
            ),
          ),
        ),
      ),
    );
    repository.requests[-1]!.complete(
      const MetadataMatch(
        selected: ChannelTitle(
          id: '12',
          provider: 'AniList',
          title: 'Official title',
          banner: 'https://example.test/banner.png',
        ),
      ),
    );
    await tester.pumpAndSettle();

    final boundary = find.byKey(capture);
    final banner = find.byKey(
      const ValueKey('channel-metadata-desktop-banner'),
    );
    final origin = tester.getTopLeft(boundary);
    final edge = (tester.getTopLeft(banner).dx - origin.dx) * ratio;
    final width = tester.getSize(boundary).width * ratio;
    final pixels = (await tester.runAsync(() async {
      final render = tester.renderObject<RenderRepaintBoundary>(boundary);
      final image = await render.toImage(pixelRatio: ratio);
      try {
        final bytes = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        return [
          for (final x in [
            edge.floor() - 1,
            edge.floor(),
            edge.ceil() + 1,
            edge.ceil() + 8,
            (width * .7).floor(),
            (width * .95).floor(),
          ])
            bytes.getUint32((32 * image.width + x) * 4),
        ];
      } finally {
        image.dispose();
      }
    }))!;
    expect(pixels.take(4), everyElement(0x181b21ff));
    expect(pixels[4], greaterThan(pixels[3]));
    expect(pixels[5], greaterThan(pixels[4]));
  });

  testWidgets(
    'late results from a previous channel never overwrite the new channel',
    (tester) async {
      final repository = FakeMetadata();
      addTearDown(repository.close);
      Future<void> show(int id) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ChannelMetadataHeader(
                channelId: id,
                channelName: 'Channel $id',
                repository: repository,
              ),
            ),
          ),
        ),
      );
      await show(1);
      await show(2);
      repository.requests[1]!.complete(const MetadataMatch(selected: title));
      await tester.pumpAndSettle();
      expect(find.text('Official title'), findsNothing);
      expect(find.text('Channel 2'), findsOneWidget);
      repository.requests[2]!.complete(const MetadataMatch(failed: true));
      await tester.pumpAndSettle();
      expect(find.text('Identify title'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
