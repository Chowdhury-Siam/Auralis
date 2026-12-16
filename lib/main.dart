import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';

import 'dart:ui' show AppExitResponse, AppExitType;

import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app_popups.dart';
import 'app.dart';
import 'channel_metadata.dart';
import 'library_content.dart';
import 'native/core.dart' show NativeApplication;
import 'macos_storage.dart';
import 'app_theme.dart';
import 'android_audio.dart';
import 'android_updater.dart';
import 'data_files.dart';
import 'deepl_api.dart';
import 'translation_usage.dart';
import 'frame_profile.dart';
import 'player.dart';
import 'playlist_photos.dart';
import 'storage.dart';
import 'sync/online_sync.dart';
import 'sync/worker_updates.dart';
import 'rooms/listen_together.dart';
import 'rooms/room_bot.dart';
import 'android_storage.dart';
import 'telegram/stream_proxy.dart';
import 'telegram/telegram_service.dart';
import 'updater.dart';
import 'visualizer_licenses.dart';

Future<void> main() async {
  final startup = const bool.fromEnvironment('AURALIS_PROFILE_FRAMES')
      ? (Stopwatch()..start())
      : null;
  final binding = WidgetsFlutterBinding.ensureInitialized();
  PaintingBinding.instance.imageCache.maximumSizeBytes = 80 * 1024 * 1024;
  if (startup != null) startFrameProfile(binding, startup);
  registerVisualizerLicenses();
  RandomAccessFile? lock;
  NativeApplication? application;
  try {
    final root = await getApplicationSupportDirectory();
    await root.create(recursive: true);
    lock = await File(p.join(root.path, 'session.lock'))
        .open(mode: FileMode.append);
    await lock.lock(FileLock.exclusive);
    application = NativeApplication.open(
      storage: p.join(root.path, 'application-v1.sqlite3'),
    ) ?? NativeApplication.open();
    final settings = AppSettings(
      File(p.join(root.path, 'settings.json')),
      application: application,
    );
    String? warning;
    try {
      await settings.load();
    } catch (_) {
      warning = 'Settings could not be read. Defaults are active; select your Telegram channels again.';
    }
    final showSetup = !settings.setupComplete && warning == null;
    SecretVault vaultFor(
      String name, [
      AndroidSecretVault Function(File)? android,
    ]) {
      if (Platform.isAndroid) {
        return (android ?? AndroidSecretVault.new)(
          File(p.join(root.path, '$name.aesgcm')),
        );
      }
      if (Platform.isMacOS) {
        return MacosSecretVault(File(p.join(root.path, '$name.aesgcm')), name);
      }
      return SecretVault(File(p.join(root.path, '$name.dpapi')));
    }
    final vault = vaultFor('credentials');
    final telegram = TelegramService(
      Directory(p.join(root.path, 'telegram')),
      vault,
      proxyVault: vaultFor('telegram-proxy', AndroidSecretVault.telegramProxy),
      application: application,
    );
    final deepL = DeepLApi(
      vaultFor('deepl', AndroidSecretVault.deepL),
      jobs: application?.jobs,
    );
    final translationUsage = TranslationUsage(
      File(p.join(root.path, 'translation-usage.json')),
    );
    final (package, session, _) = await (
      PackageInfo.fromPlatform(),
      _configureAudioSession(),
      Future.wait([
        translationUsage.load(),
        deepL.load().catchError((Object _) {
          // The other translators remain available if this vault is unreadable.
        }),
        telegram.offline.load(),
      ]),
    ).wait;
    final audio = MpvBackend(session: session);
    await audio.volume(settings.volume);
    final player = PlayerController(
      audio,
      TelegramStreamProxy(
        telegram.request,
        readPart: telegram.readPlaybackPart,
        jobs: application?.jobs,
        releaseAudio: telegram.releaseAudio,
      ),
      settings,
      restoreTrack: telegram.restoreMusic,
      offlineUri: (track) =>
          telegram.offline.availableUri(track.id, video: false),
    );
    final artworkDirectory = Platform.isAndroid
        ? Directory(
            p.join(
              (await getTemporaryDirectory()).path,
              'auralis-media-artwork',
            ),
          )
        : null;
    final roomBot = RoomBotSettings(
      vaultFor('room-bot', AndroidSecretVault.roomBot),
    );
    final channelMetadata = ChannelMetadataRepository(
      Directory(p.join(root.path, 'channel-metadata')),
      portable: PortableContent(settings),
      thumbnailScope: () => switch (telegram.mediaCache.directory) {
        final directory? => p.basename(directory.path),
        null => null,
      },
      tmdbVault: vaultFor('tmdb', AndroidSecretVault.tmdb),
      jobs: application?.jobs,
    );
    await channelMetadata.loadTmdbToken().catchError((Object _) {
      // Allow the app to open if the device cannot read the saved token.
    });
    double syncedVolume = settings.volume;
    final workerUpdates = WorkerUpdates(
      vault: vaultFor('worker-updates'),
      appVersion: package.version,
    );
    final onlineSync = OnlineSync(
      settings,
      vaultFor('online-sync'),
      deepL: deepL,
      telegram: telegram,
      channelMetadata: channelMetadata,
      playlistPhotoStore: PlaylistPhotoStore.shared,
      workerUpdates: workerUpdates,
      onApplied: () {
        player.refreshSettings();
        if (syncedVolume != settings.volume) {
          syncedVolume = settings.volume;
          unawaited(player.setVolume(settings.volume, persist: false).catchError((Object _) {}));
        }
      },
    );
    final rooms = ListenTogether(
      sync: onlineSync,
      player: player,
      telegram: telegram,
      botSettings: roomBot,
      audio: () => MpvBackend(session: session),
    );
    telegram.isStreaming = (id) =>
        player.proxy.isStreaming(id) || rooms.isStreamingTelegram(id);
    telegram.isPreloading = (id) =>
        player.proxy.isPreloading(id) || rooms.isPreloadingTelegram(id);
    telegram.hasActiveStream = () =>
        player.proxy.hasActiveSource || rooms.hasTelegramStream;
    final handler = Platform.isAndroid
        ? await AudioService.init(
            builder: () => AndroidAudioHandler(
              player,
              rooms: rooms,
              loadArtwork: (track) => telegram.ready && track.fileId != null
                  ? telegram.cover(track)
                  : null,
              artworkDirectory: artworkDirectory,
              artworkChanges: telegram,
            ),
            config: const AudioServiceConfig(
              androidNotificationChannelId: 'com.auralis.siam.playback',
              androidNotificationChannelName: 'Music playback',
              androidNotificationIcon: 'drawable/ic_stat_auralis',
              androidStopForegroundOnPause: false,
              artDownscaleWidth: 512,
              artDownscaleHeight: 512,
            ),
          )
        : null;
    if (session != null) {
      handler?.handleInterruptions(
        session.interruptionEventStream,
        session.becomingNoisyEventStream,
      );
    }
    AppUpdater? updater;
    Future<void>? shutdownFuture;
    Future<void> shutdown() => shutdownFuture ??= () async {
      telegram.onAppBackgrounded();

      try {
        await player.flushListeningStats();
        await handler?.close();
        await rooms.shutdown();
        roomBot.dispose();
        onlineSync.dispose();
        workerUpdates.dispose();
        deepL.dispose();
        translationUsage.dispose();
        await player.shutdown();
      } finally {
        try {
          await telegram.shutdownPreservingSession();
        } finally {
          application?.close();
          await lock?.close();
        }
      }
      channelMetadata.close();
      updater?.dispose();
    }();
    if (Platform.isAndroid) {
      try {
        const bridge = AndroidUpdateBridge();
        final info = await bridge.info();
        updater = AppUpdater(
          currentVersion: package.version,
          directory: info.directory,
          settings: settings,
          target: UpdateTarget.android,
          androidAbi: info.abi,
          installAndroid: bridge.install,
        );
      } catch (_) {
        warning = [
          ?warning,
          'Android updates could not initialize. Restart Auralis to retry.',
        ].join(' ');
      }
    } else if (Platform.isWindows) {
      updater = AppUpdater(
        currentVersion: package.version,
        directory: Directory(p.join(root.path, 'updates')),
        settings: settings,
        requestExit: () => exitForUpdate(shutdown),
      );
    }
    AppLifecycleListener(
      onResume: () {
        application?.command({'op': 'set_foreground', 'active': true});
        if (Platform.isAndroid && shutdownFuture == null) {
          unawaited(telegram.onAppResumed());
        }
        updater?.checkOnResume();
        if (shutdownFuture == null) {
          unawaited(onlineSync.sync());
          rooms.reconnect();
        }
      },
      onHide: Platform.isAndroid ? telegram.onAppBackgrounded : null,
      onDetach: Platform.isAndroid ? telegram.onAppBackgrounded : null,
      onPause: () {
        application?.command({'op': 'set_foreground', 'active': false});
        unawaited(player.flushListeningStats());
      },
      onExitRequested: () async {
        await shutdown();
        return AppExitResponse.exit;
      },
    );
    runApp(
      AuralisApp(
        player: player,
        telegram: telegram,
        deepL: deepL,
        onlineSync: onlineSync,
        rooms: rooms,
        translationUsage: translationUsage,
        channelMetadata: channelMetadata,
        startupWarning: warning,
        updater: updater,
        dataFiles: Platform.isAndroid
            ? const AndroidDataFiles()
            : const DataFiles(),
        installedVersion: package.version,
        showSetup: showSetup,
      ),
    );
    if (Platform.isAndroid &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      unawaited(telegram.onAppResumed());
    }
    updater?.start();
    unawaited(onlineSync.restore());
    unawaited(workerUpdates.restore());
    if (await vault.file.exists()) {
      unawaited(telegram.start(restoreOnly: true));
    }
  } catch (_) {
    application?.close();
    await lock?.close();
    runApp(
      MaterialApp(
        theme: auralisTheme(
          ColorScheme.fromSeed(
            seedColor: accent,
            brightness: Brightness.dark,
            primary: accent,
            surface: surface,
          ),
        ),
        home: Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: SelectableText(
                Platform.isAndroid
                    ? 'Auralis could not start.\n\nRestart the app and check available device storage. Reinstall the complete APK if a native library is missing.\n\nSee README.md for setup instructions.'
                    : 'Auralis could not start.\n\nClose any other Auralis window. '
                          'If this persists, extract the complete Windows bundle, including libmpv-2.dll and the data folder. '
                          'Check that your application data folder is writable.\n\nSee README.md for setup instructions.',
                contextMenuBuilder: auralisTextContextMenu,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<AudioSession?> _configureAudioSession() async {
  if (!Platform.isAndroid) return null;
  final session = await AudioSession.instance;
  await session.configure(const AudioSessionConfiguration.music());
  return session;
}

Future<bool> exitForUpdate(Future<void> Function() shutdown) async {
  await shutdown();
  // Windows acknowledges cancelable exits before the shutdown decision completes.
  await ServicesBinding.instance.exitApplication(AppExitType.required);
  return true;
}
