import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:auralis/app.dart';
import 'package:auralis/app_navigation.dart';
import 'package:auralis/app_popups.dart';
import 'package:auralis/channel_metadata.dart';
import 'package:auralis/channel_metadata_view.dart';
import 'package:auralis/discovery_widgets.dart';
import 'package:auralis/library_widgets.dart';
import 'package:auralis/models.dart';
import 'package:auralis/player.dart';
import 'package:auralis/storage.dart';
import 'package:auralis/telegram/td_transport.dart';
import 'package:auralis/video_playback.dart';
import 'package:auralis/video_playback_data.dart';
import 'package:auralis/video_library.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';
import 'telegram_video_test.dart' show channel, post;
import 'video_playback_test.dart'
    show createFakeVideoController, drainVideoWork;

final _editionSelector = find.byKey(const ValueKey('channel-edition-select'));

Future<void> _settleVideoChannel(WidgetTester tester, Finder video) async {
  final loading = find.byWidgetPredicate(
    (widget) => widget is LinearProgressIndicator && widget.value == null,
  );
  await pumpUntil(
    tester,
    () => video.evaluate().isNotEmpty && loading.evaluate().isEmpty,
    reason: 'The selected channel did not finish loading.',
  );
  await tester.pumpAndSettle();
}

Future<void> _pickEdition(WidgetTester tester, String label) async {
  await tester.ensureVisible(_editionSelector);
  await tester.tap(_editionSelector);
  await tester.pumpAndSettle();
  final option = find.widgetWithText(AuralisMenuRow, label);
  await tester.ensureVisible(option);
  await tester.tap(option);
  await tester.pumpAndSettle();
  expect(
    find.descendant(of: _editionSelector, matching: find.text(label)),
    findsOneWidget,
  );
}

class _BrowseMetadata extends ChannelMetadataRepository {
  _BrowseMetadata(
    this.channelId, {
    this.withBanner = false,
    this.waitForMatch,
    this.savedTitle,
    this.editions = const {},
  }) : super(Directory('unused'));

  static const posterUrl = 'https://example.test/series-poster.png';
  final int channelId;
  final bool withBanner;
  final Future<void>? waitForMatch;
  final ChannelTitle? savedTitle;
  final Map<String, AnimeEditions> editions;
  final lookups = <int>[];

  @override
  Future<MetadataMatch> identify(int id, String name) async {
    lookups.add(id);
    if (waitForMatch case final waiting?) await waiting;
    return identifySaved(id);
  }

  @override
  Future<MetadataMatch> identifySaved(int id) async => id == channelId
      ? MetadataMatch(
          selected:
              savedTitle ??
              ChannelTitle(
                id: '1',
                provider: 'AniList',
                title: 'Archive series',
                format: 'TV',
                cover: posterUrl,
                banner: withBanner ? posterUrl : null,
                description: withBanner ? 'The archive series synopsis.' : '',
              ),
        )
      : const MetadataMatch();

  static const secondPoster = 'https://example.test/second-season.png';

  @override
  Future<AnimeEditions?> animeEditions(ChannelTitle title) async =>
      editions[title.id] ??
      const AnimeEditions(
        hasPrequel: false,
        related: [
          ChannelTitle(
            id: '2',
            provider: 'AniList',
            title: 'Archive series Season 2',
            format: 'TV',
            cover: secondPoster,
          ),
        ],
      );

  @override
  Future<List<ChannelTitle>> search(
    String name, {
    MetadataKind kind = MetadataKind.any,
  }) async => [];

  @override
  Future<File?> image(String url) async => File('test/fixtures/cover.png');
}

class _ThumbnailTelegram extends TelegramService {
  _ThumbnailTelegram(FakeTd transport, this.fullThumbnail, {Directory? root})
    : super(root ?? Directory('unused'), MemoryVault(), transport: transport);

  final Future<Uint8List?> fullThumbnail;
  final _missingThumbnail = Future<Uint8List?>.value();

  @override
  Future<Uint8List?> videoThumbnail(int fileId, String title) {
    episodeThumbnailRequests.add(fileId);
    return fileId == 93 ? fullThumbnail : _missingThumbnail;
  }

  final episodeThumbnailRequests = <int>[];
}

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

  for (final style in AppNavigationStyle.values) {
    testWidgets(
      'Video Browse shares Music navigation appearance and searches for channels: ${style.name}',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        tester.view.padding = const FakeViewPadding(top: 32, bottom: 34);
        tester.view.viewPadding = const FakeViewPadding(top: 32, bottom: 34);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewPadding);
        final td = FakeTd();
        td.onRequest = (request) async =>
            request['@type'] == 'searchChatMessages'
            ? {
                'messages':
                    request['chat_id'] == channel.id &&
                        request['filter']?['@type'] ==
                            'searchMessagesFilterVideo'
                    ? [
                        post(30, 'Full movie.mp4'),
                        for (var index = 1; index <= 18; index++)
                          post(
                            100 + index,
                            'Video ${index.toString().padLeft(2, '0')}.mp4',
                          ),
                      ]
                    : [],
                'next_from_message_id': 0,
              }
            : null;
        final telegram = TelegramService(
          Directory('unused'),
          MemoryVault(),
          transport: td,
        )..state = 'authorizationStateReady';
        final settings = MemorySettings()
          ..defaultInterface = AppInterface.video
          ..selectedChannels = [channel, const MusicChat(-100456, 'Music only')]
          ..navigationStyle = style
          ..navigationRadius = 18;
        final player = PlayerController(
          FakeAudio(),
          TelegramStreamProxy(telegram.request),
          settings,
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox());
          await player.shutdown();
          await telegram.shutdown();
        });
        await tester.pumpWidget(AuralisApp(player: player, telegram: telegram));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('video-home-hero')), findsOneWidget);
        expect(find.byTooltip('Open video files'), findsNothing);
        expect(find.byIcon(Icons.folder_open_rounded), findsNothing);
        expect(find.byTooltip('Settings'), findsNothing);
        final musicShortcut = find.widgetWithIcon(
          IconButton,
          Icons.music_note_rounded,
        );
        expect(musicShortcut, findsNothing);
        final navigation = find.byKey(const ValueKey('video-navigation'));
        if (style == AppNavigationStyle.fullWidth) {
          expect(
            tester
                .widget<NavigationBar>(find.byType(NavigationBar))
                .destinations
                .whereType<NavigationDestination>()
                .map((destination) => destination.label),
            contains('Browse'),
          );
        } else {
          expect(
            find.descendant(of: navigation, matching: find.byTooltip('Browse')),
            findsOneWidget,
          );
        }
        expect(tester.widget<AppNavigation>(navigation).style, style);
        expect(tester.widget<AppNavigation>(navigation).radius, 18);
        final floating = style != AppNavigationStyle.fullWidth;
        expect(
          find.byType(NavigationBar),
          floating ? findsNothing : findsOneWidget,
        );
        final scaffold = find.byType(Scaffold).first;
        expect(tester.widget<Scaffold>(scaffold).extendBody, floating);

        void expectVideoViewport() {
          final viewport = find.byType(CustomScrollView);
          final bottom = tester.getRect(viewport).bottom;
          final navTop = tester.getRect(navigation).top;
          expect(tester.widget<Scaffold>(scaffold).extendBody, floating);
          expect(bottom, floating ? tester.view.physicalSize.height : navTop);
        }

        await tester.tap(
          find.descendant(
            of: navigation,
            matching: find.byIcon(Icons.explore_outlined),
          ),
        );
        await tester.pumpAndSettle();
        final searchField = find.widgetWithText(TextField, 'Search channels');
        final searchButton = find.byTooltip('Search channels');
        expect(searchField, findsNothing);
        expect(searchButton, findsOneWidget);
        expect(find.byTooltip('Settings'), findsNothing);
        expect(find.byTooltip('Choose video channel'), findsNothing);
        expect(find.text(channel.title), findsOneWidget);
        expect(find.text('Music only'), findsNothing);
        expect(settings.videoChannelId, isNull);
        int mediaSearchCount() => td.requests
            .where((request) => request['@type'] == 'searchChatMessages')
            .length;
        final initialMediaChecks = mediaSearchCount();

        await tester.tap(searchButton);
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(searchField).focusNode!.hasFocus,
          isTrue,
        );
        await tester.enterText(searchField, 'Full movie');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(find.text('No matching channels'), findsOneWidget);
        expect(mediaSearchCount(), initialMediaChecks);
        await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
        await tester.pumpAndSettle();
        expect(searchField, findsNothing);
        expect(find.text('Music only'), findsNothing);
        await tester.tap(searchButton);
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(searchField).controller!.text, isEmpty);

        await tester.enterText(searchField, channel.title.toUpperCase());
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Select channel'));
        await pumpUntil(
          tester,
          () => find.text('Full movie').evaluate().isNotEmpty,
          reason: 'The selected channel did not display its video catalogue.',
        );
        await tester.pumpAndSettle();
        expect(tester.widget<AppNavigation>(navigation).selected, 1);
        expect(find.text('Full movie'), findsOneWidget);
        expect(find.byTooltip('Back to channels'), findsOneWidget);
        expect(find.byTooltip('Refresh videos'), findsNothing);
        expect(find.byType(RefreshIndicator), findsOneWidget);
        expect(settings.videoChannelId, channel.id);
        final videoRow = find.byKey(ValueKey('${channel.id}:30'));
        final searchRowSize = tester.getSize(videoRow);
        expectVideoViewport();

        await tester.tap(
          find.descendant(
            of: navigation,
            matching: find.byIcon(Icons.video_library_rounded),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byTooltip('Choose video channel'), findsNothing);
        expect(find.text('Full movie'), findsOneWidget);
        expect(musicShortcut, findsNothing);
        final libraryRowSize = tester.getSize(videoRow);
        expect(libraryRowSize.height, searchRowSize.height);
        expect(libraryRowSize.width, searchRowSize.width - 16);
        expect(find.byType(PopupMenuItem<int>), findsNothing);
        expect(
          find.widgetWithText(TextField, 'Search your videos'),
          findsNothing,
        );
        expectVideoViewport();
        final list = find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        );
        final lastVideo = find.byKey(ValueKey('${channel.id}:118'));
        await tester.scrollUntilVisible(lastVideo, 420, scrollable: list);
        final position = tester.state<ScrollableState>(list).position;
        position.jumpTo(position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(lastVideo.hitTestable(), findsOneWidget);
        expect(
          tester.getRect(lastVideo).bottom,
          lessThan(tester.getRect(navigation).top),
        );
        expect(
          td.requests
              .where((r) => r['@type'] == 'searchChatMessages')
              .skip(initialMediaChecks)
              .map((r) => r['query']),
          ['', ''],
        );
        expect(tester.takeException(), isNull);
        // Home hold still switches interfaces with all three navigation styles.
        final hold = await tester.startGesture(
          tester.getCenter(
            find.descendant(
              of: navigation,
              matching: find.byIcon(Icons.home_rounded),
            ),
          ),
        );
        await tester.pump(const Duration(seconds: 1));
        await hold.up();
        await tester.pumpAndSettle();
        expect(find.text('Your Mix'), findsOneWidget);
        expect(
          tester
              .widget<AppNavigation>(
                find.byKey(const ValueKey('app-navigation')),
              )
              .style,
          style,
        );
      },
    );
  }

  for (final hasPoster in [true, false]) {
    testWidgets(
      'Phone Video Home shows a portrait resume card (series art: $hasPoster)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final metadata = _BrowseMetadata(hasPoster ? channel.id : 0);
        final fullThumbnail = Completer<Uint8List?>();
        final image = File('test/fixtures/cover.png').readAsBytesSync();
        final message = post(70, 'Episode 1.mp4');
        final video = message['content']['video'] as Json;
        video['thumbnail'] = {
          'file': {'id': 93},
        };
        video['minithumbnail'] = {
          'data': base64Encode(
            File('test/fixtures/theme-orange.png').readAsBytesSync(),
          ),
        };
        final transport = FakeTd()
          ..onRequest = (request) async =>
              request['@type'] == 'getMessage' ? message : null;
        final telegram = _ThumbnailTelegram(transport, fullThumbnail.future)
          ..state = 'authorizationStateReady';
        final source = VideoSource.restore({
          'title': 'Episode 1',
          'message': '${channel.id}:70',
          'channel': channel.title,
        })!;
        final settings = MemorySettings()
          ..defaultInterface = AppInterface.video;
        settings.videoPlayback
          ..recordVideo(source)
          ..remember(
            source.id,
            const Duration(minutes: 1),
            const Duration(minutes: 24),
          )
          ..rememberDuration(source, const Duration(minutes: 24));
        final player = PlayerController(
          FakeAudio(),
          TelegramStreamProxy(telegram.request),
          settings,
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox());
          await player.shutdown();
          await telegram.shutdown();
          metadata.close();
        });
        await tester.pumpWidget(
          AuralisApp(
            player: player,
            telegram: telegram,
            channelMetadata: metadata,
          ),
        );
        await tester.pumpAndSettle();

        final hero = find.byKey(const ValueKey('video-home-hero'));
        final poster = find.byKey(const ValueKey('video-home-poster'));
        final artwork = find.descendant(
          of: poster,
          matching: find.byType(Image),
        );
        final series = find.descendant(
          of: poster,
          matching: find.byType(MetadataArtwork),
        );
        final backdrop = find.descendant(
          of: hero,
          matching: find.byType(ImageFiltered),
        );
        final progress = find.byKey(
          const ValueKey('video-home-resume-progress'),
        );
        final button = find.widgetWithText(FilledButton, 'Resume');
        expect(backdrop, findsOneWidget);
        expect(find.text('AURALIS'), findsOneWidget);
        expect(find.byTooltip('Watch history'), findsNothing);

        final posterBounds = tester.getRect(poster);
        final titleBounds = tester.getRect(
          find.text(hasPoster ? 'Archive series - S01E01' : source.title),
        );
        expect(posterBounds.width / posterBounds.height, closeTo(2 / 3, .01));
        expect(posterBounds.left, greaterThan(titleBounds.right));
        expect(posterBounds.bottom, closeTo(titleBounds.bottom, .01));
        expect(
          tester.getRect(progress).right,
          lessThan(tester.getRect(button).left),
        );
        expect(tester.getRect(button).top, greaterThan(posterBounds.bottom));
        expect(find.text('Resume at 1:00'), findsOneWidget);
        expect(find.text('24:00 total'), findsOneWidget);
        expect(button.hitTestable(), findsOneWidget);

        fullThumbnail.complete(image);
        await tester.pumpAndSettle();
        if (hasPoster) {
          expect(
            tester.widget<MetadataArtwork>(series).url,
            _BrowseMetadata.posterUrl,
          );
          expect(
            (tester.widget<Image>(artwork).image as ResizeImage).imageProvider,
            isA<FileImage>(),
          );
        } else {
          expect(series, findsNothing);
          expect(artwork, findsNothing);
          expect(
            find.descendant(
              of: poster,
              matching: find.byType(VideoEpisodePlaceholder),
            ),
            findsOneWidget,
          );
        }
        expect(telegram.episodeThumbnailRequests, isEmpty);
        expect(tester.getRect(poster), posterBounds);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('Desktop Video Home shares Browse channels in a bounded list', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1920, 1080);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final channels = [
      for (var i = 1; i <= 14; i++)
        MusicChat(channel.id - i, 'Channel ${i.toString().padLeft(2, '0')}'),
    ];
    const empty = MusicChat(-100200, 'Channel 00 without videos');
    const hidden = MusicChat(-100201, 'Channel 00 hidden');
    final td = FakeTd()
      ..onRequest = (request) async {
        final id = request['chat_id'];
        if (request['@type'] != 'searchChatMessages') return null;
        return {
          'messages': [
            if (id != empty.id &&
                request['filter']?['@type'] == 'searchMessagesFilterVideo')
              {...post(30, 'Video from $id.mp4'), 'chat_id': id},
          ],
          'next_from_message_id': 0,
        };
      };
    final directory = Directory.systemTemp.createTempSync('auralis-home-');
    final telegram = TelegramService(directory, MemoryVault(), transport: td);
    final settings = MemorySettings()
      ..reducedMotion = true
      ..defaultInterface = AppInterface.video
      ..selectedChannels = [...channels, empty, hidden];
    settings.hiddenVideoChannelIds.add(hidden.id);
    final recent = VideoSource.telegram(
      Track.fromVideoMessage(post(40, 'Previous video.mp4'), channel.title)!,
    );
    settings.videoPlayback.recordVideo(recent);
    settings.videoPlayback.remember(
      recent.id,
      const Duration(seconds: 25),
      recent.duration,
    );
    final player = PlayerController(
      FakeAudio(),
      TelegramStreamProxy(telegram.request),
      settings,
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await player.shutdown();
      await telegram.shutdown();
      directory.deleteSync(recursive: true);
    });
    await tester.runAsync(() async {
      await telegram.start(
        apiId: 12345,
        apiHash: 'abcdef0123456789abcdef0123456789',
      );
      td.auth('authorizationStateReady');
      await telegram.refreshChats();
    });
    td.events.add({
      '@type': 'updateNewChat',
      'chat': {
        'id': empty.id,
        'title': empty.title,
        'type': {'@type': 'chatTypeSupergroup', 'is_channel': true},
      },
    });
    await tester.pumpWidget(AuralisApp(player: player, telegram: telegram));
    await tester.pumpAndSettle();

    final hero = find.byKey(const ValueKey('video-home-hero'));
    final list = find.byKey(
      const PageStorageKey(('video-home-channel-list', true)),
    );
    final rail = find.byKey(const ValueKey('video-home-channel-rail'));
    final scrollable = find.descendant(
      of: list,
      matching: find.byType(Scrollable),
    );
    Finder card(MusicChat channel) =>
        find.byKey(ValueKey(('home-channel', channel.id)));
    expect(tester.getRect(rail).bottom, tester.getRect(hero).bottom);
    expect(tester.getRect(rail).top, tester.getRect(hero).top);
    expect(card(channels.first).hitTestable(), findsOneWidget);
    expect(card(hidden), findsNothing);
    expect(card(empty), findsNothing);
    expect(card(channels.last).hitTestable(), findsNothing);
    final heroBounds = tester.getRect(hero);
    await tester.scrollUntilVisible(
      card(channels.last),
      225,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    expect(card(channels.last).hitTestable(), findsOneWidget);
    expect(tester.getRect(hero), heroBounds);
    expect(tester.getRect(list).bottom, heroBounds.bottom);

    await tester.tap(find.text('All channels'));
    await tester.pumpAndSettle();
    expect(find.text('14 video channels'), findsOneWidget);
    await tester.tap(find.byTooltip('Search channels'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), channels.first.title);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Home').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('All channels'));
    await tester.pumpAndSettle();
    expect(find.text('14 video channels'), findsOneWidget);

    await tester.tap(find.byTooltip('Home').first);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      card(channels.last),
      225,
      scrollable: scrollable,
    );
    await tester.tap(card(channels.last));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select channel'));
    final selectedVideo = find.byKey(ValueKey('${channels.last.id}:30'));
    await _settleVideoChannel(tester, selectedVideo);
    expect(settings.videoChannelId, channels.last.id);
    expect(selectedVideo, findsOneWidget);

    await tester.tap(find.byTooltip('Home').first);
    await tester.pumpAndSettle();
    td.events.add({
      '@type': 'updateNewMessage',
      'message': {...post(31, 'First video.mp4'), 'chat_id': empty.id},
    });
    await tester.pumpAndSettle();
    tester.state<ScrollableState>(scrollable).position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(card(empty).hitTestable(), findsOneWidget);
    await tester.tap(find.text('All channels'));
    await tester.pumpAndSettle();
    expect(find.text('15 video channels'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Recently opened uses the corresponding AniList season and a neutral fallback',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final metadata = _BrowseMetadata(channel.id);
      final td = FakeTd();
      final telegram = _ThumbnailTelegram(td, Future.value(null))
        ..state = 'authorizationStateReady';
      final settings = MemorySettings()..defaultInterface = AppInterface.video;
      final second = VideoSource.telegram(
        Track.fromVideoMessage(post(70, 'S02E09.mkv'), channel.title)!,
      );
      final unknown = VideoSource.telegram(
        Track.fromVideoMessage(post(71, 'S03E01.mkv'), channel.title)!,
      );
      for (final source in [unknown, second]) {
        settings.videoPlayback.recordVideo(source);
      }
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(telegram.request),
        settings,
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await player.shutdown();
        await telegram.shutdown();
        metadata.close();
      });
      await tester.pumpWidget(
        AuralisApp(
          player: player,
          telegram: telegram,
          channelMetadata: metadata,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Recently opened'), findsOneWidget);
      Finder inCard(VideoSource source, Type type) => find.descendant(
        of: find.byKey(ValueKey(('home-recent', source.id))),
        matching: find.byType(type),
      );
      expect(
        tester.widget<MetadataArtwork>(inCard(second, MetadataArtwork)).url,
        _BrowseMetadata.secondPoster,
      );
      expect(inCard(unknown, MetadataArtwork), findsNothing);
      expect(inCard(unknown, VideoEpisodePlaceholder), findsOneWidget);
      expect(telegram.episodeThumbnailRequests, isEmpty);
    },
  );

  testWidgets('Home, Library and History share the cleaned episode label', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final match = Completer<void>();
    final metadata = _BrowseMetadata(channel.id, waitForMatch: match.future);
    addTearDown(metadata.close);
    final ten = post(70, '[DB] S1E10 [1080p].mkv');
    final two = post(71, 'S01E2-Double Seven (1) [AC52A009].mkv');
    final other = post(72, '[SubsPlease] Bleach - 01 (1080p).mkv');
    final td = FakeTd()
      ..onRequest = (request) async => request['@type'] == 'searchChatMessages'
          ? {
              'messages': [
                if (request['filter']?['@type'] ==
                    'searchMessagesFilterVideo') ...[
                  ten,
                  two,
                  other,
                ],
              ],
              'next_from_message_id': 0,
            }
          : null;
    final telegram = TelegramService(
      Directory('unused'),
      MemoryVault(),
      transport: td,
    )..state = 'authorizationStateReady';
    final source = VideoSource.telegram(
      Track.fromVideoMessage(two, channel.title)!,
    );
    final settings = MemorySettings()
      ..defaultInterface = AppInterface.video
      ..selectedChannels = [channel]
      ..videoChannelId = channel.id;
    settings.videoPlayback
      ..recordVideo(source)
      ..remember(source.id, const Duration(seconds: 20), source.duration);
    final player = PlayerController(
      FakeAudio(),
      TelegramStreamProxy(telegram.request),
      settings,
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await player.shutdown();
      await telegram.shutdown();
    });
    await tester.pumpWidget(
      AuralisApp(player: player, telegram: telegram, channelMetadata: metadata),
    );
    await tester.pumpAndSettle();
    const cleanTitle = 'Archive series - S01E02';
    const unresolvedTitle = 'S01E02';
    expect(find.text(unresolvedTitle), findsOneWidget);
    expect(find.text('Resume at 0:20'), findsOneWidget);

    await tester.tap(find.byTooltip('Library'));
    await tester.pumpAndSettle();
    expect(find.text(unresolvedTitle), findsOneWidget);
    expect(find.text('Bleach - 01'), findsNothing);
    await _pickEdition(tester, 'Other videos');
    expect(find.text('Bleach - 01'), findsOneWidget);
    await _pickEdition(tester, 'Season 1');
    match.complete();
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text(cleanTitle)).dy,
      lessThan(tester.getTopLeft(find.text('Archive series - S01E10')).dy),
    );
    expect(find.text('Bleach - 01'), findsNothing);
    await tester.tap(find.byTooltip('Show History'));
    await tester.pumpAndSettle();
    final row = find.byKey(ValueKey(source.id));
    expect(
      find.descendant(of: row, matching: find.text(cleanTitle)),
      findsOneWidget,
    );
    expect(
      settings.videoPlayback.positions[source.id],
      const Duration(seconds: 20),
    );
    expect(
      settings.videoPlayback.history[source.id]?.source.title,
      source.title,
    );
    await tester.longPress(row);
    await tester.pumpAndSettle();
    expect(find.text(cleanTitle), findsNWidgets(2));
  });

  for (final (name, title, firstTitle, caption, rawTitle, savedTitle) in const [
    (
      'Yamada-kun to 7-nin no Majo',
      ChannelTitle(
        id: '20966',
        provider: 'AniList',
        title: 'Yamada and the Seven Witches',
        format: 'TV',
        episodes: 12,
        cover: 'https://example.test/yamada.png',
      ),
      'Yamada Kun 01[T4TSA.cc]',
      'Yamada Kun - 01.mkv',
      'Yamada Kun 10[T4TSA.cc]',
      'Yamada Kun 10[T4TSA cc]',
    ),
    (
      'The Irregular at Magic High School',
      ChannelTitle(
        id: '20458',
        provider: 'AniList',
        title: 'The Irregular at Magic High School',
        format: 'TV',
        episodes: 26,
        cover: 'https://example.test/mahouka.png',
      ),
      '[Judas] Mahouka S1 - 01',
      '[Judas] Mahouka S1 - 01.mkv',
      '[Judas] Mahouka S1 - 10',
      '[Judas] Mahouka S1 - 10',
    ),
  ]) {
    testWidgets(
      '${title.title} episodes and the channel chip reuse the cached AniList poster',
      (tester) async {
        final phone = defaultTargetPlatform == TargetPlatform.android;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = phone
            ? const Size(410, 920)
            : const Size(1100, 1000);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        final selected = MusicChat(-100123, name);
        final poster = title.cover;
        final metadata = _BrowseMetadata(selected.id, savedTitle: title);
        final tenth = post(91, '$rawTitle.mkv', document: true);
        final first = post(92, '$firstTitle.mkv', document: true);
        for (final message in [first, tenth]) {
          final content = message['content'] as Json;
          (content['document'] as Json)['mime_type'] =
              'application/octet-stream';
        }
        (first['content'] as Json)['caption'] = {'text': caption};
        final td = FakeTd()
          ..onRequest = (request) async =>
              request['@type'] == 'searchChatMessages'
              ? {
                  'messages': [
                    if (request['filter']?['@type'] ==
                        'searchMessagesFilterDocument') ...[
                      tenth,
                      first,
                    ],
                  ],
                  'next_from_message_id': 0,
                }
              : null;
        final telegram = _ThumbnailTelegram(td, Future.value(null))
          ..state = 'authorizationStateReady';
        final saved = VideoSource.restore({
          'message': '${selected.id}:91',
          'title': savedTitle,
          'channel': name,
        })!;
        final watched = VideoSource.telegram(
          Track.fromVideoMessage(first, name)!,
        );
        final settings = MemorySettings()
          ..defaultInterface = AppInterface.video
          ..selectedChannels = [selected]
          ..videoChannelId = selected.id;
        settings.videoPlayback
          ..setWatched(watched, true)
          ..recordVideo(saved)
          ..remember(
            saved.id,
            const Duration(seconds: 20),
            const Duration(seconds: 90),
          );
        final player = PlayerController(
          FakeAudio(),
          TelegramStreamProxy(telegram.request),
          settings,
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox());
          await player.shutdown();
          await telegram.shutdown();
          metadata.close();
        });
        await tester.pumpWidget(
          AuralisApp(
            player: player,
            telegram: telegram,
            channelMetadata: metadata,
          ),
        );
        await tester.pumpAndSettle();
        void expectPoster(Finder card) {
          final art = find.descendant(
            of: card,
            matching: find.byWidgetPredicate(
              (widget) => widget is MetadataArtwork && widget.url == poster,
            ),
          );
          expect(
            find.descendant(of: art, matching: find.byType(Image)),
            findsWidgets,
          );
        }

        void expectEpisode(Finder card, String episode) {
          expect(
            find.descendant(of: card, matching: find.text('$name - $episode')),
            findsOneWidget,
          );
          expectPoster(card);
        }

        expectEpisode(find.byKey(const ValueKey('video-home-hero')), 'S01E10');
        final channelLabel = find.text(name);
        expect(channelLabel, findsOneWidget);
        expectPoster(
          find.ancestor(of: channelLabel, matching: find.byType(InkWell)).first,
        );
        await tester.tap(find.byTooltip('Library'));
        await tester.pumpAndSettle();
        expect(find.text(title.title), findsOneWidget);
        final firstRow = find.byKey(ValueKey('${selected.id}:92'));
        final tenthRow = find.byKey(ValueKey('${selected.id}:91'));
        await tester.ensureVisible(tenthRow);
        await tester.pumpAndSettle();
        expectEpisode(firstRow, 'S01E01');
        expectEpisode(tenthRow, 'S01E10');
        expect(
          find.descendant(
            of: firstRow,
            matching: find.textContaining('Watched'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.byTooltip('Video actions for $name - S01E01'));
        await tester.pumpAndSettle();
        expectEpisode(find.byType(Dialog), 'S01E01');
        await tester.tap(find.byTooltip('Close actions'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Show History'));
        await tester.pumpAndSettle();
        expectEpisode(find.byKey(ValueKey(saved.id)), 'S01E10');
        expect(
          settings.videoPlayback.history[saved.id]?.source.title,
          savedTitle,
        );
        expect(
          settings.videoPlayback.positions[saved.id],
          const Duration(seconds: 20),
        );
        expect(telegram.episodeThumbnailRequests, isEmpty);
      },
      variant: TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.windows,
      }),
    );
  }

  testWidgets(
    'Video Library switches edition details, rows, artwork and Start queue',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 1000);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      const first = ChannelTitle(
        id: '20458',
        provider: 'AniList',
        title: 'The Irregular at Magic High School',
        format: 'TV',
        episodes: 26,
        description: 'First season synopsis.',
        cover: 'https://example.test/season-one.png',
      );
      const second = ChannelTitle(
        id: '2',
        provider: 'AniList',
        title: 'Visitor Arc',
        format: 'TV',
        description: 'Second season synopsis.',
        cover: 'https://example.test/season-two.png',
        banner: 'https://example.test/season-two-banner.png',
      );
      const movie = ChannelTitle(
        id: '3',
        provider: 'AniList',
        title: 'The Girl Who Summons the Stars',
        aliases: ['Mahouka Koukou no Rettousei: Hoshi wo Yobu Shoujo'],
        format: 'MOVIE',
        minutes: 96,
        description: 'Film synopsis.',
        cover: 'https://example.test/movie.png',
      );
      const special = ChannelTitle(
        id: '4',
        provider: 'AniList',
        title: 'Reminiscence Arc',
        aliases: ['Mahouka Koukou no Rettousei: Tsuioku-hen'],
        format: 'SPECIAL',
        description: 'Special synopsis.',
      );
      final metadata = _BrowseMetadata(
        channel.id,
        savedTitle: first,
        editions: const {
          '20458': AnimeEditions(
            hasPrequel: false,
            related: [second],
            sequels: ['2'],
          ),
          '2': AnimeEditions(hasPrequel: true, related: [movie, special]),
        },
      );
      final td = FakeTd()
        ..onRequest = (request) async =>
            request['@type'] == 'searchChatMessages'
            ? {
                'messages': [
                  if (request['filter']?['@type'] ==
                      'searchMessagesFilterVideo') ...[
                    post(31, 'Mahouka S01E01.mp4'),
                    post(32, 'Mahouka S02E01.mp4'),
                    post(33, 'Mahouka S02E02.mp4'),
                    post(35, 'Behind the scenes 1080p Dual Audio BDR.mp4'),
                  ],
                  if (request['filter']?['@type'] ==
                      'searchMessagesFilterDocument') ...[
                    post(
                      34,
                      'Mahouka.Koukou.no.Rettousei-Hoshi.wo.Yobu.Shoujo.Movie1080p BDRip.10.bits.DD.x265-EMBER.mkv',
                      document: true,
                    ),
                    post(
                      36,
                      'Mahouka.Koukou.no.Rettousei-Tsuioku-hen.1080p.Dual.Audio.BDRip.10.bits.DD.x265-EMBER.mkv',
                      document: true,
                    ),
                  ],
                ],
                'next_from_message_id': 0,
              }
            : null;
      final root = Directory.systemTemp.createTempSync('auralis-edition-test-');
      addTearDown(() => root.delete(recursive: true));
      final telegram = _ThumbnailTelegram(td, Future.value(null), root: root)
        ..state = 'authorizationStateReady';
      final settings = MemorySettings()
        ..reducedMotion = true
        ..defaultInterface = AppInterface.video
        ..selectedChannels = [MusicChat(channel.id, first.title)]
        ..videoChannelId = channel.id;
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(telegram.request),
        settings,
      );
      addTearDown(metadata.close);
      final playbackFinder = find.byType(VideoPlayback);
      try {
        await tester.pumpWidget(
          AuralisApp(
            player: player,
            telegram: telegram,
            channelMetadata: metadata,
            createVideoController: createFakeVideoController,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Library'));
        await tester.pumpAndSettle();

        Finder row(int id) => find.byKey(ValueKey('${channel.id}:$id'));
        expect(
          find.descendant(
            of: _editionSelector,
            matching: find.text('Season 1'),
          ),
          findsOneWidget,
        );
        expect(find.text(first.description), findsOneWidget);
        expect(row(31), findsOneWidget);
        expect(row(32), findsNothing);
        expect(row(35), findsNothing);
        await _pickEdition(tester, 'Season 2');
        expect(find.text(second.description), findsOneWidget);
        expect(find.text(first.description), findsNothing);
        expect(row(31), findsNothing);
        expect(row(32), findsOneWidget);
        expect(row(33), findsOneWidget);
        expect(row(34), findsNothing);
        expect(
          find.descendant(
            of: row(32),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is MetadataArtwork && widget.url == second.cover,
            ),
          ),
          findsOneWidget,
        );

        await _pickEdition(tester, 'Movie');
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('channel-metadata-title')),
              )
              .data,
          movie.title,
        );
        expect(find.text(movie.description), findsOneWidget);
        expect(find.text('96 min'), findsOneWidget);
        expect(row(34), findsOneWidget);
        expect(row(32), findsNothing);
        await _pickEdition(tester, 'Special');
        expect(find.text(special.description), findsOneWidget);
        expect(row(36), findsOneWidget);
        expect(row(34), findsNothing);
        await _pickEdition(tester, 'Other videos');
        expect(row(35), findsOneWidget);
        expect(row(34), findsNothing);
        expect(
          find.descendant(
            of: row(35),
            matching: find.text('Behind the scenes'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: row(35),
            matching: find.byType(VideoEpisodePlaceholder),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('channel-metadata-poster')),
            matching: find.byType(VideoEpisodePlaceholder),
          ),
          findsOneWidget,
        );
        await _pickEdition(tester, 'Season 1');
        expect(row(31), findsOneWidget);
        expect(find.text(first.description), findsOneWidget);

        await _pickEdition(tester, 'Season 2');
        await tester.tap(find.byKey(const ValueKey('channel-metadata-play')));
        await tester.pump();
        await tester.pump();
        final playback = tester.widget<VideoPlayback>(playbackFinder);
        expect(playback.createController, same(createFakeVideoController));
        expect(playback.sources.map((source) => source.telegram?.id), [
          '${channel.id}:32',
          '${channel.id}:33',
        ]);
        expect(playback.proxy.hasActiveSource, isTrue);
        expect(tester.takeException(), isNull);
      } finally {
        final playback = tester
            .widgetList<VideoPlayback>(playbackFinder)
            .singleOrNull;
        final closed = playback?.proxy.errors.drain<void>();
        await tester.pumpWidget(const SizedBox.shrink());
        // Drain while the widget test clock is still alive, including when an
        // assertion fails. Player shutdown can depend on the in-flight release.
        try {
          if (closed != null) await drainVideoWork(tester, closed);
        } finally {
          try {
            await drainVideoWork(tester, player.shutdown());
          } finally {
            await drainVideoWork(tester, telegram.shutdown());
          }
        }
      }
    },
  );

  testWidgets(
    'Video Library uses the season poster even when file thumbnails are available',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1600, 900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final metadata = _BrowseMetadata(channel.id, withBanner: true);
      addTearDown(metadata.close);
      final fullThumbnail = Completer<Uint8List?>();
      final fullImage = File('test/fixtures/cover.png').readAsBytesSync();
      final mini = base64Encode(
        File('test/fixtures/theme-orange.png').readAsBytesSync(),
      );
      Json episode(int id, {int? thumbnail}) {
        final message = post(id, 'Episode $id.mp4');
        final video = message['content']['video'] as Json;
        video['minithumbnail'] = {'data': mini};
        if (thumbnail != null) {
          video['thumbnail'] = {
            'file': {'id': thumbnail},
          };
        }
        return message;
      }

      final watched = episode(1);
      final td = FakeTd()
        ..onRequest = (request) async => switch (request['@type']) {
          'searchChatMessages' => {
            'messages': [
              if (request['filter']?['@type'] ==
                  'searchMessagesFilterVideo') ...[
                watched,
                episode(2, thumbnail: 92),
                episode(3, thumbnail: 93),
              ],
            ],
            'next_from_message_id': 0,
          },
          _ => null,
        };
      final telegram = _ThumbnailTelegram(td, fullThumbnail.future)
        ..state = 'authorizationStateReady';
      final settings = MemorySettings()
        ..defaultInterface = AppInterface.video
        ..selectedChannels = [channel]
        ..videoChannelId = channel.id;
      settings.videoPlayback.setWatched(
        VideoSource.telegram(Track.fromVideoMessage(watched, channel.title)!),
        true,
      );
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(telegram.request),
        settings,
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await player.shutdown();
        await telegram.shutdown();
      });

      await tester.pumpWidget(
        AuralisApp(
          player: player,
          telegram: telegram,
          channelMetadata: metadata,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.video_library_rounded));
      await tester.pumpAndSettle();
      final banner = find.byKey(
        const ValueKey('channel-metadata-desktop-banner'),
      );
      final description = find.byKey(
        const ValueKey('channel-metadata-description'),
      );
      expect(banner, findsOneWidget);
      expect(tester.getRect(description).width, lessThanOrEqualTo(620));
      expect(
        tester.getRect(description).center.dx,
        lessThan(tester.getRect(banner).center.dx),
      );
      final episodes = [
        for (final id in [1, 2, 3])
          tester.getTopLeft(find.byKey(ValueKey('${channel.id}:$id'))),
      ];
      expect(episodes.map((point) => point.dy).toSet(), hasLength(2));
      expect(episodes.map((point) => point.dx).toSet(), hasLength(2));
      Finder insideEpisode(int id, Finder matching) => find.descendant(
        of: find.byKey(ValueKey('${channel.id}:$id')),
        matching: matching,
      );
      for (final id in [1, 2, 3]) {
        final poster = insideEpisode(id, find.byType(MetadataArtwork));
        expect(
          tester.widget<MetadataArtwork>(poster).url,
          _BrowseMetadata.posterUrl,
        );
        expect(tester.widget<MetadataArtwork>(poster).decodeSize, 128);
      }
      expect(insideEpisode(1, find.byType(ColorFiltered)), findsOneWidget);
      expect(insideEpisode(2, find.byType(ColorFiltered)), findsNothing);
      fullThumbnail.complete(fullImage);
      await tester.pumpAndSettle();
      expect(insideEpisode(3, find.byType(MetadataArtwork)), findsOneWidget);
      final artwork = tester.widget<Image>(
        insideEpisode(3, find.byType(Image)),
      );
      final decode = artwork.image as ResizeImage;
      expect(decode.width, 128);
      expect(decode.height, 128);
      expect(decode.policy, ResizeImagePolicy.fit);
      expect(decode.imageProvider, isA<FileImage>());
      expect(telegram.episodeThumbnailRequests, isEmpty);
    },
  );

  testWidgets(
    'filter Browse by Telegram chat folders, switch channels and sort videos',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      const archive = MusicChat(-100456, 'Series archive');
      final metadata = _BrowseMetadata(archive.id);
      addTearDown(metadata.close);
      final td = FakeTd();
      const movies = {'@type': 'chatListFolder', 'chat_folder_id': 7};
      const series = {'@type': 'chatListFolder', 'chat_folder_id': 8};
      Json folder(int id, String name) => {
        'id': id,
        'name': {
          'text': {'text': name},
        },
      };
      void publishChannel(MusicChat chat, List<Json> lists) => td.events.add({
        '@type': 'updateNewChat',
        'chat': {
          'id': chat.id,
          'title': chat.title,
          'type': {'@type': 'chatTypeSupergroup', 'is_channel': true},
          'chat_lists': lists,
        },
      });
      var seriesPages = 0;
      td.onRequest = (request) async {
        if (request['@type'] == 'loadChats' &&
            request['chat_list']['@type'] == 'chatListFolder') {
          if (request['chat_list']['chat_folder_id'] == 8) {
            seriesPages++;
            if (seriesPages == 2) publishChannel(archive, [series]);
            if (seriesPages <= 2) return {'@type': 'ok'};
          }
          throw TdException(404, 'No more chats');
        }
        if (request['@type'] == 'getChatMessageCount') {
          return {'count': 4};
        }
        if (request['@type'] != 'searchChatMessages') return null;
        return {
          'messages': request['filter']?['@type'] == 'searchMessagesFilterVideo'
              ? [
                  if (request['chat_id'] == archive.id)
                    {
                      ...post(55, 'S02E09 - Archive episode.mp4'),
                      'chat_id': archive.id,
                    }
                  else ...[
                    post(40, 'Zebra.mp4'),
                    post(30, 'Alpha.mp4'),
                  ],
                ]
              : [],
          'next_from_message_id': 0,
        };
      };
      final directory = Directory.systemTemp.createTempSync('auralis-folders-');
      final telegram = TelegramService(directory, MemoryVault(), transport: td);
      final settings = MemorySettings()
        ..defaultInterface = AppInterface.video
        ..librarySort = LibrarySort.oldest
        ..selectedChannels = [channel, archive]
        ..videoChannelId = channel.id;
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(telegram.request),
        settings,
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await player.shutdown();
        await telegram.shutdown();
        directory.deleteSync(recursive: true);
      });
      await tester.runAsync(() async {
        await telegram.start(
          apiId: 12345,
          apiHash: 'abcdef0123456789abcdef0123456789',
        );
        td.auth('authorizationStateReady');
        await telegram.refreshChats();
      });
      expect(telegram.error, isNull);
      await tester.pumpWidget(
        AuralisApp(
          player: player,
          telegram: telegram,
          channelMetadata: metadata,
        ),
      );
      await tester.pumpAndSettle();
      final navigation = find.byKey(const ValueKey('video-navigation'));
      final alpha = find.text('Alpha'), zebra = find.text('Zebra');
      Future<void> openTab(IconData icon) async {
        await tester.tap(
          find.descendant(of: navigation, matching: find.byIcon(icon)),
        );
        if (icon == Icons.video_library_rounded) {
          await _settleVideoChannel(tester, alpha);
        } else {
          await tester.pumpAndSettle();
        }
      }

      await openTab(Icons.video_library_rounded);
      await tester.tap(find.byTooltip('Video actions for Alpha'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('media-item-sheet')), findsOneWidget);
      expect(find.text('Mark as watched'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('media-action-watched')));
      await tester.pumpAndSettle();
      final alphaSource = VideoSource.telegram(
        Track(
          id: '${channel.id}:30',
          title: 'Alpha',
          artist: '',
          source: channel.title,
        ),
      );
      expect(settings.videoPlayback.isWatched(alphaSource), isTrue);
      await tester.tap(find.byTooltip('Video actions for Alpha'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mark as unwatched'));
      await tester.pumpAndSettle();
      expect(settings.videoPlayback.isWatched(alphaSource), isFalse);
      expect(settings.librarySort, LibrarySort.oldest);
      expect(settings.videoPlayback.librarySort, LibrarySort.title);
      expect(
        tester.getTopLeft(alpha).dy,
        lessThan(tester.getTopLeft(zebra).dy),
      );
      final thumbnail = find.descendant(
        of: find.byKey(ValueKey('${channel.id}:30')),
        matching: find.byType(ClipRRect),
      );
      expect(thumbnail, findsOneWidget);
      final dimensions = tester.getSize(thumbnail);
      expect(dimensions.width, dimensions.height);

      expect(find.byTooltip('Sort Library'), findsNothing);
      expect(find.byKey(const ValueKey('video-library-search')), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(find.byTooltip('Clear search'), findsNothing);
      expect(find.byTooltip('Shuffle collection'), findsNothing);
      expect(alpha, findsOneWidget);
      expect(zebra, findsOneWidget);

      await openTab(Icons.explore_outlined);
      Finder channelRow(MusicChat chat) => find.byKey(ValueKey(chat.id));
      Finder countIn(MusicChat chat, String label) =>
          find.descendant(of: channelRow(chat), matching: find.text(label));
      expect(find.text('Browse channels'), findsOneWidget);
      expect(find.byTooltip('Show list'), findsNothing);
      expect(find.byTooltip('Show grid'), findsNothing);
      final grid = find.byType(GridView);
      expect(grid, findsOneWidget);
      final layout =
          tester.widget<GridView>(grid).gridDelegate
              as SliverGridDelegateWithFixedCrossAxisCount;
      expect(layout.crossAxisCount, 3);
      final poster = tester.getSize(channelRow(archive));
      expect(poster.width / poster.height, closeTo(2 / 3, .01));
      final artwork = find.descendant(
        of: channelRow(archive),
        matching: find.byType(MetadataArtwork),
      );
      expect(
        tester.widget<MetadataArtwork>(artwork).url,
        _BrowseMetadata.posterUrl,
      );
      expect(metadata.lookups, isNot(contains(archive.id)));
      expect(
        tester.getTopLeft(channelRow(channel)).dy,
        tester.getTopLeft(channelRow(archive)).dy,
      );
      expect(countIn(channel, '2 videos'), findsOneWidget);
      expect(countIn(archive, '≈ 4 videos'), findsOneWidget);
      expect(find.byType(ChoiceChip), findsNothing);
      publishChannel(channel, [movies]);
      td.events.add({
        '@type': 'updateChatFolders',
        'chat_folders': [folder(8, 'Series'), folder(7, 'Movies')],
      });
      await tester.pumpAndSettle();
      final seriesChip = find.widgetWithText(ChoiceChip, 'Series');
      final moviesChip = find.widgetWithText(ChoiceChip, 'Movies');
      expect(
        tester.getTopLeft(seriesChip).dx,
        lessThan(tester.getTopLeft(moviesChip).dx),
      );
      expect(find.widgetWithText(ChoiceChip, 'All channels'), findsNothing);
      expect(find.widgetWithText(ChoiceChip, 'Recently opened'), findsNothing);
      await tester.tap(moviesChip);
      await tester.pumpAndSettle();
      expect(channelRow(channel), findsOneWidget);
      expect(channelRow(archive), findsNothing);
      expect(find.text('1 video channel'), findsOneWidget);
      await tester.tap(moviesChip);
      await tester.pumpAndSettle();
      expect(channelRow(channel), findsOneWidget);
      expect(channelRow(archive), findsOneWidget);
      expect(find.text('2 video channels'), findsOneWidget);
      await tester.tap(seriesChip);
      await tester.pumpAndSettle();
      expect(seriesPages, 3);
      expect(channelRow(channel), findsNothing);
      expect(channelRow(archive), findsOneWidget);
      td.events.add({
        '@type': 'updateChatRemovedFromList',
        'chat_id': archive.id,
        'chat_list': series,
      });
      await tester.pumpAndSettle();
      expect(channelRow(archive), findsNothing);
      expect(find.text('No channels in this folder'), findsOneWidget);
      td.events.add({
        '@type': 'updateChatAddedToList',
        'chat_id': archive.id,
        'chat_list': series,
      });
      await tester.pumpAndSettle();
      expect(channelRow(archive), findsOneWidget);
      final searchesBefore = td.requests.length;
      final searchField = find.widgetWithText(TextField, 'Search channels');
      await tester.tap(find.byTooltip('Search channels'));
      await tester.pumpAndSettle();
      await tester.enterText(searchField, 'CINE');
      await tester.pumpAndSettle();
      expect(channelRow(channel), findsNothing);
      expect(find.text('No matching channels in this folder'), findsOneWidget);
      await tester.enterText(searchField, 'ARCHI');
      await tester.pumpAndSettle();
      expect(find.text('Matching channels'), findsOneWidget);
      expect(grid, findsOneWidget);
      expect(find.byTooltip('Show list'), findsNothing);
      expect(td.requests, hasLength(searchesBefore));
      expect(find.text(channel.title), findsNothing);
      int chatRefreshes() => td.requests
          .where((request) => request['@type'] == 'loadChats')
          .length;
      final refreshesBefore = chatRefreshes();
      await tester.drag(find.text(archive.title), const Offset(0, 320));
      await pumpUntil(
        tester,
        () =>
            chatRefreshes() > refreshesBefore &&
            find.byType(RefreshProgressIndicator).evaluate().isEmpty,
        reason: 'The Browse refresh did not finish saving the Library.',
      );
      await tester.pumpAndSettle();
      expect(chatRefreshes(), greaterThan(refreshesBefore));
      expect(
        find.descendant(
          of: channelRow(archive),
          matching: find.byIcon(Icons.chevron_right_rounded),
        ),
        findsNothing,
      );
      await tester.tap(find.text(archive.title));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Select channel'));
      await _settleVideoChannel(tester, find.text('Archive series - S02E09'));
      expect(tester.widget<AppNavigation>(navigation).selected, 1);
      expect(find.text('Archive series - S02E09'), findsOneWidget);
      final episodeArtwork = find.descendant(
        of: find.byKey(ValueKey('${archive.id}:55')),
        matching: find.byType(MetadataArtwork),
      );
      expect(
        tester.widget<MetadataArtwork>(episodeArtwork).url,
        _BrowseMetadata.secondPoster,
      );
      expect(alpha, findsNothing);
      expect(settings.videoChannelId, archive.id);

      await tester.tap(find.byTooltip('Back to channels'));
      await tester.pumpAndSettle();
      expect(grid, findsOneWidget);
      expect(countIn(archive, '1 video'), findsOneWidget);
      expect(
        find.descendant(
          of: channelRow(archive),
          matching: find.byIcon(Icons.check_circle_rounded),
        ),
        findsOneWidget,
      );
      expect(tester.widget<TextField>(searchField).controller!.text, 'ARCHI');
      td.events.add({
        '@type': 'updateChatFolders',
        'chat_folders': [folder(7, 'Movies')],
      });
      await tester.pumpAndSettle();
      expect(seriesChip, findsNothing);
      await tester.enterText(searchField, 'cine');
      await tester.pumpAndSettle();
      expect(find.text(archive.title), findsNothing);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Select channel'));
      await _settleVideoChannel(tester, alpha);
      expect(settings.videoChannelId, channel.id);
      expect(find.text('Archive series - S02E09'), findsNothing);
      expect(episodeArtwork, findsNothing);
      await tester.tap(find.byTooltip('Sort Library'));
      await tester.pumpAndSettle();
      final dialog = find.byType(Dialog);
      final theme = Theme.of(tester.element(dialog));
      final material = find.descendant(
        of: dialog,
        matching: find.byWidgetPredicate(
          (widget) => widget is Material && widget.type == MaterialType.card,
        ),
      );
      expect(
        tester.widget<Material>(material.first).color,
        theme.colorScheme.surfaceContainerHigh,
      );
      expect(
        tester.widget<Material>(material.first).shape,
        theme.dialogTheme.shape,
      );
      expect(
        tester
            .widget<ListTile>(find.widgetWithText(ListTile, 'Title (A–Z)'))
            .selected,
        isTrue,
      );
      await tester.tap(find.widgetWithText(ListTile, 'Newest first'));
      await tester.pumpAndSettle();
      expect(settings.videoPlayback.librarySort, LibrarySort.newest);
      expect(
        settings.librarySort,
        LibrarySort.oldest,
        reason: 'Video sorting must not change Music sorting',
      );
      expect(
        tester.getTopLeft(zebra).dy,
        lessThan(tester.getTopLeft(alpha).dy),
      );

      await openTab(Icons.video_library_rounded);
      expect(find.text('Archive series - S02E09'), findsNothing);
      expect(episodeArtwork, findsNothing);
      expect(find.text('Alpha'), findsOneWidget);
      expect(find.byTooltip('Sort Library'), findsNothing);
      expect(
        tester.getTopLeft(zebra).dy,
        lessThan(tester.getTopLeft(alpha).dy),
      );
      expect(tester.takeException(), isNull);
    },
  );

  test('deleted Video channels are remembered on this device', () async {
    final directory = await Directory.systemTemp.createTemp('video-browse-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/settings.json');
    final settings = AppSettings(file);
    await settings.save();
    final loaded = AppSettings(file);
    await loaded.load();
    expect(loaded.hiddenVideoChannelIds, isEmpty);
    loaded.hiddenVideoChannelIds.add(channel.id);
    await loaded.save();
    final restored = AppSettings(file);
    await restored.load();
    expect(restored.hiddenVideoChannelIds, {channel.id});
  });

  testWidgets('Browse can delete channels from the poster grid', (
    tester,
  ) async {
    const other = MusicChat(-100456, 'Second channel');
    final td = FakeTd()
      ..onRequest = (request) async => request['@type'] == 'searchChatMessages'
          ? {
              'messages': [
                if (request['filter']?['@type'] == 'searchMessagesFilterVideo')
                  {...post(30, 'Episode.mp4'), 'chat_id': request['chat_id']},
              ],
              'next_from_message_id': 0,
            }
          : null;
    final telegram = TelegramService(
      Directory('unused'),
      MemoryVault(),
      transport: td,
    )..state = 'authorizationStateReady';
    final settings = MemorySettings()
      ..defaultInterface = AppInterface.video
      ..selectedChannels = [channel, other]
      ..videoChannelId = channel.id;
    final player = PlayerController(
      FakeAudio(),
      TelegramStreamProxy(telegram.request),
      settings,
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await player.shutdown();
      await telegram.shutdown();
    });
    await tester.pumpWidget(AuralisApp(player: player, telegram: telegram));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('video-navigation')),
        matching: find.byIcon(Icons.explore_outlined),
      ),
    );
    await tester.pumpAndSettle();

    final first = find.byKey(ValueKey(channel.id));
    final second = find.byKey(ValueKey(other.id));
    Future<void> hold(Finder tile) async {
      await tester.longPress(tile);
      await tester.pumpAndSettle();
      expect(find.text('Delete channel?'), findsOneWidget);
    }

    await hold(first);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(first, findsOneWidget);
    expect(settings.videoChannelId, channel.id);
    await hold(first);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(first, findsNothing);
    expect(second, findsOneWidget);
    expect(settings.videoChannelId, isNull);

    expect(find.byType(GridView), findsOneWidget);
    await hold(second);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(second, findsNothing);
    expect(settings.selectedChannels, [channel, other]);
    expect(settings.hiddenVideoChannelIds, {channel.id, other.id});
    expect(find.text('No Telegram channels available'), findsOneWidget);
  });

  testWidgets(
    'Video Library has no search while Browse channel search stays available with the keyboard',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 568);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetViewInsets);
      final td = FakeTd();
      td.onRequest = (request) async => request['@type'] == 'searchChatMessages'
          ? {
              'messages':
                  request['filter']?['@type'] == 'searchMessagesFilterVideo'
                  ? [post(30, 'Alpha.mp4'), post(40, 'Zebra.mp4')]
                  : [],
              'next_from_message_id': 0,
            }
          : null;
      final telegram = TelegramService(
        Directory('unused'),
        MemoryVault(),
        transport: td,
      )..state = 'authorizationStateReady';
      final settings = MemorySettings()
        ..defaultInterface = AppInterface.video
        ..selectedChannels = [channel]
        ..videoChannelId = channel.id;
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(telegram.request),
        settings,
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await player.shutdown();
        await telegram.shutdown();
      });
      await tester.pumpWidget(AuralisApp(player: player, telegram: telegram));
      await tester.pumpAndSettle();
      final navigation = find.byKey(const ValueKey('video-navigation'));
      Future<void> openTab(IconData icon) async {
        await tester.tap(
          find.descendant(of: navigation, matching: find.byIcon(icon)),
        );
        await tester.pumpAndSettle();
      }

      await openTab(Icons.video_library_rounded);
      final indicator = find.byKey(const ValueKey('video-library-indicator'));
      expect(find.byKey(const ValueKey('video-library-search')), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(find.byKey(ValueKey('${channel.id}:30')), findsOneWidget);
      expect(find.text('Zebra'), findsOneWidget);
      await openTab(Icons.explore_outlined);
      final channelSearch = find.widgetWithText(TextField, 'Search channels');
      expect(channelSearch, findsNothing);
      await tester.tap(find.byTooltip('Search channels'));
      await tester.pumpAndSettle();
      await tester.enterText(channelSearch, 'Cinema');
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(channelSearch).controller!.text,
        'Cinema',
      );
      expect(tester.takeException(), isNull);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      await openTab(Icons.video_library_rounded);
      expect(indicator, findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.byKey(ValueKey('${channel.id}:30')), findsOneWidget);
      expect(find.text('Zebra'), findsOneWidget);
      await openTab(Icons.explore_outlined);
      expect(
        tester.widget<TextField>(channelSearch).controller!.text,
        'Cinema',
      );
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
    }),
  );

  for (final size in [
    const Size(320, 568),
    const Size(844, 390),
    const Size(1280, 800),
    const Size(1920, 1080),
  ]) {
    testWidgets('Video Home, Browse and Library fit $size with large text', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      tester.view.padding = const FakeViewPadding(top: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 24);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final td = FakeTd();
      td.onRequest = (request) async => request['@type'] == 'searchChatMessages'
          ? {
              'messages':
                  request['filter']?['@type'] == 'searchMessagesFilterVideo'
                  ? [post(30, 'Trailer.mp4')]
                  : [],
              'next_from_message_id': 0,
            }
          : null;
      final telegram = TelegramService(
        Directory('unused'),
        MemoryVault(),
        transport: td,
      )..state = 'authorizationStateReady';
      final settings = MemorySettings()
        ..defaultInterface = AppInterface.video
        ..selectedChannels = [
          channel,
          for (var i = 0; i < 18; i++)
            MusicChat(i + 1000, 'Long Telegram channel title number ${i + 1}'),
        ]
        ..videoChannelId = channel.id;
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(telegram.request),
        settings,
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await player.shutdown();
        await telegram.shutdown();
      });
      await tester.pumpWidget(AuralisApp(player: player, telegram: telegram));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final desktop = size.width >= 900;
      final sidebar = desktop
          ? tester.getSize(find.byType(AppSidebar)).width
          : 0;
      final extra = (size.width - sidebar - 1480).clamp(0.0, double.infinity);
      final rightEdge = size.width - extra / 2 - (size.width < 1180 ? 16 : 26);
      final hero = find.byKey(const ValueKey('video-home-hero'));
      expect(tester.getRect(hero).right, rightEdge);
      expect(find.text('History'), findsNothing);
      final indicator = find.byKey(const ValueKey('video-library-indicator'));
      expect(indicator, findsNothing);
      if (size.width >= 900) expect(find.byType(AppSidebar), findsOneWidget);
      await tester.tap(find.byIcon(Icons.explore_outlined));
      await tester.pumpAndSettle();
      final searchField = find.widgetWithText(TextField, 'Search channels');
      final searchButton = find.byTooltip('Search channels');
      expect(searchField, findsNothing);
      final header = tester.getRect(find.byType(BrowseChannelsHeader));
      expect(header.right, rightEdge);
      expect(tester.getRect(searchButton).right, closeTo(header.right - 14, 4));
      final grid = find.byType(GridView);
      expect(tester.getRect(grid).right, rightEdge);
      if (size.width == 320) {
        final layout =
            tester.widget<GridView>(grid).gridDelegate
                as SliverGridDelegateWithFixedCrossAxisCount;
        expect(layout.crossAxisCount, 3);
      }
      if (size.width == 1920) {
        final poster = find.byKey(ValueKey(channel.id));
        expect(tester.getSize(poster).width, lessThan(200));
      }
      expect(find.text('Trailer'), findsNothing);
      await tester.tap(searchButton);
      await tester.pumpAndSettle();
      await tester.enterText(searchField, 'number 18');
      await tester.pumpAndSettle();
      final lastChannel = find.text('Long Telegram channel title number 18');
      expect(lastChannel.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(find.byTooltip('Open Telegram link'), findsNothing);
      await tester.tap(find.byIcon(Icons.video_library_rounded).last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Trailer'), findsOneWidget);
      expect(find.byTooltip('Show Library').hitTestable(), findsOneWidget);
      expect(find.byTooltip('Library options'), findsNothing);
      expect(find.byTooltip('Refresh videos'), findsNothing);
      final panel = find.byKey(const ValueKey(('video-library-panel', 0)));
      final panelBounds = tester.getRect(panel);
      expect(panelBounds.right, rightEdge);
      final episode = find.byKey(ValueKey('${channel.id}:30'));
      final episodeCard = find
          .descendant(of: episode, matching: find.byType(Material))
          .first;
      expect(tester.getRect(episodeCard).right, rightEdge - 8);
      final title = find.byKey(const ValueKey('page-title'));
      final tabs = tester.getRect(indicator);
      expect(find.byType(LibraryLayout), findsOneWidget);
      expect(tester.widget<Text>(title).data, 'Library');
      expect(tester.getRect(title).bottom, lessThan(tabs.top));
      expect(tabs.left, greaterThan(tester.getRect(panel).left));
      expect(tester.getRect(panel).top, greaterThan(tabs.bottom));
      if (size.width < 900) {
        final settings = find.byTooltip('Settings');
        expect(settings.hitTestable(), findsOneWidget);
        expect(tester.getRect(settings).bottom, lessThan(tabs.top));
      }
      expect(find.byTooltip('Shuffle collection'), findsNothing);
      expect(find.byKey(const ValueKey('video-library-counts')), findsNothing);
      expect(find.byTooltip('Sort Library'), findsNothing);
      expect(find.byType(PopupMenuItem<int>), findsNothing);
      expect(find.text('1 video · Cinema'), findsNothing);
      await tester.tap(find.byTooltip('Show History'));
      await tester.pumpAndSettle();
      expect(find.text('Video history'), findsOneWidget);
      expect(tester.widget<Text>(title).data, 'History');
      final history = find.byKey(const ValueKey('video-collection-scroll'));
      final historyInset =
          (panelBounds.width - 16 - 1120).clamp(0.0, double.infinity) / 2;
      expect(tester.getRect(history).right, rightEdge - 8 - historyInset);
      expect(tester.takeException(), isNull);
    });
  }
}
