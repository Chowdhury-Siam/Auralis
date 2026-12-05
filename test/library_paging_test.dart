import 'dart:io';

import 'package:auralis/app.dart';
import 'package:auralis/app_theme.dart';
import 'package:auralis/library_widgets.dart';
import 'package:auralis/models.dart';
import 'package:auralis/player.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:auralis/video_library.dart';
import 'package:auralis/video_playback_data.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

void main() {
  for (final reduced in [false, true]) {
    testWidgets(
      'collection pager follows swipe, shortcuts and rapid changes: reduced=$reduced',
      (tester) async {
        var selected = 0;
        late StateSetter update;
        final changes = <int>[];
        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return Scaffold(
                  body: LibraryLayout(
                    collections: const [
                      ('One', Icons.looks_one),
                      ('Two', Icons.looks_two),
                      ('Three', Icons.looks_3),
                      ('Four', Icons.looks_4),
                    ],
                    index: selected,
                    reducedMotion: reduced,
                    onSelected: (index) => update(() => selected = index),
                    body: LibraryCollectionPager(
                      index: selected,
                      count: 4,
                      reducedMotion: reduced,
                      onChanged: (index) {
                        changes.add(index);
                        update(() => selected = index);
                      },
                      itemBuilder: (_, index) =>
                          Center(child: Text('Collection $index')),
                    ),
                  ),
                );
              },
            ),
          ),
        );
        final pager = find.byType(LibraryCollectionPager);
        await tester.drag(pager, const Offset(-600, 0));
        await tester.pumpAndSettle();
        expect(selected, 1);
        expect(changes, [1]);
        await tester.tap(find.byTooltip('Show Four'));
        await tester.pumpAndSettle();
        expect(selected, 3);
        expect(changes, [
          1,
        ], reason: 'Programmatic paging must not select intermediate pages.');
        update(() => selected = 0);
        await tester.pump();
        update(() => selected = 2);
        await tester.pumpAndSettle();
        expect(selected, 2);
        final page = tester.widget<PageView>(find.byType(PageView));
        expect(page.controller!.page, 2);
        await tester.drag(
          pager,
          const Offset(-600, 0),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        expect(selected, 3);
        await tester.drag(pager, const Offset(-600, 0));
        await tester.pumpAndSettle();
        expect(selected, 3, reason: 'The final collection must not wrap.');
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'collection paging keeps scroll positions and does not consume vertical drags',
    (tester) async {
      var selected = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, update) => Scaffold(
              body: LibraryCollectionPager(
                index: selected,
                count: 3,
                onChanged: (index) => update(() => selected = index),
                itemBuilder: (_, index) => ListView.builder(
                  key: PageStorageKey('collection-$index'),
                  itemCount: 60,
                  itemBuilder: (_, row) =>
                      SizedBox(height: 60, child: Text('Page $index row $row')),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.drag(find.byType(ListView), const Offset(0, -360));
      await tester.pumpAndSettle();
      expect(selected, 0);
      final firstList = find.byKey(const PageStorageKey('collection-0'));
      double position() => tester
          .state<ScrollableState>(
            find.descendant(of: firstList, matching: find.byType(Scrollable)),
          )
          .position
          .pixels;
      final before = position();
      expect(before, greaterThan(0));
      final pager = find.byType(LibraryCollectionPager);
      await tester.drag(pager, const Offset(-600, 0));
      await tester.pumpAndSettle();
      await tester.drag(pager, const Offset(-600, 0));
      await tester.pumpAndSettle();
      expect(selected, 2);
      await tester.drag(pager, const Offset(600, 0));
      await tester.pumpAndSettle();
      await tester.drag(pager, const Offset(600, 0));
      await tester.pumpAndSettle();
      expect(selected, 0);
      expect(position(), closeTo(before, .1));
      expect(tester.takeException(), isNull);
    },
  );

  for (final mode in AppInterface.values) {
    testWidgets(
      '${mode.name} Library swipes collections and keeps navigation and playback intact',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final settings = MemorySettings()..defaultInterface = mode;
        settings.playlists['Evening mix'] = [];
        final audio = FakeAudio();
        final player = PlayerController(
          audio,
          TelegramStreamProxy((_) async => {}),
          settings,
        );
        final telegram = TelegramService(
          Directory('unused'),
          MemoryVault(),
          transport: FakeTd(),
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox());
          await player.shutdown();
          await telegram.shutdown();
        });
        await tester.pumpWidget(AuralisApp(player: player, telegram: telegram));
        await tester.pumpAndSettle();
        final video = mode == AppInterface.video;
        final navigation = find.byKey(
          ValueKey(video ? 'video-navigation' : 'app-navigation'),
        );
        await tester.tap(
          find.descendant(
            of: navigation,
            matching: find.byIcon(
              video ? Icons.video_library_rounded : Icons.library_music_rounded,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final pager = find.byKey(
          ValueKey(video ? 'video-library-pager' : 'music-library-pager'),
        );
        final title = find.byKey(const ValueKey('page-title'));
        final labels = video
            ? ['Library', 'History']
            : [
                'All songs',
                'Artists',
                'Favorites',
                'Playlists',
                'Recently played',
              ];
        expect(find.byTooltip('Show Offline'), findsNothing);
        for (final label in labels.skip(1)) {
          await tester.drag(pager, const Offset(-320, 0));
          await tester.pumpAndSettle();
          expect(tester.widget<Text>(title).data, label);
          if (video) expect(find.text('Video history'), findsOneWidget);
          expect(navigation.hitTestable(), findsOneWidget);
          expect(player.queue, isEmpty);
          expect(audio.playing, isFalse);
          expect(tester.takeException(), isNull, reason: label);
        }
        await tester.tap(find.byTooltip('Show ${labels.first}'));
        await tester.pumpAndSettle();
        if (video) {
          expect(find.text('Video history'), findsNothing);
          await tester.tap(find.byTooltip('Show History'));
          await tester.pumpAndSettle();
          expect(find.text('Video history'), findsOneWidget);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(find.text('Video history'), findsNothing);
        } else {
          expect(tester.widget<Text>(title).data, labels.first);
          await tester.tap(find.byTooltip('Show Playlists'));
          await tester.pumpAndSettle();
          expect(tester.widget<Text>(title).data, 'Playlists');
          expect(find.text('Evening mix'), findsOneWidget);
        }
        expect(settings.playlists.containsKey('Evening mix'), isTrue);
      },
      variant: TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.windows,
      }),
    );
  }

  testWidgets(
    'embedded video history playback calls its owner without popping Library',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final data = VideoPlaybackData();
      const source = VideoSource.telegram(
        Track(id: '-100:17', title: 'Episode', artist: '', source: 'Channel'),
      );
      final local = VideoSource.file(Uri.file('/movies/private.mp4'), 'Private');
      data.recordVideo(local);
      data.recordVideo(source);
      VideoSelection? selected;
      await tester.pumpWidget(
        MaterialApp(
          theme: auralisTheme(ColorScheme.fromSeed(seedColor: Colors.purple)),
          home: VideoLibraryPage(
            data: data,
            save: () async {},
            embedded: true,
            onPlay: (value) => selected = value,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Private'), findsNothing);
      expect(data.history.containsKey(local.id), isTrue);
      await tester.tap(find.text('Episode'));
      await tester.pumpAndSettle();
      expect(selected!.$1, [source]);
      expect(selected!.$2, 0);
      expect(find.byType(VideoLibraryPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
