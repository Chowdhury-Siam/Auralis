import 'dart:io';
import 'dart:ui' as ui;

import 'package:auralis/app.dart';
import 'package:auralis/cache_management.dart';
import 'package:auralis/player.dart';
import 'package:auralis/models.dart';
import 'package:auralis/preference_widgets.dart';
import 'package:auralis/rooms/listen_together.dart';
import 'package:auralis/rooms/room_bot.dart';
import 'package:auralis/settings_view.dart';
import 'package:auralis/settings_licenses.dart';
import 'package:auralis/storage.dart';
import 'package:auralis/sync/online_sync.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:auralis/updater.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

class SavedSettings extends MemorySettings {
  int saves = 0;
  @override
  Future<void> save() async {
    saves++;
  }
}

Future<void> captureSettings(GlobalKey boundary, String path) async {
  final render =
      boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await render.toImage();
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await File(path).writeAsBytes(bytes!.buffer.asUint8List());
  } finally {
    image.dispose();
  }
}

void main() {
  setUpAll(() async {
    final font = File(
      Platform.isWindows
          ? 'C:/Windows/Fonts/segoeui.ttf'
          : '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
    );
    if (font.existsSync()) {
      await (FontLoader('Segoe UI')
            ..addFont(font.readAsBytes().then((b) => ByteData.sublistView(b))))
          .load();
    }
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  test(
    'device-only settings survive reload and portable preference merges',
    () async {
      final folder = await Directory.systemTemp.createTemp(
        'auralis-preferences-',
      );
      addTearDown(() => folder.delete(recursive: true));
      final file = File('${folder.path}/settings.json');
      final settings = AppSettings(file);
      expect(settings.preloadNextVideo, isTrue);
      expect(settings.reducedMotion, isFalse);
      settings
        ..preloadNextVideo = false
        ..reducedMotion = true;
      await settings.save();

      final reopened = AppSettings(file);
      await reopened.load();
      reopened.applyJson(settings.toJson(), syncFields: {});
      expect(reopened.preloadNextVideo, isFalse);
      expect(reopened.reducedMotion, isTrue);
      expect(reopened.toJson()['reducedMotion'], isFalse);
      expect(reopened.toJson().containsKey('preloadNextVideo'), isFalse);
    },
  );

  testWidgets('themed settings cards and anchored menus retain real choices', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final settings = SavedSettings()
      ..navigationStyle = AppNavigationStyle.expressive;
    final player = PlayerController(
      FakeAudio(),
      TelegramStreamProxy((_) async => {}),
      settings,
    );
    final telegram = TelegramService(
      Directory('unused'),
      MemoryVault(),
      transport: FakeTd(),
    );
    final updater = AppUpdater(
      currentVersion: '0.1.99',
      directory: Directory('unused'),
      settings: settings,
      target: UpdateTarget.android,
      androidAbi: 'arm64-v8a',
    );
    addTearDown(player.shutdown);
    addTearDown(telegram.shutdown);
    addTearDown(updater.dispose);
    final sync = OnlineSync(settings, MemoryVault());
    final bot = RoomBotSettings(MemoryVault());
    final rooms = ListenTogether(
      sync: sync,
      player: player,
      telegram: telegram,
      audio: FakeAudio.new,
      botSettings: bot,
    );
    addTearDown(sync.dispose);
    addTearDown(bot.dispose);
    addTearDown(rooms.dispose);
    final boundary = GlobalKey();
    final auditDir = Platform.environment['AURALIS_SETTINGS_AUDIT_DIR'];
    Future<void> capture(String name) async {
      if (auditDir == null) return;
      await tester.runAsync(
        () => captureSettings(boundary, '$auditDir/$name.png'),
      );
    }

    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: AuralisApp(
          player: player,
          telegram: telegram,
          updater: updater,
          rooms: rooms,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Library'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Show Favorites'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('page-title'))).data,
      'Favorites',
    );
    await tester.tap(find.byTooltip('Settings').first);
    await tester.pumpAndSettle();
    await capture('01-directory');
    expect(find.byKey(const ValueKey('settings-video')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-search')), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('settings-data')));
    await tester.tap(find.byKey(const ValueKey('settings-data')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Music cache'));
    final cache = find.byType(CacheManagement);
    final loading = find.descendant(
      of: cache,
      matching: find.byType(LinearProgressIndicator),
    );
    await pumpUntil(
      tester,
      () => cache.evaluate().isNotEmpty && loading.evaluate().isEmpty,
      reason: 'Music cache usage did not finish loading.',
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Could not read cache usage. Use Refresh to try again.'),
      findsNothing,
    );
    expect(find.text('Music cache').hitTestable(), findsOneWidget);
    expect(find.text('Cover artwork'), findsOneWidget);
    expect(find.text('Video thumbnails'), findsNothing);
    await capture('10-music-cache');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back to Settings'));
    await tester.pumpAndSettle();
    for (final section in SettingsSection.values) {
      final tile = find.byKey(ValueKey('settings-${section.name}'));
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();
      await capture('page-${section.name}');
      expect(find.byType(PreferenceCard), findsWidgets);
      final colors = Theme.of(tester.element(find.byType(PreferenceCard).first))
          .colorScheme;
      final card = find
          .descendant(
            of: find.byType(PreferenceCard).first,
            matching: find.byType(Material),
          )
          .first;
      expect(tester.widget<Material>(card).color, colors.surfaceContainerLow);
      if (section == SettingsSection.general) {
        expect(find.text('Setup wizard'), findsNothing);
        expect(find.text('Volume controls'), findsNothing);
        expect(find.text('Sleep timer'), findsNothing);
        await tester.tap(find.byTooltip('Music repeat: Off'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Repeat queue'));
        await tester.pumpAndSettle();
        expect(settings.repeatMode, PlaybackRepeat.all);
      }
      if (section == SettingsSection.library) {
        await tester.tap(find.byTooltip('Music library order: Title (A–Z)'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Oldest first'));
        await tester.pumpAndSettle();
        expect(settings.librarySort, LibrarySort.oldest);
        expect(
          settings.videoPlayback.librarySort,
          LibrarySort.title,
          reason: 'Music Settings must not change Video sorting',
        );
        expect(settings.saves, greaterThan(0));
      }
      if (section == SettingsSection.listenTogether) {
        await tester.tap(find.text('Add bot token'));
        await tester.pumpAndSettle();
        final tokenField = tester.widget<TextField>(find.byType(TextField));
        expect(tokenField.obscureText, isTrue);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      }
      if (section == SettingsSection.about) {
        expect(find.text('Setup wizard'), findsOneWidget);
      }
      if (section == SettingsSection.appearance) {
        await tester.tap(find.byTooltip('App navigation: Expressive pill'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Classic pill').last);
        await tester.pumpAndSettle();
        expect(settings.navigationStyle, AppNavigationStyle.classic);
        expect(settings.saves, greaterThan(0));
      }
      if (section == SettingsSection.media) {
        final trigger = find.byTooltip('Fallback lyrics source: lyrics.ovh');
        await Scrollable.ensureVisible(tester.element(trigger));
        await tester.pumpAndSettle();
        await tester.tap(trigger);
        await tester.pumpAndSettle();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(
          settings.lyricsFallback,
          isNotNull,
          reason: 'Dismiss is not None',
        );
        await tester.tap(trigger);
        await tester.pumpAndSettle();
        await tester.tap(find.text('None').last);
        await tester.pumpAndSettle();
        expect(settings.lyricsFallback, isNull);
      }
      expect(tester.takeException(), isNull, reason: section.title);
      await tester.tap(find.byTooltip('Back to Settings'));
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(const SizedBox());
  });

  for (final size in [
    const Size(390, 844),
    const Size(1280, 800),
    const Size(320, 568),
  ]) {
    testWidgets('settings search, Back and existing controls work at $size', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      if (size.width == 320) {
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      }
      final settings = SavedSettings();
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy((_) async => {}),
        settings,
      );
      final telegram = TelegramService(
        Directory('unused'),
        MemoryVault(),
        transport: FakeTd(),
      );
      final updater = AppUpdater(
        currentVersion: '0.1.93',
        directory: Directory('unused'),
        settings: settings,
      );
      addTearDown(player.shutdown);
      addTearDown(telegram.shutdown);
      addTearDown(updater.dispose);
      final boundary = GlobalKey();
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
      final compact = size.width < 900;
      if (compact) {
        await tester.tap(find.byTooltip('Library'));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byTooltip('Settings').first);
      await tester.pumpAndSettle();
      if (size.width == 320) {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        await tester.pumpAndSettle();
      }
      expect(
        tester.takeException(),
        isNull,
        reason: 'Settings with enlarged text',
      );
      expect(find.byKey(const ValueKey('settings-search')), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('settings-general'))).dx,
        tester
            .getTopLeft(
              find
                  .ancestor(
                    of: find.byTooltip(
                      compact ? 'Back to Library' : 'Back to Home',
                    ),
                    matching: find.byType(IconButton),
                  )
                  .first,
            )
            .dx,
      );
      Future<void> capture(String name) async {
        await tester.runAsync(
          () => captureSettings(boundary, 'docs/screenshots/$name.png'),
        );
      }

      if (size.width == 390) await capture('settings-directory-390');
      if (Platform.environment['AURALIS_SETTINGS_AUDIT_DIR'] case final audit?
          when size.width != 390) {
        await tester.runAsync(
          () => captureSettings(
            boundary,
            '$audit/directory-${size.width.toInt()}.png',
          ),
        );
      }
      expect(find.text('Lyrics & translation'), findsOneWidget);
      expect(find.text('Storage & backup'), findsOneWidget);
      if (!compact) {
        final general = tester.getRect(
          find.byKey(const ValueKey('settings-general')),
        );
        final appearance = tester.getRect(
          find.byKey(const ValueKey('settings-video')),
        );
        expect(appearance.top, general.top);
        expect(appearance.left, greaterThan(general.right));
      }
      await tester.ensureVisible(find.text('Lyrics & translation'));
      await tester.tap(find.text('Lyrics & translation'));
      await tester.pumpAndSettle();
      expect(find.text('Lyrics sources'), findsOneWidget);
      expect(find.text('Find lyrics automatically'), findsOneWidget);
      if (size.width == 390) await capture('lyrics-settings-390');
      expect(find.text('Preload artwork'), findsNothing);
      expect(find.byType(ErrorWidget), findsNothing);
      if (size.width == 320) {
        final fallback = find.byTooltip(
          'Fallback translation provider: MyMemory',
        );
        await Scrollable.ensureVisible(tester.element(fallback), alignment: .1);
        await tester.pumpAndSettle();
        await tester.tap(fallback);
        await tester.pumpAndSettle();
        await tester.tap(find.text('None').last);
        await tester.pumpAndSettle();
        expect(settings.translationFallback, isNull);
        expect(tester.takeException(), isNull);
        // Revisit after saving the scroll offset. Expansion state used to
        // share this PageStorage entry and read a double as a bool.
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Lyrics & translation'));
        await tester.pumpAndSettle();
        expect(find.byType(ErrorWidget), findsNothing);
        expect(
          find.byTooltip('Fallback translation provider: None'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      await tester.ensureVisible(find.text('Storage & backup'));
      await tester.tap(find.text('Storage & backup'));
      await tester.pumpAndSettle();
      expect(find.text('Listening stats'), findsOneWidget);
      expect(find.text('Backup & Restore'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      final search = find.byKey(const ValueKey('settings-search'));
      await tester.ensureVisible(search);
      await tester.enterText(
        find.descendant(of: search, matching: find.byType(TextField)),
        'worker',
      );
      await tester.pumpAndSettle();
      expect(find.text('Music playback'), findsNothing);
      final account = find.text('Accounts & sync');
      await tester.ensureVisible(account);
      await tester.tap(account);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Cloud sync setup'),
        160,
        scrollable: find
            .descendant(
              of: find.byKey(const PageStorageKey('account-sync-settings')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.text('Cloud sync setup'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Check Worker'),
        160,
        scrollable: find
            .descendant(
              of: find.byKey(const PageStorageKey('account-sync-settings')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.text('Check Worker'), findsOneWidget);
      expect(find.text('Set up sync server'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('worker'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear settings search'));
      await tester.pumpAndSettle();
      final appearanceTile = find.text('Appearance & startup');
      await Scrollable.ensureVisible(
        tester.element(appearanceTile),
        alignment: .2,
      );
      await tester.pumpAndSettle();
      await tester.tap(appearanceTile);
      await tester.pumpAndSettle();
      expect(find.text('App navigation'), findsOneWidget);
      expect(find.text('Compact library navigation'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-search')), findsOneWidget);
      expect(
        tester.takeException(),
        isNull,
        reason: 'Settings categories and controls',
      );
      tester.platformDispatcher.clearTextScaleFactorTestValue();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        compact
            ? find.byKey(const ValueKey('page-title'))
            : find.text('Your Mix'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('settings licenses open details and adapt to a resized window', (
    tester,
  ) async {
    LicenseRegistry.addLicense(() async* {
      yield const LicenseEntryWithLineBreaks([
        'Auralis license fixture',
      ], 'Sample license text for the Settings route.');
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      const MaterialApp(home: SettingsLicenses(version: '0.1.350')),
    );
    final tile = find.widgetWithText(ListTile, 'Auralis license fixture');
    final text = find.text('Sample license text for the Settings route.');
    await pumpUntil(
      tester,
      () => tile.evaluate().isNotEmpty,
      reason: 'The settings license directory did not finish loading.',
    );
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(text.hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(tile.hitTestable(), findsOneWidget);

    tester.view.physicalSize = const Size(1280, 720);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(tester.getCenter(text).dx, greaterThan(tester.getCenter(tile).dx));
    expect(tester.takeException(), isNull);
  });
}
