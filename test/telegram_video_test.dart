import 'dart:async';
import 'dart:io';

import 'package:auralis/app.dart';
import 'package:auralis/app_navigation.dart';
import 'package:auralis/channel_metadata.dart';
import 'package:auralis/library_content.dart';
import 'package:auralis/models.dart';
import 'package:auralis/player.dart';
import 'package:auralis/stats_view.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/td_transport.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:auralis/video_catalogue.dart';
import 'package:auralis/video_playback_data.dart';
import 'package:auralis/video_library.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

const channel = MusicChat(-100123, 'Cinema');

Json post(int id, String name, {bool document = false}) {
  final media = document ? 'document' : 'video';
  return {
    'id': id,
    'chat_id': channel.id,
    'date': id,
    'content': {
      '@type': document ? 'messageDocument' : 'messageVideo',
      media: {
        'file_name': name,
        'duration': 90,
        if (!document) ...{'width': 720, 'height': 1280},
        'mime_type': name.endsWith('.mp3') ? 'audio/mpeg' : 'video/mp4',
        media: {'id': id, 'size': 64},
      },
    },
  };
}

void main() {
  test('Telegram videos with alternate files use the original file', () async {
    final message = post(12, 'Trailer.mp4');
    final content = message['content'] as Map<String, dynamic>;
    final video = content['video'] as Json;
    video['video'] = <String, dynamic>{
      ...video['video'] as Json,
      'remote': {'unique_id': 'stable-trailer-id'},
    };
    content['alternative_videos'] = [
      {
        'width': 640,
        'height': 360,
        'codec': 'h264',
        'video': {'id': 21, 'size': 32},
      },
    ];
    final track = Track.fromVideoMessage(message, channel.title)!;
    expect(track.fileId, 12);
    expect(track.remoteFileUniqueId, 'stable-trailer-id');
    expect(track.size, 64);
    expect(track.videoWidth, 720);
    expect(track.videoHeight, 1280);

    final td = FakeTd()..onRequest = (_) async => message;
    final telegram = TelegramService(
      Directory('unused'),
      MemoryVault(),
      transport: td,
    )..state = 'authorizationStateReady';
    addTearDown(telegram.shutdown);
    final restored = await telegram.restoreVideo(
      const Track(
        id: '-100123:12',
        title: 'Saved',
        artist: '',
        source: 'Cinema',
      ),
    );
    expect(restored!.fileId, 12);
  });

  test('video browsing and saved video references use TDLib and exclude other files', () async {
    final td = FakeTd();
    final telegram = TelegramService(
      Directory('unused'),
      MemoryVault(),
      transport: td,
    )..state = 'authorizationStateReady';
    addTearDown(telegram.shutdown);
    td.onRequest = (request) async {
      if (request['@type'] == 'searchChatMessages') {
        return {
          'messages': [
            post(30, 'Clip.MKV', document: true),
            post(20, 'Song.mp3', document: true),
          ],
          'next_from_message_id': 10,
        };
      }
      if (request['@type'] == 'getMessage') {
        expect(request['chat_id'], channel.id);
        expect(request['message_id'], 12);
        return post(12, 'Trailer.mp4');
      }
      return null;
    };

    final page = await telegram.videos(
      channel,
      before: 40,
      query: 'clip',
      documents: true,
    );
    expect(page.nextMessageId, 10);
    expect(page.tracks.single.title, 'Clip');
    expect(page.tracks.single.size, 64);
    expect(page.tracks.single.videoWidth, isNull);
    expect(page.tracks.single.videoHeight, isNull);
    expect(td.requests.single['filter'], {
      '@type': 'searchMessagesFilterDocument',
    });
    expect(td.requests.single['from_message_id'], 40);
    expect(td.requests.single['query'], 'clip');

    final video = await telegram.restoreVideo(
      Track(
        id: '${channel.id}:12',
        title: 'Trailer',
        artist: '',
        source: channel.title,
      ),
    );
    expect(video!.fileId, 12);
    expect(video.title, 'Trailer');
    expect(video.duration, const Duration(seconds: 90));
    expect(video.videoWidth, 720);
    expect(video.videoHeight, 1280);
    expect(Track.fromMessage(post(12, 'Trailer.mp4'), channel.title), isNull);
    expect(td.requests, hasLength(2));
  });

  testWidgets(
    'History uses a neutral placeholder when a saved episode has no AniList match',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final td = FakeTd();
      final message = post(55, 'Saved episode.mp4');
      (message['content']['video'] as Map<String, dynamic>)['thumbnail'] = {
        'file': {'id': 90},
      };
      final photo = File('test/fixtures/cover.png').absolute.path;
      td.onRequest = (request) async => switch (request['@type']) {
        'getMessage' when request['message_id'] == 55 => message,
        'downloadFile' when request['file_id'] == 90 => {
          'local': {'path': photo, 'is_downloading_completed': true},
        },
        _ => null,
      };
      final telegram = TelegramService(
        Directory('unused'),
        MemoryVault(),
        transport: td,
      )..state = 'authorizationStateReady';
      final settings = MemorySettings()..defaultInterface = AppInterface.video;
      final saved = VideoSource.restore({
        'title': 'Saved episode',
        'message': '${channel.id}:55',
        'channel': channel.title,
      })!;
      settings.videoPlayback.recordVideo(saved);
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(telegram.request),
        settings,
      );
      try {
        await tester.pumpWidget(AuralisApp(player: player, telegram: telegram));
        await tester.pumpAndSettle();
        final navigation = find.byKey(const ValueKey('video-navigation'));
        await tester.tap(
          find.descendant(
            of: navigation,
            matching: find.byIcon(Icons.video_library_rounded),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Show History'));
        await tester.pumpAndSettle();

        expect(
          td.requests.where(
            (r) => r['@type'] == 'downloadFile' && r['file_id'] == 90,
          ),
          isEmpty,
        );
        expect(
          find.descendant(
            of: find.byKey(ValueKey(saved.id)),
            matching: find.byType(VideoEpisodePlaceholder),
          ),
          findsOneWidget,
        );
        expect(saved.telegram!.coverFileId, isNull);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(() async {
          await player.shutdown();
          await telegram.shutdown();
        });
      }
    },
  );

  testWidgets(
    'Browse discovers a new channel and Library shows history and live videos before indexing catches up',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final td = FakeTd();
      final delayedIndex = Completer<void>();
      td.onRequest = (request) async {
        if (request['@type'] == 'getChatHistory') {
          expect(request['chat_id'], channel.id);
          return {
            'messages': [
              post(40, 'New episode', document: true),
              post(20, 'Music.mp3', document: true),
            ],
          };
        }
        if (request['@type'] == 'searchChatMessages' &&
            request['chat_id'] == channel.id) {
          await delayedIndex.future;
          throw TdException(400, 'Search index is unavailable');
        }
        return null;
      };
      final directory = await tester.runAsync(
        () => Directory.systemTemp.createTemp('auralis-video-channel-'),
      );
      final telegram = TelegramService(
        directory!,
        MemoryVault(),
        transport: td,
      );
      await tester.runAsync(() async {
        await telegram.start(
          apiId: 12345,
          apiHash: 'abcdef0123456789abcdef0123456789',
        );
        td.auth('authorizationStateReady');
        await telegram.refreshChats();
      });
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(telegram.request),
        MemorySettings()..defaultInterface = AppInterface.video,
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await player.shutdown();
        await telegram.shutdown();
        await directory.delete(recursive: true);
      });
      await tester.pumpWidget(AuralisApp(player: player, telegram: telegram));
      await tester.pumpAndSettle();
      final navigation = find.byKey(const ValueKey('video-navigation'));
      final browse = find.descendant(
        of: navigation,
        matching: find.byIcon(Icons.explore_outlined),
      );
      final library = find.descendant(
        of: navigation,
        matching: find.byIcon(Icons.video_library_rounded),
      );
      final refresh = find.byTooltip('Refresh videos');
      expect(refresh, findsNothing);
      await tester.tap(browse);
      await tester.pumpAndSettle();
      final emptyBrowse = find.text('No Telegram channels available');
      expect(emptyBrowse, findsOneWidget);
      expect(refresh, findsNothing);
      expect(find.text(channel.title), findsNothing);
      int channelRefreshes() => td.requests
          .where((request) => request['@type'] == 'loadChats')
          .length;
      final emptyRefreshes = channelRefreshes();
      await tester.drag(emptyBrowse, const Offset(0, 320));
      await tester.pumpAndSettle();
      expect(channelRefreshes(), greaterThan(emptyRefreshes));
      td.events.add({
        '@type': 'updateNewChat',
        'chat': {
          'id': channel.id,
          'title': channel.title,
          'type': {'@type': 'chatTypeSupergroup', 'is_channel': true},
        },
      });
      await tester.pumpAndSettle();
      await tester.tap(find.text(channel.title));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Select channel'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Browse channels'), findsOneWidget);
      expect(find.text('Selected in Library'), findsOneWidget);
      expect(find.text('New episode'), findsNothing);
      expect(find.text('Music'), findsNothing);
      expect(delayedIndex.isCompleted, isFalse);

      final incoming = post(41, 'Next episode.mp4');
      td.events.add({
        '@type': 'updateChatLastMessage',
        'chat_id': channel.id,
        'last_message': incoming,
      });
      td.events.add({'@type': 'updateNewMessage', 'message': incoming});
      delayedIndex.complete();
      await tester.pumpAndSettle();
      expect(find.text('Next episode'), findsNothing);
      await tester.tap(library);
      await pumpUntil(
        tester,
        () =>
            find.text('New episode').evaluate().isNotEmpty &&
            find.text('Next episode').evaluate().isNotEmpty,
        reason: 'Library did not load recent and live channel videos.',
      );
      await tester.pumpAndSettle();
      expect(refresh, findsNothing);
      expect(find.text('Next episode'), findsOneWidget);
      expect(find.text('New episode'), findsOneWidget);
      final episode = find.byKey(ValueKey('${channel.id}:40'));
      final watch = find.descendant(
        of: episode,
        matching: find.byTooltip('Mark as watched'),
      );
      final artworkFilter = find.descendant(
        of: episode,
        matching: find.byType(ColorFiltered),
      );
      final title = find.descendant(
        of: episode,
        matching: find.text('New episode'),
      );
      final unwatchedColor = tester.widget<Text>(title).style?.color;
      expect(artworkFilter, findsNothing);
      await tester.tap(watch);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: episode, matching: find.textContaining('Watched')),
        findsOneWidget,
      );
      expect(artworkFilter, findsOneWidget);
      expect(
        tester.widget<Text>(title).style?.color,
        Theme.of(tester.element(title)).colorScheme.onSurfaceVariant,
      );
      await tester.tap(
        find.descendant(
          of: episode,
          matching: find.byTooltip('Mark as unwatched'),
        ),
      );
      await tester.pumpAndSettle();
      expect(artworkFilter, findsNothing);
      expect(tester.widget<Text>(title).style?.color, unwatchedColor);
      expect(find.text('Could not load videos'), findsNothing);
      final distance =
          tester.getCenter(find.text('Next episode')).dy -
          tester.getCenter(find.text('New episode')).dy;
      expect(distance, inExclusiveRange(0, 110));
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).first).extendBody,
        isFalse,
      );

      final refreshes = channelRefreshes();
      final videoSearches = td.requests
          .where((r) => r['@type'] == 'searchChatMessages')
          .length;
      await tester.tap(browse);
      await tester.pumpAndSettle();
      expect(refresh, findsNothing);
      await tester.drag(find.byType(GridView), const Offset(0, 320));
      await tester.pumpAndSettle();
      expect(channelRefreshes(), greaterThan(refreshes));
      expect(
        td.requests.where((r) => r['@type'] == 'searchChatMessages').length,
        greaterThan(videoSearches),
      );
      await tester.tap(library);
      await tester.pumpAndSettle();
      expect(refresh, findsNothing);
      expect(find.text('New episode'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final style in AppNavigationStyle.values) {
    testWidgets('Home hold opens videos in ${style.name} navigation', (
      tester,
    ) async {
      var taps = 0, holds = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            bottomNavigationBar: AppNavigation(
              style: style,
              radius: 22,
              selected: 0,
              onSelected: (_) => taps++,
              onHomeHold: () => holds++,
            ),
          ),
        ),
      );
      final home = find.byIcon(Icons.home_rounded);
      await tester.tap(home);
      expect(taps, 1);
      expect(holds, 0);
      final gesture = await tester.startGesture(tester.getCenter(home));
      await tester.pump(const Duration(milliseconds: 600));
      expect(holds, 0);
      await tester.pump(const Duration(milliseconds: 350));
      expect(holds, 1);
      await gesture.up();
      expect(taps, 1);
    });
  }

  testWidgets(
    'desktop channel selection stays in Browse and Library keeps loaded videos',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1100, 750);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final td = FakeTd();
      final telegram = TelegramService(
        Directory('unused'),
        MemoryVault(),
        transport: td,
      )..state = 'authorizationStateReady';
      td.onRequest = (request) async {
        switch (request['@type']) {
          case 'getChat':
            return {
              'id': channel.id,
              'title': channel.title,
              'type': {'@type': 'chatTypeSupergroup', 'is_channel': true},
            };
          case 'searchChatMessages':
            if (request['filter']?['@type'] == 'searchMessagesFilterVideo') {
              final first = request['from_message_id'] == 0;
              return {
                'messages': [
                  if (first)
                    post(30, 'New release.mp4')
                  else
                    post(20, 'Older film.mp4'),
                ],
                'next_from_message_id': first ? 25 : 0,
              };
            }
            return {'messages': [], 'next_from_message_id': 0};
          default:
            return null;
        }
      };
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(telegram.request),
        MemorySettings()..selectedChannels = [channel],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await player.shutdown();
        await telegram.shutdown();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: PlayerShell(player: player, telegram: telegram),
        ),
      );
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(
        tester.getCenter(find.byTooltip('Home')),
      );
      await tester.pump(const Duration(seconds: 1));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('AURALIS'), findsOneWidget);
      expect(find.byKey(const ValueKey('video-home-hero')), findsOneWidget);
      expect(find.byTooltip('Telegram'), findsNothing);
      final musicShortcut = find.widgetWithIcon(
        IconButton,
        Icons.music_note_rounded,
      );
      expect(musicShortcut, findsNothing);
      await tester.tap(find.text('Browse videos'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(channel.title));
      await tester.pumpAndSettle();
      expect(find.text('Set up video channel'), findsOneWidget);
      expect(player.settings.videoChannelId, isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(player.settings.videoChannelId, isNull);
      await tester.tap(find.text(channel.title));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Metadata sources: All sources'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('AniList only'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Channel organization: Automatic'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Single Series'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Select channel'));
      await tester.pumpAndSettle();
      final edits = VideoCatalogueEdits(
        PortableContent(player.settings),
        channel.id,
      );
      expect(edits.metadataSources, MetadataSources.aniList);
      expect(edits.mode, VideoChannelMode.singleSeries);
      expect(find.text('Browse channels'), findsOneWidget);
      expect(find.text('2 videos'), findsOneWidget);
      expect(find.text('New release'), findsNothing);

      await tester.tap(find.byTooltip('Library'));
      await tester.pumpAndSettle();
      expect(find.text('New release'), findsOneWidget);
      expect(find.text('Older film'), findsOneWidget);
      expect(find.text('Load older videos'), findsNothing);
      expect(musicShortcut, findsNothing);
      await tester.tap(find.byTooltip('Channel organization'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Metadata sources: AniList only'), findsOneWidget);
      expect(
        find.byTooltip('Channel organization: Single Series'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Browse'));
      await tester.pumpAndSettle();
      expect(find.text('2 videos'), findsOneWidget);
      await tester.tap(find.byTooltip('Library'));
      await tester.pumpAndSettle();
      expect(find.text('Older film'), findsOneWidget);
      expect(
        td.requests.where(
          (r) =>
              r['@type'] == 'searchChatMessages' && r['from_message_id'] == 25,
        ),
        hasLength(1),
      );
      final returnGesture = await tester.startGesture(
        tester.getCenter(find.byTooltip('Home')),
      );
      await tester.pump(const Duration(seconds: 1));
      await returnGesture.up();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('video-home-hero')), findsNothing);
      expect(find.text('AURALIS'), findsOneWidget);
      expect(find.text('Your Mix'), findsOneWidget);
    },
  );
  test(
    'startup interface settings preserve old installs and round-trip',
    () async {
      final settings = MemorySettings();
      settings.applyJson({});
      expect(settings.defaultInterface, AppInterface.music);
      settings.defaultInterface = AppInterface.video;
      settings.videoChannelId = channel.id;
      final restored = MemorySettings()..applyJson(settings.toJson());
      expect(restored.defaultInterface, AppInterface.video);
      expect(restored.videoChannelId, channel.id);
      restored.applyJson({'defaultInterface': 'invalid'});
      expect(restored.defaultInterface, AppInterface.music);
    },
  );

  testWidgets(
    'Video startup opens its own home and settings can switch to Music',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final telegram = TelegramService(
        Directory('unused'),
        MemoryVault(),
        transport: FakeTd(),
      );
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(telegram.request),
        MemorySettings()..defaultInterface = AppInterface.video,
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await player.shutdown();
        await telegram.shutdown();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: PlayerShell(
            startOnHome: true,
            player: player,
            telegram: telegram,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('AURALIS'), findsOneWidget);
      expect(find.byKey(const ValueKey('video-home-hero')), findsOneWidget);
      expect(find.text('Connect Telegram'), findsOneWidget);
      expect(
        find.widgetWithIcon(IconButton, Icons.music_note_rounded),
        findsNothing,
      );
      expect(find.byTooltip('Settings'), findsNothing);
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('video-navigation')),
          matching: find.byIcon(Icons.video_library_rounded),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-media')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-search')), findsOneWidget);
      final source = VideoSource.telegram(
        Track.fromVideoMessage(post(30, 'Feature.mp4'), channel.title)!,
      );
      final localVideo = VideoSource.file(Uri.file('/movies/clip.mp4'), 'Clip');
      player.settings.videoPlayback
        ..recordWatching(source, const Duration(seconds: 75), newPlay: true)
        ..recordWatching(localVideo, const Duration(seconds: 15), newPlay: true)
        ..setWatched(source, true);
      final dataSync = find.text('Storage & backup');
      await tester.ensureVisible(dataSync);
      await tester.tap(dataSync);
      await tester.pumpAndSettle();
      expect(find.text('Listening stats'), findsOneWidget);
      expect(find.text('Backup & Restore'), findsOneWidget);
      await tester.ensureVisible(find.text('Watching stats'));
      await tester.tap(find.text('Watching stats'));
      await tester.pumpAndSettle();
      expect(find.byType(StatsMetricCard), findsNWidgets(3));
      expect(find.text('1m 30s'), findsOneWidget);
      expect(find.text('Video plays'), findsOneWidget);
      expect(find.text('Videos marked watched'), findsOneWidget);
      expect(find.text('1m 15s · 1 play'), findsOneWidget);
      expect(find.text('15s · 1 play'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('settings-video')));
      await tester.tap(find.byKey(const ValueKey('settings-video')));
      await tester.pumpAndSettle();
      final decoder = find.widgetWithText(ListTile, 'Video decoder');
      expect(decoder, findsNothing);
      expect(
        find.byKey(const ValueKey('video-diagnostics-idle')),
        findsNothing,
      );
      final gestures = find.widgetWithText(
        SwitchListTile,
        'Enable touch gestures',
      );
      final gesturesEnabled = player.settings.videoPlayback.gestures;
      await tester.ensureVisible(gestures);
      await tester.tap(gestures);
      await tester.pumpAndSettle();
      expect(player.settings.videoPlayback.gestures, !gesturesEnabled);
      await tester.ensureVisible(find.text('Gesture shortcuts & sensitivity'));
      await tester.tap(find.text('Gesture shortcuts & sensitivity'));
      await tester.pumpAndSettle();
      final musicVolume = player.settings.volume;
      final toggles = find.byWidgetPredicate(
        (widget) =>
            widget is SwitchListTile &&
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith(
              'video-gesture-',
            ),
      );
      final keys = tester
          .widgetList<SwitchListTile>(toggles)
          .map((widget) => widget.key!)
          .toList();
      expect(keys.length, greaterThanOrEqualTo(11));
      for (final key in keys) {
        final toggle = find.byKey(key);
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      }
      final reset = find.text('Reset gestures');
      await tester.ensureVisible(reset);
      await tester.tap(reset);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(player.settings.videoPlayback.gestureOptions.disabled, isNotEmpty);
      await tester.tap(reset);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Reset gestures'));
      await tester.pumpAndSettle();
      expect(player.settings.videoPlayback.gestureOptions.disabled, isEmpty);
      expect(player.settings.videoPlayback.gestures, isTrue);
      expect(player.settings.volume, musicVolume);
      await tester.tap(find.text('Done').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Back to Settings'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-media')), findsOneWidget);
      await tester.ensureVisible(find.text('Appearance & startup'));
      await tester.tap(find.text('Appearance & startup'));
      await tester.pumpAndSettle();
      expect(find.text('Open on startup'), findsOneWidget);
      await tester.tap(find.text('Switch to Music now'));
      await tester.pumpAndSettle();
      expect(find.text('Your Mix'), findsOneWidget);
    },
  );
  testWidgets('setup startup choice opens the selected Video interface', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final settings = MemorySettings();
    final telegram = TelegramService(
      Directory('unused'),
      MemoryVault(),
      transport: FakeTd(),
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
      AuralisApp(player: player, telegram: telegram, showSetup: true),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Open on startup: Music'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Video').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('setup-skip')));
    await tester.pumpAndSettle();
    expect(settings.defaultInterface, AppInterface.video);
    expect(settings.setupComplete, isTrue);
    expect(find.text('AURALIS'), findsOneWidget);
    expect(find.byKey(const ValueKey('video-home-hero')), findsOneWidget);
  });
}
