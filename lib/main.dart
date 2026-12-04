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
import 'app_theme.dart';
import 'android_audio.dart';
import 'android_updater.dart';
import 'data_files.dart';
import 'deepl_api.dart';
import 'translation_usage.dart';
import 'frame_profile.dart';
import 'local_media.dart';
import 'player.dart';
import 'storage.dart';
import 'android_storage.dart';
import 'telegram/stream_proxy.dart';
import 'telegram/telegram_service.dart';
import 'updater.dart';
import 'sync/controller.dart';
import 'sync/content.dart';
import 'visualizer_licenses.dart';

Future<void> main() async {
  final startup = const bool.fromEnvironment('AURALIS_PROFILE_FRAMES')
      ? (Stopwatch()..start())
      : null;
  final binding = WidgetsFlutterBinding.ensureInitialized();
  if (startup != null) startFrameProfile(binding, startup);
  registerVisualizerLicenses();
  RandomAccessFile? lock;
  try {
    final root = await getApplicationSupportDirectory();
    await root.create(recursive: true);
    lock = await File(p.join(root.path, 'session.lock'))
        .open(mode: FileMode.append);
    await lock.lock(FileLock.exclusive);
    final settings = AppSettings(File(p.join(root.path, 'settings.json')));
    String? warning;
    try {
      await settings.load();
    } catch (_) {
      warning = 'Settings could not be read. Defaults are active; select your Telegram channels again.';
    }
    final showSetup = !settings.setupComplete && warning == null;
    final vault = Platform.isAndroid
        ? AndroidSecretVault(File(p.join(root.path, 'credentials.aesgcm')))
        : SecretVault(File(p.join(root.path, 'credentials.dpapi')));
    final telegram = TelegramService(
      Directory(p.join(root.path, 'telegram')),
      vault,
    );
    final deepL = DeepLApi(
      Platform.isAndroid
          ? AndroidSecretVault.deepL(File(p.join(root.path, 'deepl.aesgcm')))
          : SecretVault(File(p.join(root.path, 'deepl.dpapi'))),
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
    final handler = Platform.isAndroid
        ? await AudioService.init(
            builder: () => AndroidAudioHandler(
              player,
              loadArtwork: (track) => track.localUri != null
                  ? localSongArtwork(track)
                  : telegram.ready && track.fileId != null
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
    final syncVault = Platform.isAndroid
        ? AndroidSecretVault(File(p.join(root.path, 'sync-credentials.aesgcm')))
        : SecretVault(File(p.join(root.path, 'sync-credentials.dpapi')));
    final sync = SyncController(
      settings,
      syncVault,
      telegram: telegram,
      deepL: deepL,
      onApplied: player.refreshSettings,
      paused: () => player.restoringData,
      deploymentVault: Platform.isAndroid
          ? AndroidSecretVault(
              File(p.join(root.path, 'sync-deployment.aesgcm')),
            )
          : SecretVault(File(p.join(root.path, 'sync-deployment.dpapi'))),
    );
    telegram.isStreaming = player.proxy.isStreaming;
    telegram.hasActiveStream = () => player.proxy.hasActiveSource;
    final channelMetadata = ChannelMetadataRepository(
      Directory(p.join(root.path, 'channel-metadata')),
      portable: PortableContent(settings),
    );
    AppUpdater? updater;
    Future<void>? shutdownFuture;
    Future<void> shutdown() => shutdownFuture ??= () async {
      telegram.onAppBackgrounded();

      try {
        await player.flushListeningStats();
        await sync.close();
        deepL.dispose();
        translationUsage.dispose();
        await handler?.close();
        await player.shutdown();
      } finally {
        try {
          await telegram.shutdown();
        } finally {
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
        if (Platform.isAndroid && shutdownFuture == null) {
          unawaited(telegram.onAppResumed());
        }
        updater?.checkOnResume();
        sync.resume();
      },
      onHide: Platform.isAndroid ? telegram.onAppBackgrounded : null,
      onDetach: Platform.isAndroid ? telegram.onAppBackgrounded : null,
      onPause: () => unawaited(() async {
        await player.flushListeningStats();
        await sync.flush();
      }()),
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
        translationUsage: translationUsage,
        channelMetadata: channelMetadata,
        startupWarning: warning,
        updater: updater,
        dataFiles: Platform.isAndroid
            ? const AndroidDataFiles()
            : const DataFiles(),
        sync: sync,
        installedVersion: package.version,
        showSetup: showSetup,
      ),
    );
    if (Platform.isAndroid &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      unawaited(telegram.onAppResumed());
    }
    updater?.start();
    unawaited(sync.start());
    if (telegram.hasApplicationCredentials || await vault.file.exists()) {
      unawaited(telegram.start());
    }
  } catch (_) {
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
