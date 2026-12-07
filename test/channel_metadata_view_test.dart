import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:auralis/app_popups.dart';
import 'package:auralis/channel_metadata.dart';
import 'package:auralis/channel_metadata_view.dart';
import 'package:auralis/video_channel_editions.dart';
import 'package:auralis/video_library.dart' show VideoEpisodePlaceholder;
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
  final imageRequests = <String>[];
  final images = <String, File>{};
  final searchedKinds = <MetadataKind>[];
  List<ChannelTitle> results = [title];
  ChannelTitle? selected;
  @override
  Future<MetadataMatch> identify(int id, String name) =>
      requests.putIfAbsent(id, Completer<MetadataMatch>.new).future;
  @override
  Future<File?> image(String url) async {
    imageRequests.add(url);
    return images[url];
  }

  @override
  Future<List<ChannelTitle>> search(
    String query, {
    MetadataKind kind = MetadataKind.any,
  }) async {
    searchedKinds.add(kind);
    return results;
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
  testWidgets(
    'Video header opens its poster and clears it across edition changes',
    (tester) async {
      final repository = FakeMetadata();
      addTearDown(repository.close);
      const missing = VideoChannelEdition(key: 'season:2', label: 'Season 2');
      const available = 'https://example.test/film.png';
      const unavailable = 'https://example.test/missing.png';
      repository.images[available] = File('test/fixtures/cover.png');
      VideoChannelEdition movie(String url) => VideoChannelEdition(
        key: 'catalogue:movie',
        label: 'Movie',
        isMovie: true,
        title: ChannelTitle(
          id: 'film',
          provider: 'AniList',
          title: 'A film',
          cover: url,
        ),
      );
      final match = Future.value(const MetadataMatch());
      Widget view(VideoChannelEdition edition) => MaterialApp(
        home: Scaffold(
          body: ChannelMetadataHeader(
            channelId: -1,
            channelName: 'Channel name',
            repository: repository,
            match: match,
            edition: edition,
          ),
        ),
      );
      final poster = find.byKey(const ValueKey('channel-metadata-poster'));
      final placeholder = find.descendant(
        of: poster,
        matching: find.byType(VideoEpisodePlaceholder),
      );
      await tester.pumpWidget(view(missing));
      await tester.pumpAndSettle();
      expect(placeholder, findsOneWidget);
      expect(repository.imageRequests, isEmpty);
      final decoration =
          tester
                  .widget<DecoratedBox>(
                    find.descendant(
                      of: placeholder,
                      matching: find.byType(DecoratedBox),
                    ),
                  )
                  .decoration
              as BoxDecoration;
      expect(
        decoration.image?.image,
        const AssetImage('assets/branding/video-thumbnail-placeholder.webp'),
      );

      final thumbnail = ResizeImage(
        FileImage(repository.images[available]!),
        width: 360,
      );
      await tester.runAsync(
        () => precacheImage(thumbnail, tester.element(poster)),
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(view(movie(available)));
      await tester.pumpAndSettle();
      final renderedPoster = find.descendant(
        of: poster,
        matching: find.byType(Image),
      );
      expect(renderedPoster, findsOneWidget);
      expect(placeholder, findsNothing);

      final openPoster = find.byTooltip('View poster');
      expect(openPoster, findsOneWidget);
      await tester.tap(openPoster);
      await tester.pumpAndSettle();
      final preview = find.byKey(const ValueKey('channel-poster-preview'));
      expect(preview, findsOneWidget);
      final image = tester.widget<Image>(preview);
      expect(image.fit, BoxFit.contain);
      expect(image.semanticLabel, 'A film poster');
      expect(
        tester.getSize(preview).width,
        greaterThan(tester.getSize(poster).width),
      );
      expect(repository.imageRequests, [available]);
      await tester.tap(find.byTooltip('Close poster'));
      await tester.pumpAndSettle();
      expect(preview, findsNothing);

      await tester.pumpWidget(view(missing));
      await tester.pumpAndSettle();
      expect(renderedPoster, findsNothing);
      expect(openPoster, findsNothing);
      expect(placeholder, findsOneWidget);

      await tester.pumpWidget(view(movie(unavailable)));
      await tester.pumpAndSettle();
      expect(find.text('A film'), findsOneWidget);
      expect(placeholder, findsOneWidget);
      expect(repository.imageRequests, [available, unavailable]);
      expect(tester.takeException(), isNull);
    },
  );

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

  testWidgets('special editions use short labels in the selector', (
    tester,
  ) async {
    final repository = FakeMetadata();
    addTearDown(repository.close);
    const first = VideoChannelEdition(
      key: 'first special',
      label: 'Special · First special title',
      isSpecial: true,
    );
    const second = VideoChannelEdition(
      key: 'second special',
      label: 'Special · Second special title',
      isSpecial: true,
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
    expect(
      find.descendant(of: selector, matching: find.text('Special')),
      findsOneWidget,
    );
    await tester.tap(selector);
    await tester.pumpAndSettle();
    final firstRow = find.widgetWithText(AuralisMenuRow, 'Special 1');
    final secondRow = find.widgetWithText(AuralisMenuRow, 'Special 2');
    expect(tester.widget<AuralisMenuRow>(firstRow).selected, isTrue);
    expect(tester.widget<AuralisMenuRow>(secondRow).subtitle, isNull);
    await tester.tap(secondRow);
    await tester.pumpAndSettle();
    expect(chosen, second);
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
      expect(find.text('Find a title'), findsOneWidget);
      final sourcePicker = find.byTooltip(
        'Search in: Automatic · AniList first',
      );
      await tester.ensureVisible(sourcePicker);
      await tester.tap(sourcePicker);
      await tester.pumpAndSettle();
      final automatic = find.widgetWithText(
        AuralisMenuRow,
        'Automatic · AniList first',
      );
      expect(tester.widget<AuralisMenuRow>(automatic).selected, isTrue);
      const film = ChannelTitle(
        id: 'tt0816692',
        provider: 'Cinemeta',
        title: 'Interstellar',
        url: 'https://www.imdb.com/title/tt0816692/',
      );
      repository.results = [film];
      final catalogue = find.widgetWithText(
        AuralisMenuRow,
        'TV & films · Cinemeta',
      );
      await tester.ensureVisible(catalogue);
      await tester.tap(catalogue);
      await tester.pumpAndSettle();
      expect(repository.searchedKinds, [
        MetadataKind.any,
        MetadataKind.tvAndFilm,
      ]);
      expect(
        find.byTooltip('Search in: TV & films · Cinemeta'),
        findsOneWidget,
      );
      if (scale == 1) {
        await tester.tap(find.byTooltip('Metadata source'));
        await tester.pumpAndSettle();
        expect(find.text('Source: AniList'), findsOneWidget);
        await tester.tap(find.widgetWithText(TextButton, 'Close'));
        await tester.pumpAndSettle();
      } else {
        final query = find.byKey(const ValueKey('channel-metadata-query'));
        await tester.enterText(query, 'A new title');
        tester.view.viewInsets = const FakeViewPadding(bottom: 298);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();
        expect(tester.testTextInput.isVisible, isTrue);
        expect(query.hitTestable(), findsOneWidget);
        expect(find.byTooltip('Search titles').hitTestable(), findsOneWidget);
        await tester.testTextInput.receiveAction(TextInputAction.search);
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();
        expect(repository.searchedKinds.last, MetadataKind.tvAndFilm);
        expect(repository.searchedKinds.length, 3);
      }
      final candidate = find.byKey(
        const ValueKey(('metadata-candidate', 'Cinemeta:tt0816692')),
      );
      await tester.ensureVisible(candidate);
      await tester.tap(candidate);
      await tester.pumpAndSettle();
      expect(repository.selected, film);
      expect(find.text('Find a title'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'title picker keeps search controls visible while results scroll',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final repository = FakeMetadata();
      addTearDown(repository.close);
      final results = [
        title,
        for (var i = 0; i < 15; i++)
          ChannelTitle(id: 'result-$i', provider: 'AniList', title: 'Title $i'),
      ];
      repository.results = results;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChannelMetadataHeader(
              channelId: -1,
              channelName: 'Channel name',
              repository: repository,
            ),
          ),
        ),
      );
      repository.requests[-1]!.complete(const MetadataMatch(selected: title));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('channel-metadata-choose')));
      await tester.pumpAndSettle();

      final current = find.byKey(ValueKey(('metadata-candidate', title.key)));
      expect(
        find.descendant(
          of: current,
          matching: find.byIcon(Icons.check_circle_rounded),
        ),
        findsOneWidget,
      );
      final last = find.byKey(
        ValueKey(('metadata-candidate', results.last.key)),
      );
      final query = find.byKey(const ValueKey('channel-metadata-query'));
      final queryTop = tester.getTopLeft(query);
      expect(last, findsNothing);
      await tester.scrollUntilVisible(
        last,
        160,
        scrollable: find.byWidgetPredicate(
          (widget) =>
              widget is Scrollable &&
              widget.axisDirection == AxisDirection.down,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(query.hitTestable()), queryTop);
      await tester.tap(last);
      await tester.pumpAndSettle();
      expect(repository.selected, results.last);
    },
  );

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
