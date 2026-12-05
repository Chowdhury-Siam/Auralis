import 'dart:io';
import 'dart:typed_data';

import 'package:auralis/app.dart';
import 'package:auralis/app_navigation.dart';
import 'package:auralis/app_theme.dart';
import 'package:auralis/discovery_widgets.dart';
import 'package:auralis/listen_together.dart';
import 'package:auralis/models.dart';
import 'package:auralis/player.dart';
import 'package:auralis/stats_view.dart';
import 'package:auralis/sync/controller.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'fakes.dart';
import 'sync_accounts_test.dart' show AccountClient;

class NavigationTelegram extends TelegramService {
  NavigationTelegram(this.tracks)
    : super(Directory('unused'), MemoryVault(), transport: FakeTd());
  final List<Track> tracks;
  @override
  bool get ready => true;
  @override
  Future<MusicChat?> channel(int id) async => const MusicChat(1, 'Music');
  @override
  Future<({List<Track> tracks, int nextMessageId})> music(
    int chatId,
    String title, {
    int before = 0,
    bool documents = false,
  }) async => (tracks: documents ? <Track>[] : tracks, nextMessageId: 0);
  @override
  Future<Uint8List?> cover(Track track) async => null;
}

void main() {
  testWidgets('Resume opens the saved track from the Music Home header', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const tracks = [
      Track(id: '1:1', title: 'First track', artist: 'Artist', source: 'Music'),
      Track(id: '1:2', title: 'Saved track', artist: 'Artist', source: 'Music'),
    ];
    const position = Duration(seconds: 42);
    final settings = MemorySettings()
      ..reducedMotion = true
      ..automaticLyrics = false
      ..selectedChannels = [const MusicChat(1, 'Music')];
    final audio = FakeAudio();
    final player = PlayerController(
      audio,
      TelegramStreamProxy((_) async => {}),
      settings,
      offlineUri: (_) => Uri.file('/music/saved.mp3'),
    )..queue.addAll(tracks);
    settings.portableMedia['musicSession'] = {
      'queue': {'current': tracks.last.id},
    };
    settings.portableMedia['musicPositions'] = {
      tracks.last.id: position.inMilliseconds,
    };
    final telegram = NavigationTelegram(tracks);
    addTearDown(player.shutdown);
    addTearDown(telegram.shutdown);
    await tester.pumpWidget(AuralisApp(player: player, telegram: telegram));
    await tester.pumpAndSettle();

    final resume = find.byTooltip('Resume Saved track');
    final hero = find.byType(DiscoveryHero);
    expect(resume.hitTestable(), findsOneWidget);
    expect(tester.getRect(resume).bottom, lessThan(tester.getRect(hero).top));

    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpAndSettle();
    expect(find.descendant(of: hero, matching: resume), findsOneWidget);
    await tester.tap(resume);
    await tester.pumpAndSettle();
    expect(player.current, same(tracks.last));
    expect(audio.position, position);
    expect(audio.playing, isTrue);
    expect(resume, findsNothing);
  });

  testWidgets('Listen Together opens from the Music Home header', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final settings = MemorySettings()
      ..reducedMotion = true
      ..selectedChannels = [const MusicChat(1, 'Music')];
    final player = PlayerController(
      FakeAudio(),
      TelegramStreamProxy((_) async => {}),
      settings,
    );
    final telegram = NavigationTelegram(const [
      Track(id: '1:1', title: 'Song', artist: 'Artist', source: 'Music'),
    ]);
    final sync = SyncController(
      settings,
      MemoryVault(),
      onApplied: () {},
      paused: () => true,
    );
    addTearDown(player.shutdown);
    addTearDown(telegram.shutdown);
    addTearDown(sync.close);
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpWidget(
      AuralisApp(player: player, telegram: telegram, sync: sync),
    );
    final room = find.byTooltip('Listen Together');
    final hero = find.byType(DiscoveryHero);
    for (final desktop in [false, true]) {
      tester.view.physicalSize = desktop
          ? const Size(1920, 1080)
          : const Size(390, 844);
      await tester.pumpAndSettle();
      expect(room.hitTestable(), findsOneWidget);
      if (desktop) {
        expect(find.descendant(of: hero, matching: room), findsOneWidget);
        expect(
          tester.getCenter(room).dy,
          closeTo(tester.getCenter(find.text('Shuffle Daily Mix')).dy, 1),
        );
      } else {
        expect(tester.getRect(room).bottom, lessThan(tester.getRect(hero).top));
      }
      await tester.tap(room);
      await tester.pumpAndSettle();
      expect(find.text('Room code or invite link'), findsOneWidget);
      expect(find.text('Join room'), findsOneWidget);
      expect(find.text('Create room'), findsNothing);
      await tester.tap(find.byTooltip('Close Listen Together'));
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Listen Together keeps room actions usable on a compact screen', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 480);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const track = Track(
      id: '1:1',
      title: 'Evening Waves',
      artist: 'Auralis',
      source: 'Music',
    );
    final settings = MemorySettings();
    final player =
        PlayerController(
            FakeAudio(),
            TelegramStreamProxy((_) async => {}),
            settings,
          )
          ..queue.add(track)
          ..index = 0;
    final account = SyncAccount({
      'id': 'a' * 32,
      'username': 'listener',
      'url': 'https://example.invalid',
      'token': 'fixture',
      'expires':
          DateTime.now().add(const Duration(days: 1)).millisecondsSinceEpoch ~/
          1000,
    });
    final sync = SyncController(
      settings,
      MemoryVault()
        ..data = {
          'format': 2,
          'profiles': [account.data],
          'active': account.identity,
        },
      onApplied: () {},
      paused: () => true,
    );
    final room = ListeningRoom(sync, player, (_) => track);
    addTearDown(sync.close);
    addTearDown(player.shutdown);
    addTearDown(room.dispose);
    await HttpOverrides.runZoned(
      sync.start,
      createHttpClient: (_) => AccountClient(),
    );
    expect(sync.signedIn, isTrue);

    String? clipboard;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: auralisTheme(
          ColorScheme.fromSeed(
            seedColor: Colors.deepPurple,
            brightness: Brightness.dark,
          ),
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showListeningRoom(context, room),
              child: const Text('Open room'),
            ),
          ),
        ),
      ),
    );
    final open = find.text('Open room');
    final close = find.byTooltip('Close Listen Together');
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(find.text('Create room').hitTestable(), findsOneWidget);
    final codeInput = find.byType(TextField);
    await tester.enterText(codeInput, 'too short');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pumpAndSettle();
    expect(find.text('Enter the 20-character room code.'), findsOneWidget);
    await tester.ensureVisible(close);
    await tester.pumpAndSettle();
    await tester.tap(close);
    await tester.pumpAndSettle();

    room.code = '0123456789abcdef0123';
    room.error = null;
    room.host = true;
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(find.text('Hosting this room'), findsOneWidget);
    expect(find.text('Evening Waves · Auralis'), findsOneWidget);
    final qr = find.byType(QrImageView);
    expect(qr, findsOneWidget);
    expect(
      find.descendant(
        of: qr,
        matching: find.byWidgetPredicate(
          (widget) => widget is CustomPaint && widget.painter is QrPainter,
        ),
      ),
      findsOneWidget,
    );
    await tester.ensureVisible(qr);
    await tester.pumpAndSettle();
    expect(qr.hitTestable(), findsOneWidget);
    final copy = find.text('Copy room code');
    await tester.ensureVisible(copy);
    await tester.pumpAndSettle();
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(clipboard, '01234 56789 abcde f0123');
    expect(find.text('Room code copied.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text('End room').hitTestable(), findsOneWidget);
    await tester.tap(find.text('End room'));
    await tester.pumpAndSettle();
    expect(room.code, isNull);
    expect(find.text('Create room'), findsOneWidget);
    await tester.ensureVisible(close);
    await tester.pumpAndSettle();
    await tester.tap(close);
    await tester.pumpAndSettle();

    room.code = '0123456789abcdef0123';
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(find.text('Listening with the host'), findsOneWidget);
    expect(qr, findsNothing);
    expect(find.byType(SelectableText), findsOneWidget);
    expect(find.text('Leave room').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Leave room'));
    await tester.pumpAndSettle();
    expect(room.code, isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await sync.close();
  });

  testWidgets('Most played opens at the highest play count every time', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1920, 850);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final tracks = List.generate(
      48,
      (i) => Track(
        id: '$i',
        title: 'Song ${i.toString().padLeft(2, '0')}',
        artist: 'Artist',
        source: 'Music',
      ),
    );
    final settings = MemorySettings()
      ..reducedMotion = true
      ..librarySort = LibrarySort.title
      ..selectedChannels = [const MusicChat(1, 'Music')];
    final now = DateTime.now();
    settings.listening.record(tracks[22], 10 * 60000, 121, now);
    settings.listening.record(tracks[13], 20 * 60000, 71, now);
    final player = PlayerController(
      FakeAudio(),
      TelegramStreamProxy((_) async => {}),
      settings,
    );
    final telegram = NavigationTelegram(tracks);
    addTearDown(player.shutdown);
    addTearDown(telegram.shutdown);
    await tester.pumpWidget(AuralisApp(player: player, telegram: telegram));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Library'));
    await tester.pumpAndSettle();

    final list = find.byKey(
      const PageStorageKey(('music-collection', 'All songs')),
    );
    final scrollable = find.descendant(
      of: list,
      matching: find.byType(Scrollable),
    );
    ScrollPosition position() =>
        tester.state<ScrollableState>(scrollable).position;
    Future<void> selectSort(LibrarySort sort) async {
      await tester.tap(find.byTooltip('Sort Library'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(sort.label));
      await tester.pumpAndSettle();
    }

    for (var attempt = 0; attempt < 2; attempt++) {
      position().jumpTo(position().maxScrollExtent);
      await tester.pumpAndSettle();
      expect(position().pixels, greaterThan(0));
      await selectSort(LibrarySort.mostPlayed);
      expect(position().pixels, 0);
      final first = find.byKey(const ValueKey('track-title-22'));
      final second = find.byKey(const ValueKey('track-title-13'));
      expect(tester.getTopLeft(first).dy, tester.getTopLeft(second).dy);
      expect(
        tester.getTopLeft(first).dx,
        lessThan(tester.getTopLeft(second).dx),
      );
      expect(find.text('121 plays · Artist · Music'), findsOneWidget);
      expect(find.text('71 plays · Artist · Music'), findsOneWidget);
      position().jumpTo(position().maxScrollExtent);
      await tester.pumpAndSettle();
      await selectSort(LibrarySort.title);
    }
    await tester.pumpWidget(const SizedBox());
  });

  for (final style in AppNavigationStyle.values) {
    testWidgets('navigation gaps reveal and scroll the page: ${style.label}', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.padding = const FakeViewPadding(top: 32, bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 32, bottom: 24);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      final tracks = List.generate(
        30,
        (i) => Track(
          id: '$i',
          title: 'Song ${i.toString().padLeft(2, '0')}',
          artist: 'Artist',
          source: 'Music',
        ),
      );
      final settings = MemorySettings()
        ..navigationStyle = style
        ..selectedChannels = [const MusicChat(1, 'Music')]
        ..automaticLyrics = false;
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy((_) async => {}),
        settings,
      );
      final telegram = NavigationTelegram(tracks);
      addTearDown(player.shutdown);
      addTearDown(telegram.shutdown);
      await tester.pumpWidget(AuralisApp(player: player, telegram: telegram));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Library'));
      await tester.pumpAndSettle();
      final list = find.byKey(
        const PageStorageKey(('music-collection', 'All songs')),
      );
      final scrollable = find.descendant(
        of: list,
        matching: find.byType(Scrollable),
      );
      final position = tester.state<ScrollableState>(scrollable).position;
      final navigation = find.byKey(const ValueKey('app-navigation'));
      expect(
        find.descendant(
          of: navigation,
          matching: find.byTooltip('Now playing'),
        ),
        findsNothing,
      );
      final navBounds = tester.getRect(navigation);
      final floating = style != AppNavigationStyle.fullWidth;
      expect(tester.getRect(list).bottom, floating ? 844 : navBounds.top);
      expect(navBounds.bottom, 844);
      if (floating) {
        final capsule = find
            .descendant(of: navigation, matching: find.byType(Material))
            .first;
        expect(tester.getRect(capsule).bottom, lessThanOrEqualTo(844 - 24));
        final gap = Offset(100, navBounds.top + 4);
        // A drag through the unpainted gap reaches the real list underneath.
        await tester.dragFrom(gap, const Offset(0, -90));
        await tester.pumpAndSettle();
        expect(position.pixels, greaterThan(0));
      }
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      final last = find.byKey(const ValueKey('track-title-29'));
      expect(last.hitTestable(), findsOneWidget);
      expect(tester.getRect(last).bottom, lessThan(navBounds.top));
      final offsetBeforeDock = position.pixels;
      player.queue.add(tracks.first);
      player.index = 0;
      player.refreshSettings();
      await tester.pumpAndSettle();
      final positionWithDock = tester
          .state<ScrollableState>(scrollable)
          .position;
      expect(positionWithDock.pixels, closeTo(offsetBeforeDock, 1));
      positionWithDock.jumpTo(positionWithDock.maxScrollExtent);
      await tester.pumpAndSettle();
      final dock = find.byKey(const ValueKey('open-current-track'));
      expect(dock, findsOneWidget);
      expect(last.hitTestable(), findsOneWidget);
      expect(tester.getRect(last).bottom, lessThan(tester.getRect(dock).top));
      expect(tester.getRect(navigation), navBounds);
      await tester.tap(find.byTooltip('Settings').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-search')), findsNothing);
      expect(find.byKey(const ValueKey('settings-general')), findsOneWidget);
      await tester.tap(find.byTooltip('Library').first);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Browse'));
      await tester.pumpAndSettle();
      expect(find.text('Browse channels'), findsOneWidget);
      expect(find.byType(GridView), findsOneWidget);
      await tester.tap(find.byTooltip('Search channels'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Search channels'),
        'Missing',
      );
      await tester.pumpAndSettle();
      expect(find.text('No matching channels'), findsOneWidget);
      await tester.tap(find.byTooltip('Library'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Search Library'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Song 29');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('track-title-29')), findsOneWidget);
      expect(find.byKey(const ValueKey('track-title-1')), findsNothing);
      expect(tester.widget<AppNavigation>(navigation).style, style);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('Home connects the daily mix, history, stats and Search groups', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final tracks = List.generate(
      6,
      (i) => Track(
        id: '1:$i',
        title: 'Track $i',
        artist: i == 5 ? 'Zephyr' : (i.isEven ? 'Lunar' : 'Solar'),
        source: 'Music',
      ),
    );
    final settings = MemorySettings()
      ..reducedMotion = true
      ..automaticLyrics = false
      ..recentIds = [tracks.first.id]
      ..selectedChannels = [const MusicChat(1, 'Music')];
    settings.listening.record(tracks.first, 125000, 2, DateTime.now());
    final player = PlayerController(
      FakeAudio(),
      TelegramStreamProxy((_) async => {}),
      settings,
    );
    final telegram = NavigationTelegram(tracks);
    addTearDown(player.shutdown);
    addTearDown(telegram.shutdown);
    await tester.pumpWidget(AuralisApp(player: player, telegram: telegram));
    await tester.pumpAndSettle();
    expect(find.text('Your Mix'), findsOneWidget);
    expect(find.text('Daily Mix'), findsOneWidget);
    final expand = find.text('Show full mix (6)');
    await tester.drag(
      find.byKey(const PageStorageKey('home-scroll')),
      const Offset(0, -350),
    );
    await tester.pumpAndSettle();
    expect(expand.hitTestable(), findsOneWidget);
    await tester.tap(expand);
    await tester.pumpAndSettle();
    expect(find.text('Show fewer tracks'), findsOneWidget);

    final stats = find.byTooltip('Open listening stats');
    final scroll = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    scroll.jumpTo(scroll.maxScrollExtent);
    await tester.pumpAndSettle();
    await tester.tap(stats);
    await tester.pumpAndSettle();
    expect(find.byType(StatsDataDialog), findsOneWidget);
    expect(find.text('2m 5s'), findsWidgets);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();

    settings.listening.record(tracks[1], 30000, 2, DateTime.now());
    settings.listening.record(tracks[3], 30000, 1, DateTime.now());
    await tester.tap(find.byTooltip('Library'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Show Artists'));
    await tester.pumpAndSettle();
    final grid = find.byKey(const PageStorageKey('music-artists-grid'));
    final lunar = find.widgetWithText(DiscoveryTile, 'Lunar');
    final solar = find.widgetWithText(DiscoveryTile, 'Solar');
    expect(tester.widget(grid), isA<GridView>());
    expect(
      find.descendant(of: lunar, matching: find.text('3 songs')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: solar, matching: find.text('2 songs')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.widgetWithText(DiscoveryTile, 'Zephyr'),
        matching: find.text('1 song'),
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('Show list'), findsNothing);
    expect(find.byTooltip('Show grid'), findsNothing);
    expect(tester.getTopLeft(lunar).dx, lessThan(tester.getTopLeft(solar).dx));
    await tester.tap(find.byTooltip('Sort Library'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Most played'));
    await tester.pumpAndSettle();
    expect(settings.librarySort, LibrarySort.mostPlayed);
    expect(tester.getTopLeft(solar).dx, lessThan(tester.getTopLeft(lunar).dx));
    await tester.tap(find.byTooltip('Search Library'));
    await tester.pumpAndSettle();
    expect(find.text('Search your Artists'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'sol');
    await tester.pumpAndSettle();
    expect(lunar, findsNothing);
    await tester.tap(solar);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('track-title-1:1')), findsOneWidget);
    expect(find.byKey(const ValueKey('track-title-1:0')), findsNothing);
    await tester.tap(find.byTooltip('Back to artists'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Lunar');
    await tester.pumpAndSettle();
    await tester.tap(lunar);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('track-title-1:0')), findsOneWidget);
    expect(find.byKey(const ValueKey('track-title-1:1')), findsNothing);
    expect(tester.takeException(), isNull);

    tester.view.physicalSize = const Size(1920, 1080);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Home'));
    await tester.pumpAndSettle();
    final workspaceLeft = tester.getRect(find.byType(AppSidebar)).right;
    final rightEdge = (workspaceLeft + 1920 + 1480) / 2 - 26;
    final hero = tester.getRect(find.byType(DiscoveryHero));
    final mix = tester.getRect(find.byKey(const ValueKey('home-daily-mix')));
    final recent = tester.getRect(
      find.byKey(const ValueKey('home-recent-tracks')),
    );
    final statsBounds = tester.getRect(
      find.byKey(const ValueKey('home-live-listening-stats')),
    );
    expect(hero.right, rightEdge);
    expect(mix.left, hero.left);
    expect(mix.top, greaterThan(hero.bottom));
    expect(mix.top, recent.top);
    expect(recent.left, greaterThan(mix.right));
    expect(statsBounds.left, recent.left);
    expect(statsBounds.right, rightEdge);
    expect(find.text('Shuffle Daily Mix').hitTestable(), findsOneWidget);
    expect(find.text('Play Daily Mix').hitTestable(), findsOneWidget);

    for (final width in [1179.0, 1180.0]) {
      tester.view.physicalSize = Size(width, 800);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('home-recent-tracks')), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    tester.view.physicalSize = const Size(960, 720);
    await tester.pumpAndSettle();
    final compactHero = tester.getRect(find.byType(DiscoveryHero));
    final compactMix = tester.getRect(
      find.byKey(const ValueKey('home-daily-mix')),
    );
    expect(compactHero.left, compactMix.left);
    expect(compactHero.right, compactMix.right);
    expect(compactHero.bottom, lessThan(compactMix.top));
    expect(find.byKey(const ValueKey('home-recent-tracks')), findsNothing);
    expect(tester.takeException(), isNull);

    tester.view.physicalSize = const Size(1920, 1080);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Browse'));
    await tester.pumpAndSettle();
    final searchButton = find.byTooltip('Search channels');
    final search = find.widgetWithText(TextField, 'Search channels');
    expect(search, findsNothing);
    final header = tester.getRect(find.byType(BrowseChannelsHeader));
    expect(header.right, rightEdge);
    expect(tester.getRect(searchButton).right, closeTo(header.right - 14, 4));
    expect(tester.getRect(find.byType(GridView)).right, rightEdge);
    await tester.tap(searchButton);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);
    await tester.tap(find.byTooltip('Library'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Show All songs'));
    await tester.pumpAndSettle();
    final trackPositions = [
      for (final track in tracks)
        tester.getTopLeft(find.byKey(ValueKey('track-title-${track.id}'))),
    ];
    expect(trackPositions.map((position) => position.dx).toSet(), hasLength(2));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
