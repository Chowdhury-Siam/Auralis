import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:auralis/channel_metadata.dart';
import 'package:auralis/channel_metadata_view.dart';
import 'package:auralis/library_content.dart';
import 'package:auralis/models.dart';
import 'package:auralis/native/core.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/td_transport.dart' show Json;
import 'package:auralis/telegram/telegram_service.dart';
import 'package:auralis/telegram_video_view.dart';
import 'package:auralis/player.dart';
import 'package:auralis/video_catalogue.dart';
import 'package:auralis/video_library.dart';
import 'package:auralis/video_playback.dart';
import 'package:auralis/video_playback_data.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';
import 'telegram_video_test.dart' show channel, post;
import 'updater_test.dart' show Client;
import 'video_playback_test.dart'
    show createFakeVideoController, createFakeVideoStreamProxy, drainVideoWork;

const _firstSeason = ChannelTitle(
  id: '100101',
  provider: 'AniList',
  title: 'Starlight Academy',
  format: 'TV',
  description: 'First season overview.',
  cover: 'https://example.com/starlight.jpg',
);
const _secondSeason = ChannelTitle(
  id: '100102',
  provider: 'AniList',
  title: 'Night Shift',
  format: 'TV',
  description: 'Second season overview.',
  cover: 'https://example.com/night-shift.jpg',
  banner: 'https://example.com/night-shift-banner.jpg',
);

class _CatalogueMetadata extends ChannelMetadataRepository {
  _CatalogueMetadata([Directory? directory])
    : super(directory ?? Directory('unused'), tmdbVault: MemoryVault());

  final artwork = <String>{};
  final _covers = <String, String>{};
  int catalogueLookups = 0;

  @override
  Future<String?> cachedCatalogueCover(String key) async => _covers[key];

  @override
  Future<void> rememberCatalogueCover(String key, String cover) async {
    _covers[key] = cover;
  }

  @override
  Future<File?> image(String url) async {
    artwork.add(url);
    return null;
  }

  @override
  Future<List<ChannelTitle>> catalogueSearch(
    String query, {
    required MetadataKind kind,
  }) {
    catalogueLookups++;
    return search(query, kind: kind);
  }

  @override
  Future<AnimeEditions?> animeEditions(ChannelTitle title) async =>
      title.key == _firstSeason.key
      ? AnimeEditions(
          hasPrequel: false,
          related: const [_secondSeason],
          sequels: [_secondSeason.id],
        )
      : null;

  @override
  Future<MetadataMatch> identify(int id, String name) async =>
      const MetadataMatch();

  @override
  Future<List<ChannelTitle>> search(
    String name, {
    MetadataKind kind = MetadataKind.any,
  }) async => [
    if (kind == MetadataKind.anime && name == _firstSeason.title) _firstSeason,
    if (kind == MetadataKind.tvAndFilm && name == 'Road to Mars')
      const ChannelTitle(
        id: '100103',
        provider: 'TMDB',
        title: 'Road to Mars',
        format: 'Film',
      ),
    if (name.startsWith('The Expanse'))
      const ChannelTitle(
        id: 'tt3230854',
        provider: 'TMDB',
        title: 'The Expanse',
        format: 'TV series',
        description: 'A series about a solar system in conflict.',
      ),
    if (name.startsWith('Ne Zha') && kind == MetadataKind.anime)
      const ChannelTitle(
        id: '12345',
        provider: 'AniList',
        title: 'Ne Zha 2',
        format: 'MOVIE',
        episodes: 1,
        year: 2025,
        rating: 82,
        cover: 'https://example.com/film-poster.jpg',
        banner: 'https://example.com/film-backdrop.jpg',
        minutes: 155,
        genres: ['Science Fiction'],
      ),
    if (name.startsWith('418'))
      const ChannelTitle(
        id: '418',
        provider: 'TMDB',
        title: 'Picked film',
        format: 'Film',
        cover: 'https://example.com/picked-poster.jpg',
      ),
  ];

  @override
  Future<ChannelTitle> titleDetails(ChannelTitle title) async => title;
}

class _DiskCatalogueMetadata extends _CatalogueMetadata {
  _DiskCatalogueMetadata(super.directory);

  @override
  Future<File> image(String url) async {
    final hash = sha256.convert(utf8.encode(url));
    final file = File('${directory.path}/images/$hash.img');
    await file.parent.create(recursive: true);
    if (!await file.exists()) {
      await File('test/fixtures/cover.png').copy(file.path);
    }
    return file;
  }
}

class _QueuedCatalogueMetadata extends ChannelMetadataRepository {
  _QueuedCatalogueMetadata(super.directory);

  final artwork = Completer<void>();
  int bravoLookups = 0;
  bool savingArtwork = false;

  @override
  Duration get catalogueRetryDelay => const Duration(seconds: 5);

  @override
  Future<MetadataMatch> identify(int id, String name) async =>
      const MetadataMatch();

  @override
  Future<List<ChannelTitle>> catalogueSearch(
    String query, {
    required MetadataKind kind,
  }) async {
    if (kind != MetadataKind.anime) return [];
    if (query == 'Alpha Local') {
      return const [
        ChannelTitle(
          id: '10',
          provider: 'AniList',
          title: 'Alpha Local',
          aliases: ['Alpha Alternate'],
          format: 'TV',
        ),
      ];
    }
    if (query == 'Bravo Local') {
      if (++bravoLookups == 1) throw const HttpException('Temporary outage');
      return const [
        ChannelTitle(
          id: '11',
          provider: 'AniList',
          title: 'Bravo Official',
          aliases: ['Bravo Local'],
          format: 'TV',
        ),
      ];
    }
    return [];
  }

  @override
  Future<void> cacheTitleArtwork(ChannelTitle title) async {
    if (title.id == '10') {
      savingArtwork = true;
      await artwork.future;
    }
  }
}

class _IndirectCatalogueMetadata extends _CatalogueMetadata {
  _IndirectCatalogueMetadata(super.directory);

  static const first = ChannelTitle(
    id: '701',
    provider: 'AniList',
    title: 'Distant Harbor',
    format: 'TV',
    year: 2019,
  );
  static const middle = ChannelTitle(
    id: '702',
    provider: 'AniList',
    title: 'The Open Sea',
    format: 'TV',
    year: 2021,
  );
  static const last = ChannelTitle(
    id: '703',
    provider: 'AniList',
    title: 'The Final Crossing',
    format: 'TV',
    year: 2023,
  );

  int bridgeRequests = 0;

  @override
  Future<List<ChannelTitle>> search(
    String name, {
    MetadataKind kind = MetadataKind.any,
  }) async => [
    if (kind == MetadataKind.anime && name == first.title) first,
    if (kind == MetadataKind.anime && name == last.title) last,
  ];

  @override
  Future<AnimeEditions?> animeEditions(ChannelTitle title) async {
    switch (title.id) {
      case '701':
        return const AnimeEditions(
          hasPrequel: false,
          related: [middle],
          sequels: ['702'],
          relationTypes: {'702': 'SEQUEL'},
        );
      case '702':
        if (++bridgeRequests == 1) return null;
        return const AnimeEditions(
          hasPrequel: true,
          related: [first, last],
          prequels: ['701'],
          sequels: ['703'],
          relationTypes: {'701': 'PREQUEL', '703': 'SEQUEL'},
        );
      default:
        return const AnimeEditions(hasPrequel: true, relationTypes: {});
    }
  }
}

void main() {
  testWidgets(
    'saved Mixed Media shows collections and opens members from SQLite',
    (tester) async {
      if (NativeCore.instance?.supportsCatalogueSaveV2 != true) return;
      final root = Directory.systemTemp.createTempSync('auralis-paged-view');
      addTearDown(() => root.deleteSync(recursive: true));
      final td = FakeTd()
        ..onRequest = (call) async => call['@type'] == 'getChatHistory'
            ? {
                'messages': [post(3000, 'Harbor AA S01E01.mkv')],
              }
            : null;
      final telegram = TelegramService(root, MemoryVault(), transport: td);
      final settings = MemorySettings()
        ..reducedMotion = true
        ..selectedChannels = [channel]
        ..videoChannelId = channel.id;
      final edits = VideoCatalogueEdits(PortableContent(settings), channel.id)
        ..setMode(VideoChannelMode.mixedMedia);
      final tracks = [
        for (var group = 0; group < 40; group++)
          Track.fromVideoMessage(
            post(
              3000 + group,
              'Harbor ${String.fromCharCodes([65 + group ~/ 26, 65 + group % 26])} S01E01.mkv',
            ),
            channel.title,
          )!,
        Track.fromVideoMessage(
          post(3100, 'Zenith Archive S01E01.mkv'),
          channel.title,
        )!,
        Track.fromVideoMessage(
          post(3101, 'Zenith Archive S01E02.mkv'),
          channel.title,
        )!,
      ];
      const label = 'Zenith saved pick';
      edits.rename(catalogueVideo(tracks.last).autoKey, label);
      await tester.runAsync(() async {
        await telegram.start(apiId: 123, apiHash: 'a' * 32);
        telegram.state = 'authorizationStateReady';
        final disk = telegram.libraryIndex!;
        await disk.writeVideo(channel, tracks);
        final engine = VideoCatalogueEngine(channel.id);
        try {
          final wire = edits.workerEdits();
          final rules = videoCatalogueRules(
            wire,
            sources: edits.metadataSources,
            providerRevision: 0,
            providerConfigured: false,
            providersAvailable: false,
          );
          expect(await engine.update(upserts: tracks, edits: wire), isNotNull);
          expect(
            await engine.saveCatalogue(disk.catalogueDatabase, rules),
            isTrue,
          );
        } finally {
          engine.close();
        }
      });
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(telegram.request),
        settings,
      );
      Future<void> waitFor(Finder finder) async {
        final clock = Stopwatch()..start();
        while (finder.evaluate().isEmpty &&
            clock.elapsed < const Duration(seconds: 5)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump(const Duration(milliseconds: 30));
        }
        expect(finder, findsWidgets);
      }

      try {
        await tester.pumpWidget(
          MaterialApp(
            home: TelegramVideoView(telegram: telegram, music: player),
          ),
        );
        await tester.pump();
        await tester.tap(find.byTooltip('Library'));
        await waitFor(find.text('Harbor AA'));
        await tester.tap(find.byTooltip('Search Library'));
        await tester.pump();
        await tester.enterText(
          find.widgetWithText(TextField, 'Search titles or videos'),
          label,
        );
        await waitFor(find.text(label).hitTestable().last);
        final poster = find.byKey(
          ValueKey(catalogueVideo(tracks.last).autoKey),
        );
        await waitFor(poster);
        await tester.tap(poster);
        await waitFor(find.byKey(ValueKey(tracks.last.id)));
        expect(
          td.requests.where((call) => call['@type'] == 'searchChatMessages'),
          isEmpty,
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await drainVideoWork(tester, player.shutdown());
        await drainVideoWork(tester, telegram.shutdown());
        telegram.dispose();
      }
    },
  );

  testWidgets('follows an unposted AniList season after its lookup recovers', (
    tester,
  ) async {
    final root = Directory.systemTemp.createTempSync(
      'auralis-indirect-franchise',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    final metadata = _IndirectCatalogueMetadata(root);
    final posts = [
      post(1001, 'Distant Harbor S01E01.mkv'),
      post(1002, 'The Final Crossing S01E01.mkv'),
    ];
    final td = FakeTd()
      ..onRequest = (request) async => switch (request['@type']) {
        'searchChatMessages' => {
          'messages': request['filter']?['@type'] == 'searchMessagesFilterVideo'
              ? posts
              : [],
          'next_from_message_id': 0,
        },
        'getChatHistory' => {'messages': []},
        _ => null,
      };
    final telegram = TelegramService(root, MemoryVault(), transport: td)
      ..state = 'authorizationStateReady';
    final settings = MemorySettings()
      ..reducedMotion = true
      ..selectedChannels = [channel]
      ..videoChannelId = channel.id;
    VideoCatalogueEdits(
      PortableContent(settings),
      channel.id,
    ).setMode(VideoChannelMode.mixedMedia);
    final player = PlayerController(
      FakeAudio(),
      TelegramStreamProxy(telegram.request),
      settings,
    );
    final proxy = createFakeVideoStreamProxy();
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: TelegramVideoView(
            telegram: telegram,
            music: player,
            channelMetadata: metadata,
            createStreamProxy: () => proxy,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Library'));
      await tester.pumpAndSettle();
      expect(metadata.bridgeRequests, 1);
      expect(find.text('The Final Crossing'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 2100));
      await tester.pumpAndSettle();
      expect(metadata.bridgeRequests, 2);
      expect(find.text('The Final Crossing'), findsNothing);
      expect(find.text('Distant Harbor'), findsOneWidget);
      expect(find.text('2 episodes'), findsOneWidget);
    } finally {
      final closed = proxy.errors.drain<void>();
      await tester.pumpWidget(const SizedBox.shrink());
      metadata.close();
      await drainVideoWork(tester, closed);
      await drainVideoWork(tester, player.shutdown());
      await drainVideoWork(tester, telegram.shutdown());
      telegram.dispose();
    }
  });

  testWidgets(
    'selects Uncategorized episodes and merges into existing and new collections',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 1000);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final root = Directory.systemTemp.createTempSync(
        'auralis-bulk-collection',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final posts = [
        post(70, 'Starlight Academy S01E01.mkv'),
        post(71, 'S01E02-After the Rain [1080p BDRip].mkv'),
        post(72, 'S01E03-The Visitor.mkv'),
        post(73, 'S02E01-First Flight.mkv'),
        post(74, 'S02E02-The Arrival.mkv'),
      ];
      final transport = FakeTd()
        ..onRequest = (request) async => switch (request['@type']) {
          'searchChatMessages' => {
            'messages':
                request['filter']?['@type'] == 'searchMessagesFilterVideo'
                ? posts
                : [],
            'next_from_message_id': 0,
          },
          'getChatHistory' => {'messages': []},
          _ => null,
        };
      final telegram = TelegramService(
        root,
        MemoryVault(),
        transport: transport,
      )..state = 'authorizationStateReady';
      final settings = MemorySettings()
        ..reducedMotion = true
        ..selectedChannels = [channel]
        ..videoChannelId = channel.id;
      final edits = VideoCatalogueEdits(PortableContent(settings), channel.id)
        ..setMode(VideoChannelMode.mixedMedia);
      final existing = catalogueVideo(
        Track.fromVideoMessage(posts.first, channel.title)!,
      ).autoKey;
      final watch = VideoSource.telegram(
        Track.fromVideoMessage(posts[1], channel.title)!,
      );
      const resume = Duration(seconds: 45);
      settings.videoPlayback.positions[watch.id] = resume;
      settings.videoPlayback.recordVideo(watch);
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(telegram.request),
        settings,
      );
      final proxy = createFakeVideoStreamProxy();
      String id(int message) => '${channel.id}:$message';
      Finder row(int message) => find.byKey(ValueKey(id(message)));
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      try {
        await tester.pumpWidget(
          MaterialApp(
            home: TelegramVideoView(
              telegram: telegram,
              music: player,
              createStreamProxy: () => proxy,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tap(find.byTooltip('Library'));
        await tap(find.byTooltip('Uncategorized'));
        expect(find.text('S01E02-After the Rain'), findsOneWidget);
        expect(find.textContaining('[1080p BDRip]'), findsNothing);
        await tap(find.byTooltip('Select episodes'));
        await tap(row(71));
        await tap(
          find.descendant(of: row(72), matching: find.byType(Checkbox)),
        );
        expect(find.text('2 selected'), findsOneWidget);
        await tap(find.text('Merge selected'));
        await tap(find.text('Cancel'));
        expect(find.text('2 selected'), findsOneWidget);
        expect(edits.assignment(id(71)), isNull);
        await tap(find.text('Merge selected'));
        await tap(find.text('Starlight Academy'));
        expect(edits.changed(), isTrue);
        expect(edits.assignment(id(71)), existing);
        expect(edits.assignment(id(72)), existing);
        expect(row(71), findsNothing);
        expect(settings.videoPlayback.positions[watch.id], resume);
        expect(settings.videoPlayback.history[watch.id]?.source.id, watch.id);

        await tap(find.byTooltip('Select episodes'));
        await tap(row(73));
        await tap(row(74));
        expect(find.text('2 selected'), findsOneWidget);
        await tap(find.text('Merge selected'));
        await tap(find.text('New collection'));
        await tester.enterText(find.byType(TextFormField), 'Flight extras');
        await tester.pump();
        await tap(find.text('Save'));
        final created = edits.assignment(id(73));
        expect(created, isNotNull);
        expect(edits.assignment(id(74)), created);
        expect(edits.label(created!), 'Flight extras');
        await tap(find.byTooltip('Back to catalogue'));
        expect(find.text('Flight extras'), findsOneWidget);
        expect(find.text('Starlight Academy'), findsOneWidget);
      } finally {
        final closed = proxy.errors.drain<void>();
        await tester.pumpWidget(const SizedBox.shrink());
        await drainVideoWork(tester, closed);
        await drainVideoWork(tester, player.shutdown());
        await drainVideoWork(tester, telegram.shutdown());
        telegram.dispose();
      }
    },
  );

  testWidgets('Mixed Media remains interactive during a paged reload', (
    tester,
  ) async {
    final root = Directory.systemTemp.createTempSync('auralis-video-reload');
    addTearDown(() => root.deleteSync(recursive: true));
    final metadata = _CatalogueMetadata(root);
    final first = post(61, 'Starlight Academy S01E01.mkv');
    final sequel = post(62, 'Night Shift - Episode 01.mkv');
    final nextPage = Completer<Json>();
    var reloading = false;
    var requestedNextPage = false;
    final transport = FakeTd()
      ..onRequest = (request) async {
        if (request['@type'] != 'searchChatMessages') return null;
        if (request['filter']?['@type'] != 'searchMessagesFilterVideo') {
          return {'messages': [], 'next_from_message_id': 0};
        }
        if (request['from_message_id'] == 60) {
          requestedNextPage = true;
          return nextPage.future;
        }
        return {
          'messages': [first, if (!reloading) sequel],
          'next_from_message_id': reloading ? 60 : 0,
        };
      };
    final telegram = TelegramService(root, MemoryVault(), transport: transport)
      ..state = 'authorizationStateReady';
    final settings = MemorySettings()
      ..reducedMotion = true
      ..selectedChannels = [channel]
      ..videoChannelId = channel.id;
    VideoCatalogueEdits(
      PortableContent(settings),
      channel.id,
    ).setMode(VideoChannelMode.mixedMedia);
    final player = PlayerController(
      FakeAudio(),
      TelegramStreamProxy(telegram.request),
      settings,
    );
    final proxy = createFakeVideoStreamProxy();
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: TelegramVideoView(
            telegram: telegram,
            music: player,
            channelMetadata: metadata,
            createStreamProxy: () => proxy,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Library'));
      await tester.pumpAndSettle();
      expect(find.text('2 episodes'), findsOneWidget);

      reloading = true;
      final refresh = tester.state<RefreshIndicatorState>(
        find.byType(RefreshIndicator),
      );
      unawaited(refresh.show());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 16));
      expect(requestedNextPage, isTrue);
      expect(nextPage.isCompleted, isFalse);
      expect(find.text('2 episodes'), findsOneWidget);

      await tester.tap(find.byTooltip('Uncategorized'));
      await tester.pump();
      expect(find.byTooltip('Back to catalogue'), findsOneWidget);
      await tester.tap(find.byTooltip('Back to catalogue'));
      await tester.pump();
      expect(find.byType(SliverGrid), findsOneWidget);

      nextPage.complete({
        'messages': [first, sequel],
        'next_from_message_id': 0,
      });
      await tester.pumpAndSettle();
      expect(find.text('2 episodes'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      if (!nextPage.isCompleted) nextPage.complete({'messages': []});
      final closed = proxy.errors.drain<void>();
      await tester.pumpWidget(const SizedBox.shrink());
      metadata.close();
      await drainVideoWork(tester, closed);
      await drainVideoWork(tester, player.shutdown());
      await drainVideoWork(tester, telegram.shutdown());
      telegram.dispose();
    }
  });

  testWidgets(
    'Mixed Media folds a subtitled sequel into one card and keeps its artwork and queue',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 1000);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final root = Directory.systemTemp.createTempSync(
        'auralis-mixed-editions',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final metadata = _CatalogueMetadata(root);
      final posts = [
        post(61, 'Starlight Academy S01E01.mkv'),
        post(62, 'Night Shift - Episode 01.mkv'),
        post(63, 'Night Shift - Episode 02.mkv'),
        post(64, 'Road to Mars - Part 1.mkv'),
        post(65, 'Road to Mars - Part 2.mkv'),
        post(66, 'Starlight Academy Movie 01 Dawn~ @Uploader.mkv'),
        post(67, 'Starlight Academy Movie 02 Twilight~ @Uploader.mkv'),
      ];
      final transport = FakeTd()
        ..onRequest = (request) async => switch (request['@type']) {
          'searchChatMessages' => {
            'messages':
                request['filter']?['@type'] == 'searchMessagesFilterVideo'
                ? posts
                : [],
            'next_from_message_id': 0,
          },
          'getChatHistory' => {'messages': []},
          _ => null,
        };
      final telegram = TelegramService(
        root,
        MemoryVault(),
        transport: transport,
      )..state = 'authorizationStateReady';
      final settings = MemorySettings()
        ..reducedMotion = true
        ..selectedChannels = [channel]
        ..videoChannelId = channel.id;
      VideoCatalogueEdits(
        PortableContent(settings),
        channel.id,
      ).setMode(VideoChannelMode.mixedMedia);
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(telegram.request),
        settings,
      );
      final proxy = createFakeVideoStreamProxy();
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: TelegramVideoView(
              telegram: telegram,
              music: player,
              channelMetadata: metadata,
              createVideoController: createFakeVideoController,
              createStreamProxy: () => proxy,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final picker = find.byKey(const ValueKey('channel-edition-select'));
        final title = find.byKey(const ValueKey('channel-metadata-title'));
        Finder row(int id) => find.byKey(ValueKey('${channel.id}:$id'));
        Future<void> tap(Finder finder) async {
          await tester.tap(finder);
          await tester.pumpAndSettle();
        }

        Future<void> select(String label) async {
          await tap(picker);
          await tap(find.text(label).last);
        }

        await tap(find.byTooltip('Library'));
        expect(find.text(_firstSeason.title), findsOneWidget);
        expect(find.textContaining('Night Shift'), findsNothing);
        expect(find.text('3 episodes'), findsOneWidget);
        await tap(find.text('Road to Mars'));
        expect(find.byTooltip('Select edition · Part 1'), findsOneWidget);
        expect(row(64), findsOneWidget);
        expect(row(65), findsNothing);
        await select('Part 2');
        expect(row(64), findsNothing);
        expect(row(65), findsOneWidget);
        await tap(find.byTooltip('Back to catalogue'));

        await tap(find.text(_firstSeason.title));
        expect(tester.widget<Text>(title).data, _firstSeason.title);
        expect(find.byTooltip('Select edition · Season 1'), findsOneWidget);
        expect(row(61), findsOneWidget);
        expect(row(62), findsNothing);
        await tap(picker);
        expect(find.text('Seasons and episodes'), findsOneWidget);
        expect(find.text('Movies'), findsOneWidget);
        await tap(find.text('Movie 01 Dawn'));
        expect(row(66), findsOneWidget);
        expect(row(67), findsNothing);
        await select('Movie 02 Twilight');
        expect(row(66), findsNothing);
        expect(row(67), findsOneWidget);
        await select('Season 2');
        expect(tester.widget<Text>(title).data, _secondSeason.title);
        expect(find.text(_secondSeason.description), findsOneWidget);
        expect(row(61), findsNothing);
        expect(row(62), findsOneWidget);
        expect(row(63), findsOneWidget);
        expect(metadata.artwork, contains(_secondSeason.banner));
        expect(
          find.descendant(
            of: row(62),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is MetadataArtwork &&
                  widget.url == _secondSeason.cover,
            ),
          ),
          findsOneWidget,
        );
        await tap(find.byTooltip('Back to catalogue'));
        await tap(find.text(_firstSeason.title));
        expect(find.byTooltip('Select edition · Season 2'), findsOneWidget);

        final playbackFinder = find.byType(VideoPlayback);
        await tester.tap(find.byKey(const ValueKey('channel-metadata-play')));
        await tester.pump();
        await tester.pump();
        final playback = tester.widget<VideoPlayback>(playbackFinder);
        expect(playback.sources.map((source) => source.telegram?.id), [
          '${channel.id}:62',
          '${channel.id}:63',
        ]);
        expect(playback.initialIndex, 0);
        expect(player.releaseVideo, isNotNull);
        expect(tester.takeException(), isNull);
      } finally {
        final closed = proxy.errors.drain<void>();
        await tester.pumpWidget(const SizedBox.shrink());
        metadata.close();
        await drainVideoWork(tester, closed);
        expect(player.releaseVideo, isNull);
        await drainVideoWork(tester, player.shutdown());
        await drainVideoWork(tester, telegram.shutdown());
        telegram.dispose();
      }
    },
  );

  testWidgets(
    'catalogue updates wait for both dragging and mouse-wheel scrolling',
    (tester) async {
      const systemTop = 32.0;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.padding = const FakeViewPadding(top: systemTop);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetPadding);
      final root = Directory.systemTemp.createTempSync(
        'auralis-catalogue-queue',
      );
      final metadata = _QueuedCatalogueMetadata(root);
      final posts = [
        post(1, 'Alpha Local S01E01.mkv'),
        post(2, 'Bravo Local aka Bravo Romanized S01E01.mkv'),
        post(13, 'Alpha Alternate S01E02.mkv'),
        for (var id = 3; id <= 12; id++) post(id, 'Extra Title $id S01E01.mkv'),
      ];
      final transport = FakeTd()
        ..onRequest = (request) async => switch (request['@type']) {
          'searchChatMessages' => {
            'messages':
                request['filter']?['@type'] == 'searchMessagesFilterVideo'
                ? posts
                : [],
            'next_from_message_id': 0,
          },
          'getChatHistory' => {'messages': []},
          _ => null,
        };
      final telegram = TelegramService(
        root,
        MemoryVault(),
        transport: transport,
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
      addTearDown(() => root.deleteSync(recursive: true));
      final proxy = createFakeVideoStreamProxy();
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: TelegramVideoView(
              telegram: telegram,
              music: player,
              channelMetadata: metadata,
              createStreamProxy: () => proxy,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Library'));
        await tester.pumpAndSettle();
        expect(metadata.savingArtwork, isTrue);
        expect(metadata.bravoLookups, 1);
        expect(find.text('Alpha Alternate'), findsNothing);
        expect(find.text('2 episodes'), findsOneWidget);

        final grid = find.byType(SliverGrid);
        final scrollView = find.byType(CustomScrollView);
        final delegate = tester.widget<SliverGrid>(grid).delegate;
        final panel = find.byKey(const ValueKey(('video-library-panel', 0)));
        final searchButton = find.byTooltip('Search Library');
        final menu = find.byTooltip('Expand Library controls');
        final expandedTop = tester.getTopLeft(panel).dy;
        expect(searchButton.hitTestable(), findsOneWidget);
        expect(menu, findsNothing);
        final unconfirmed = find.text('Bravo Local aka Bravo Romanized');
        final gesture = await tester.startGesture(
          tester.getCenter(unconfirmed) - const Offset(0, 75),
        );
        await gesture.moveBy(const Offset(0, -55));
        await gesture.moveBy(const Offset(0, -36));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(seconds: 5));
        expect(menu.hitTestable(), findsOneWidget);
        expect(searchButton, findsNothing);
        final minimizedTop = tester.getTopLeft(panel).dy;
        expect(minimizedTop, lessThan(expandedTop));
        expect(minimizedTop, closeTo(systemTop, .01));
        expect(
          tester.getRect(scrollView).contains(tester.getCenter(menu)),
          isTrue,
        );
        expect(
          tester.getTopLeft(scrollView).dy,
          lessThan(tester.getTopLeft(menu).dy),
        );
        expect(grid, findsOneWidget);
        expect(tester.widget<SliverGrid>(grid).delegate, same(delegate));
        expect(metadata.bravoLookups, 2);
        expect(unconfirmed, findsOneWidget);
        expect(find.text('Bravo Official'), findsNothing);

        await gesture.up();
        await tester.pump(const Duration(milliseconds: 80));
        final position = Scrollable.of(tester.element(grid)).position;
        final offset = position.pixels;
        await tester.sendEventToBinding(
          PointerScrollEvent(
            kind: PointerDeviceKind.mouse,
            position: Offset(
              tester.getTopLeft(scrollView).dx + 16,
              tester.getCenter(menu).dy,
            ),
            scrollDelta: const Offset(0, 48),
          ),
        );
        expect(position.pixels, greaterThan(offset));
        await tester.pump(const Duration(milliseconds: 80));
        expect(tester.widget<SliverGrid>(grid).delegate, same(delegate));
        expect(find.text('Bravo Official'), findsNothing);

        await tester.pump(const Duration(milliseconds: 140));
        await tester.pumpAndSettle();
        expect(find.text('Bravo Official'), findsOneWidget);
        expect(metadata.artwork.isCompleted, isFalse);

        settings.reducedMotion = false;
        player.refreshSettings();
        await tester.pumpAndSettle();
        final offsetBeforeExpand = position.pixels;
        await tester.tap(menu);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));
        expect(
          tester.getTopLeft(panel).dy,
          inExclusiveRange(minimizedTop, expandedTop),
        );
        await tester.pumpAndSettle();
        expect(menu, findsNothing);
        expect(searchButton.hitTestable(), findsOneWidget);
        expect(find.byTooltip('Uncategorized').hitTestable(), findsOneWidget);
        expect(position.pixels, closeTo(offsetBeforeExpand, .01));
      } finally {
        final closed = proxy.errors.drain<void>();
        await tester.pumpWidget(const SizedBox.shrink());
        if (!metadata.artwork.isCompleted) metadata.artwork.complete();
        metadata.close();
        await drainVideoWork(tester, closed);
        await drainVideoWork(tester, player.shutdown());
        await drainVideoWork(tester, telegram.shutdown());
        telegram.dispose();
      }
    },
  );

  testWidgets('Video Home restores Library artwork before indexing', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final root = Directory.systemTemp.createTempSync('auralis-home-artwork');
    addTearDown(() async {
      final elapsed = Stopwatch()..start();
      while (true) {
        try {
          await root.delete(recursive: true);
          return;
        } on FileSystemException catch (error) {
          // A pending image read can briefly block deletion on Windows.
          if (!Platform.isWindows ||
              error.osError?.errorCode != 32 ||
              elapsed.elapsed >= const Duration(seconds: 2)) {
            rethrow;
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    });
    final filmPost = post(1001, '01 Ne Zha 2 (2025).mkv');
    final otherPost = post(1002, 'VID_20260101.mkv');
    otherPost['content']['video']['minithumbnail'] = {
      'data': base64Encode(File('test/fixtures/cover.png').readAsBytesSync()),
    };
    final film = VideoSource.telegram(
      Track.fromVideoMessage(filmPost, channel.title)!,
    );
    final other = VideoSource.telegram(
      Track.fromVideoMessage(otherPost, channel.title)!,
    );
    final history = VideoPlaybackData()
      ..recordVideo(other)
      ..recordVideo(film)
      ..rememberDuration(other, const Duration(minutes: 24))
      ..remember(film.id, const Duration(seconds: 12), film.duration);

    Future<void> open(
      ChannelMetadataRepository metadata,
      FakeTd transport, {
      required bool loadLibrary,
    }) async {
      final telegram = TelegramService(
        root,
        MemoryVault(),
        transport: transport,
      )..state = 'authorizationStateReady';
      final settings = MemorySettings()
        ..reducedMotion = true
        ..selectedChannels = loadLibrary ? [channel] : []
        ..videoChannelId = loadLibrary ? channel.id : null
        ..videoPlayback = VideoPlaybackData.fromJson(history.toJson());
      VideoCatalogueEdits(
        PortableContent(settings),
        channel.id,
      ).setMode(VideoChannelMode.mixedMedia);
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(telegram.request),
        settings,
      );
      addTearDown(() async {
        await player.shutdown();
        await telegram.shutdown();
        metadata.close();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: TelegramVideoView(
            telegram: telegram,
            music: player,
            channelMetadata: metadata,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> settleUntil(Future<bool> Function() condition) async {
      for (var i = 0; i < 80; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        final ready = await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          return condition();
        });
        if (ready == true) return;
      }
    }

    final original = _DiskCatalogueMetadata(root);
    final online = FakeTd()
      ..onRequest = (request) async => switch (request['@type']) {
        'searchChatMessages' => {
          'messages': request['filter']?['@type'] == 'searchMessagesFilterVideo'
              ? [filmPost, otherPost]
              : [],
          'next_from_message_id': 0,
        },
        'getChatHistory' => {'messages': []},
        _ => null,
      };
    await open(original, online, loadLibrary: true);
    await tester.tap(find.byTooltip('Library'));
    final filmKey = '${film.id}:mixedMedia:all:';
    Future<bool> artworkCached() async =>
        await original.cachedVideoCover(filmKey) != null &&
        await original.videoThumbnailArtwork(other.telegram!.id) != null;
    await settleUntil(artworkCached);
    expect(await tester.runAsync(artworkCached), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    original.close();

    final network = Client([]);
    final metadataRequests = <Uri>[];
    final offline = FakeTd();
    await open(
      ChannelMetadataRepository(
        root,
        createHttpClient: () => network,
        fetch: (uri, _) async {
          metadataRequests.add(uri);
          throw const SocketException('Offline');
        },
      ),
      offline,
      loadLibrary: false,
    );
    Finder artwork(Key key, Matcher provider) => find.descendant(
      of: find.byKey(key),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Image &&
            widget.image is ResizeImage &&
            provider.matches((widget.image as ResizeImage).imageProvider, {}),
      ),
    );
    final poster = artwork(const ValueKey('video-home-hero'), isA<FileImage>());
    final thumbnail = artwork(
      ValueKey(('home-recent', other.id)),
      isA<MemoryImage>(),
    );
    bool hasDecodedArtwork(Finder images) {
      final imageCount = images.evaluate().length;
      final decoded = find.descendant(
        of: images,
        matching: find.byWidgetPredicate(
          (widget) => widget is RawImage && widget.image != null,
        ),
      );
      return imageCount > 0 && decoded.evaluate().length == imageCount;
    }

    await pumpUntil(
      tester,
      () => hasDecodedArtwork(poster) && hasDecodedArtwork(thumbnail),
      reason: 'Video Home did not render its saved poster and thumbnail.',
    );
    expect(poster, findsWidgets);
    expect(thumbnail, findsOneWidget);
    expect(metadataRequests, isEmpty);
    expect(network.requests, isEmpty);
    expect(
      offline.requests.where(
        (request) =>
            ['getMessage', 'searchChatMessages'].contains(request['@type']),
      ),
      isEmpty,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Mixed Media History restores saved posters and thumbnails offline',
    (tester) async {
      final root = Directory.systemTemp.createTempSync(
        'auralis-history-artwork',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final posterImage = File('test/fixtures/cover.png').readAsBytesSync();
      const poster = 'https://example.com/doctor-strange.jpg';
      final posterHash = sha256.convert(utf8.encode(poster));
      File('${root.path}/images/$posterHash.img')
        ..createSync(recursive: true)
        ..writeAsBytesSync(posterImage);
      final posted = post(1002, 'VID_20260101.mkv');
      posted['content']['video']['minithumbnail'] = {
        'data': base64Encode(posterImage),
      };
      final film = VideoSource.telegram(
        Track(
          id: '${channel.id}:1001',
          title: 'Doctor Strange 2016',
          artist: '',
          source: channel.title,
        ),
      );
      final unknown = VideoSource.telegram(
        Track.fromVideoMessage(posted, channel.title)!,
      );
      final history = VideoPlaybackData()
        ..recordVideo(film)
        ..recordVideo(unknown)
        ..rememberDuration(film, const Duration(minutes: 115))
        ..rememberDuration(unknown, const Duration(minutes: 90));

      await tester.runAsync(() async {
        final original = ChannelMetadataRepository(root);
        try {
          await original.rememberCatalogueCover(
            'movie:Doctor Strange 2016',
            poster,
          );
        } finally {
          original.close();
        }
      });

      Finder imageFor(VideoSource source, Matcher provider) => find.descendant(
        of: find.byKey(ValueKey(source.id)),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Image &&
              widget.image is ResizeImage &&
              provider.matches((widget.image as ResizeImage).imageProvider, {}),
        ),
      );
      final filmImage = imageFor(film, isA<FileImage>());
      final fallbackImage = imageFor(unknown, isA<MemoryImage>());

      for (final online in [true, false]) {
        final network = Client([
          const HttpException('Unexpected artwork request'),
        ]);
        final metadataRequests = <Uri>[];
        final metadata = ChannelMetadataRepository(
          root,
          fetch: (uri, _) async {
            metadataRequests.add(uri);
            throw const HttpException('Unexpected metadata request');
          },
          createHttpClient: () => network,
        );
        final transport = FakeTd()
          ..onRequest = (request) async =>
              request['@type'] == 'getMessage' && request['message_id'] == 1002
              ? posted
              : null;
        final telegram = TelegramService(
          root,
          MemoryVault(),
          transport: transport,
        );
        if (online) telegram.state = 'authorizationStateReady';
        final settings = MemorySettings()
          ..reducedMotion = true
          ..videoPlayback = VideoPlaybackData.fromJson(history.toJson());
        VideoCatalogueEdits(
          PortableContent(settings),
          channel.id,
        ).setMode(VideoChannelMode.mixedMedia);
        final player = PlayerController(
          FakeAudio(),
          TelegramStreamProxy(telegram.request),
          settings,
        );
        addTearDown(metadata.close);
        addTearDown(telegram.shutdown);
        addTearDown(player.shutdown);
        await tester.pumpWidget(
          MaterialApp(
            home: TelegramVideoView(
              telegram: telegram,
              music: player,
              channelMetadata: metadata,
            ),
          ),
        );
        await tester.tap(find.byTooltip('Library'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Show History'));
        for (var i = 0; i < 50; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pumpAndSettle();
          if (filmImage.evaluate().isNotEmpty &&
              fallbackImage.evaluate().isNotEmpty) {
            break;
          }
        }
        expect(filmImage, findsOneWidget);
        expect(fallbackImage, findsOneWidget);
        final messageRequests = transport.requests.where(
          (request) =>
              request['@type'] == 'getMessage' && request['message_id'] == 1002,
        );
        expect(messageRequests, hasLength(online ? 1 : 0));
        expect(metadataRequests, isEmpty);
        expect(network.requests, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
        metadata.close();
      }
    },
  );

  for (final size in [const Size(390, 844), const Size(1280, 800)]) {
    testWidgets('mixed channel catalogue and scoped playback at $size', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final unmatched = post(1004, 'VID_20260101.mkv');
      unmatched['content']['video']['minithumbnail'] = {
        'data': 'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGMsTVrIwMDAxMDAwMDAAAARngF80MIqSQAAAABJRU5ErkJggg==',
      };
      final posts = [
        post(1001, '01. The Expanse S01E01.mkv'),
        post(1002, '02 The Expanse S02E01.mkv'),
        post(1003, '01 Ne Zha 2 (2025).mkv'),
        unmatched,
        post(1005, '418 2026.mkv'),
        post(1006, 'VID_20260102.mkv'),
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
      final proxy = createFakeVideoStreamProxy();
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
            createStreamProxy: () => proxy,
            onSettings: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tap(find.byTooltip('Library'));
      int posterColumns() {
        final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
        final layout =
            grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
        return layout.crossAxisCount;
      }

      if (size.width == 390) expect(posterColumns(), 3);
      final panel = find.byKey(const ValueKey(('video-library-panel', 0)));
      final search = find.widgetWithText(TextField, 'Search titles or videos');
      final searchButton = find.byTooltip('Search Library');
      final uncategorizedButton = find.byTooltip('Uncategorized');
      expect(search, findsNothing);
      expect(find.text(channel.title), findsNothing);
      expect(find.text('All Videos'), findsNothing);
      expect(find.text('Uncategorized'), findsNothing);
      final organization = find.byTooltip('Channel organization');
      final folderCenter = tester.getCenter(uncategorizedButton);
      final searchCenter = tester.getCenter(searchButton);
      expect(folderCenter.dy, searchCenter.dy);
      expect(
        folderCenter.dx,
        inExclusiveRange(tester.getCenter(organization).dx, searchCenter.dx),
      );
      if (size.width == 390) {
        expect(
          tester.getCenter(find.byTooltip('Settings')).dx,
          greaterThan(searchCenter.dx),
        );
      }
      final mediaType = find.byTooltip('Media type: All types');
      final sort = find.byTooltip('Sort collections: Title (A–Z)');
      for (final control in [
        searchButton,
        uncategorizedButton,
        mediaType,
        sort,
      ]) {
        expect(control, findsOneWidget);
        expect(
          tester.getBottomLeft(control).dy,
          lessThan(tester.getTopLeft(panel).dy),
        );
      }
      expect(find.text('The Expanse'), findsOneWidget);
      expect(find.text('Ne Zha 2'), findsOneWidget);
      await tap(mediaType);
      await tap(find.text('Anime'));
      expect(find.text('The Expanse'), findsNothing);
      expect(find.text('Ne Zha 2'), findsOneWidget);
      await tap(find.byTooltip('Media type: Anime'));
      await tap(find.text('All types'));

      if (size.width == 390) {
        tester.view.physicalSize = const Size(320, 400);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        await tester.pumpAndSettle();
        expect(posterColumns(), 3);
        await tester.ensureVisible(sort);
        await tester.pumpAndSettle();
        expect(sort.hitTestable(), findsOneWidget);
        expect(tester.getSize(panel).height, greaterThan(0));
        expect(tester.takeException(), isNull);
        tester.view.physicalSize = size;
        tester.platformDispatcher.clearTextScaleFactorTestValue();
        await tester.pumpAndSettle();
      }
      final beforeToken = metadata.catalogueLookups;
      await metadata.saveTmdbToken('updated.test.token');
      await tester.pumpAndSettle();
      expect(metadata.catalogueLookups, greaterThan(beforeToken));
      await tap(sort);
      await tap(find.text('Title (Z–A)'));
      expect(
        tester.getTopLeft(find.text('The Expanse')).dx,
        lessThan(tester.getTopLeft(find.text('Ne Zha 2')).dx),
      );
      await tap(find.byTooltip('Sort collections: Title (Z–A)'));
      await tap(find.text('Highest rated'));
      expect(
        tester.getTopLeft(find.text('Ne Zha 2')).dx,
        lessThan(tester.getTopLeft(find.text('The Expanse')).dx),
      );
      await tap(searchButton);
      expect(search, findsOneWidget);
      expect(searchButton, findsNothing);
      expect(find.text('Cancel'), findsOneWidget);
      expect(
        tester.getBottomLeft(search).dy,
        lessThan(tester.getTopLeft(panel).dy),
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Show History'), findsNothing);
      expect(uncategorizedButton, findsNothing);
      expect(mediaType, findsNothing);
      final editor = find.descendant(
        of: search,
        matching: find.byType(EditableText),
      );
      expect(tester.widget<EditableText>(editor).focusNode.hasFocus, isTrue);
      await tester.enterText(search, '02. ne zha');
      await tester.pumpAndSettle();
      expect(find.text('The Expanse'), findsNothing);
      expect(find.text('Ne Zha 2').hitTestable(), findsOneWidget);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(tester.widget<EditableText>(editor).controller.text, '02. ne zha');
      expect(find.byTooltip('Show History'), findsNothing);
      expect(uncategorizedButton, findsNothing);
      expect(mediaType, findsOneWidget);
      await tap(find.byTooltip('Clear Library search'));
      expect(tester.widget<EditableText>(editor).controller.text, isEmpty);
      expect(find.text('The Expanse'), findsOneWidget);
      await tester.enterText(search, 'no such title');
      await tester.pumpAndSettle();
      expect(find.text('No matching titles or videos'), findsOneWidget);
      await tap(find.text('Cancel'));
      expect(search, findsNothing);
      expect(searchButton, findsOneWidget);
      expect(find.byTooltip('Show History'), findsOneWidget);
      expect(find.text('The Expanse'), findsOneWidget);
      await tap(searchButton);
      expect(tester.widget<EditableText>(editor).controller.text, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(search, findsNothing);
      expect(searchButton, findsOneWidget);
      expect(
        metadata.artwork,
        containsAll([
          'https://example.com/film-poster.jpg',
          'https://example.com/film-backdrop.jpg',
        ]),
      );
      await tap(searchButton);
      await tester.enterText(search, 'ne zha');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      final hero = find.byKey(const ValueKey('channel-metadata-title'));
      final poster = find.byKey(const ValueKey('channel-metadata-poster'));
      final film = find.byKey(ValueKey('${channel.id}:1003'));
      expect(tester.widget<Text>(hero).data, 'Ne Zha 2');
      expect(find.text('2025 · MOVIE · 82.0/100'), findsOneWidget);
      expect(find.textContaining('catalogue episodes'), findsNothing);
      expect(find.byType(VideoRuntimeLabel), findsOneWidget);
      expect(
        find.byKey(const ValueKey('channel-metadata-play')),
        findsOneWidget,
      );
      expect(find.text('Science Fiction'), findsOneWidget);
      expect(find.text('Change title'), findsOneWidget);
      expect(film, findsNothing);
      expect(find.byTooltip('Search videos'), findsNothing);
      expect(
        find.byKey(const ValueKey('channel-edition-select')),
        findsNothing,
      );
      if (size.width == 1280) {
        expect(tester.getSize(poster), const Size(194, 285));
        final backdrop = find.byKey(
          const ValueKey('channel-metadata-desktop-banner'),
        );
        expect(tester.getSize(backdrop).height, greaterThanOrEqualTo(450));
      }
      await tap(find.byTooltip('Collection actions'));
      expect(find.text('Video actions'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tap(find.byTooltip('Back to catalogue'));
      await tap(find.text('The Expanse'));
      final episode = find.byKey(ValueKey('${channel.id}:1001'));
      final videoSearch = find.widgetWithText(TextField, 'Search videos');
      expect(episode, findsOneWidget);
      expect(videoSearch, findsNothing);
      await tap(find.byTooltip('Search videos'));
      await tester.enterText(videoSearch, 'no such video');
      await tester.pumpAndSettle();
      expect(episode, findsNothing);
      await tap(find.text('Cancel'));
      expect(videoSearch, findsNothing);
      expect(episode, findsOneWidget);
      expect(
        find.text('A series about a solar system in conflict.'),
        findsOneWidget,
      );
      expect(find.byTooltip('Select edition · Season 1'), findsOneWidget);
      expect(find.byKey(ValueKey('${channel.id}:1002')), findsNothing);
      await tap(find.byKey(const ValueKey('channel-edition-select')));
      await tap(find.text('Season 2'));
      expect(episode, findsNothing);
      expect(find.byKey(ValueKey('${channel.id}:1002')), findsOneWidget);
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
      await tap(uncategorizedButton);
      expect(find.text('Uncategorized'), findsOneWidget);
      final unknown = find.byKey(ValueKey('${channel.id}:1004'));
      expect(unknown, findsOneWidget);
      expect(videoSearch, findsNothing);
      await tap(find.byTooltip('Search videos'));
      await tester.enterText(videoSearch, 'VID_20260101');
      await tester.pumpAndSettle();
      expect(unknown, findsOneWidget);
      expect(find.byKey(ValueKey('${channel.id}:1005')), findsNothing);
      await tap(find.text('Cancel'));
      expect(videoSearch, findsNothing);
      expect(
        find.descendant(
          of: unknown,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Image &&
                widget.image is ResizeImage &&
                (widget.image as ResizeImage).imageProvider is MemoryImage,
          ),
        ),
        findsOneWidget,
      );
      await tap(
        find.descendant(
          of: unknown,
          matching: find.byTooltip('Video actions for VID_20260101'),
        ),
      );
      await tap(find.text('Move to collection'));
      await tap(find.widgetWithText(ListTile, 'Ne Zha 2'));
      expect(unknown, findsNothing);

      final unidentifiedFilm = find.byKey(ValueKey('${channel.id}:1005'));
      final secondVideo = find.byKey(ValueKey('${channel.id}:1006'));
      final titleInput = find.byKey(const ValueKey('channel-metadata-query'));
      final candidate = find.byKey(
        const ValueKey(('metadata-candidate', 'TMDB:418')),
      );
      Future<void> openTitlePicker(Finder row) async {
        await tester.ensureVisible(row);
        await tester.longPress(
          row,
          kind: size.width == 1280
              ? PointerDeviceKind.mouse
              : PointerDeviceKind.touch,
        );
        await tester.pumpAndSettle();
        expect(find.text('Find a title'), findsOneWidget);
        expect(find.byType(VideoPlayback), findsNothing);
      }

      await openTitlePicker(unidentifiedFilm);
      expect(tester.widget<TextField>(titleInput).controller?.text, '418 2026');
      await tap(find.byTooltip('Close title picker'));
      expect(unidentifiedFilm, findsOneWidget);
      await openTitlePicker(unidentifiedFilm);
      await tap(candidate);
      expect(unidentifiedFilm, findsNothing);

      await openTitlePicker(secondVideo);
      await tester.enterText(titleInput, '418');
      await tap(find.byTooltip('Search titles'));
      await tap(candidate);
      expect(secondVideo, findsNothing);
      final edits = VideoCatalogueEdits(PortableContent(settings), channel.id);
      final collection = edits.assignment('${channel.id}:1005');
      expect(collection, isNotNull);
      expect(edits.assignment('${channel.id}:1006'), collection);
      expect(edits.title(collection!)?.title, 'Picked film');
      expect(
        metadata.artwork,
        contains('https://example.com/picked-poster.jpg'),
      );

      await tap(find.byTooltip('Back to catalogue'));
      expect(find.text('Picked film'), findsOneWidget);

      await tap(find.byTooltip('Channel organization'));
      await tap(find.byTooltip('Channel organization: Automatic'));
      await tap(find.text('Single Series'));
      await tap(find.text('Save'));
      expect(uncategorizedButton, findsNothing);
      await tap(find.byTooltip('Channel organization'));
      await tap(find.byTooltip('Channel organization: Single Series'));
      await tap(find.text('Mixed Media'));
      await tap(find.text('Save'));
      if (find.byTooltip('Back to catalogue').evaluate().isNotEmpty) {
        await tap(find.byTooltip('Back to catalogue'));
      }
      expect(uncategorizedButton, findsOneWidget);
      await tap(searchButton);
      await tester.enterText(search, 'The Expanse');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(hero).data, 'The Expanse');
      final secondSeason = find.byTooltip('Select edition · Season 2');
      if (secondSeason.evaluate().isNotEmpty) {
        await tap(secondSeason);
        await tap(find.text('Season 1'));
      }
      expect(episode, findsOneWidget);
      await Scrollable.ensureVisible(tester.element(episode), alignment: .5);
      await tester.pumpAndSettle();
      await tester.tap(episode.hitTestable());
      try {
        await tester.pump();
        await tester.pump();
        final playback = tester.widget<VideoPlayback>(
          find.byType(VideoPlayback),
        );
        expect(playback.sources.map((source) => source.id), [
          'telegram:${channel.id}:1001',
        ]);
        expect(player.releaseVideo, isNotNull);
        expect(tester.takeException(), isNull);
      } finally {
        final closed = proxy.errors.drain<void>();
        await tester.pumpWidget(const SizedBox.shrink());
        await drainVideoWork(tester, closed);
        expect(player.releaseVideo, isNull);
      }
    });
  }
}
