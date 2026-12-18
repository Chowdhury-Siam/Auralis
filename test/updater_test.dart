import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:auralis/app.dart';
import 'package:auralis/lyrics.dart';
import 'package:auralis/models.dart';
import 'package:auralis/player.dart';
import 'package:auralis/release_notes.dart';
import 'package:auralis/storage.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:auralis/updater.dart';
import 'package:auralis/update_widgets.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';

import 'fakes.dart';

class Headers implements HttpHeaders {
  final values = <String, String>{};
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = '$value';
  }

  @override
  String? value(String name) => values[name.toLowerCase()];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class Response extends Stream<List<int>> implements HttpClientResponse {
  Response(this.bytes, {this.statusCode = 200, String? redirect, int? size})
    : contentLength = size ?? bytes.length {
    if (redirect != null) headers.set('location', redirect);
  }
  final List<int> bytes;
  @override
  final int statusCode, contentLength;
  @override
  final headers = Headers();
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.fromIterable([bytes]).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class Request implements HttpClientRequest {
  Request(this.response);
  final Response response;
  @override
  final headers = Headers();
  @override
  bool followRedirects = true;
  @override
  Future<HttpClientResponse> close() async => response;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class Client implements HttpClient {
  Client(this.responses);
  final List<Object> responses;
  final requests = <Uri>[], headRequests = <Uri>[];
  bool closed = false;
  @override
  Duration? connectionTimeout;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    requests.add(url);
    final result = responses.removeAt(0);
    if (result is Future<Response>) return Request(await result);
    if (result is! Response) throw result;
    return Request(result);
  }

  @override
  Future<HttpClientRequest> headUrl(Uri url) {
    headRequests.add(url);
    return getUrl(url);
  }

  @override
  void close({bool force = false}) {
    closed = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class Helper extends Fake implements Process {
  bool killed = false;
  @override
  int get pid => 4242;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    return true;
  }
}

const repository = 'Chowdhury-Siam/Auralis';
final installerBytes = utf8.encode(
  'MZ synthetic installer fixture; never executed',
);
Map<String, dynamic> release({String version = '0.2.0', String? digest}) => {
  'tag_name': 'v$version',
  'draft': false,
  'prerelease': false,
  'assets': [
    {
      'name': 'auralis-$version-windows-x64-setup.exe',
      'size': installerBytes.length,
      'digest': digest ?? 'sha256:${sha256.convert(installerBytes)}',
      'browser_download_url':
          'https://github.com/$repository/releases/download/v$version/auralis-$version-windows-x64-setup.exe',
    },
  ],
};
Response metadata([Map<String, dynamic>? json]) =>
    Response(utf8.encode(jsonEncode(json ?? release())));

Response notesCatalog(String version, String note) => Response(
  utf8.encode(
    jsonEncode({
      'current': version,
      'releases': [
        {
          'version': version,
          'changes': [note],
        },
      ],
    }),
  ),
);

class _ReleaseNotesBundle extends CachingAssetBundle {
  _ReleaseNotesBundle(this.notes);

  final String notes;

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    expect(key, 'assets/release-notes.json');
    return notes;
  }

  @override
  Future<ByteData> load(String key) => throw UnimplementedError();
}

void main() {
  test('default updater targets the canonical Auralis repository', () {
    if (!const bool.hasEnvironment('AURALIS_RELEASE_REPOSITORY')) {
      expect(releaseRepository, repository);
    }
  });
  test(
    'stable numeric version comparison rejects prereleases and malformed tags',
    () {
      expect(
        StableVersion.parse('v0.1.10').compareTo(StableVersion.parse('0.1.9')),
        greaterThan(0),
      );
      expect(
        StableVersion.parse('2.0.0').compareTo(StableVersion.parse('1.99.99')),
        greaterThan(0),
      );
      for (final value in [
        '1.0.0-beta',
        '01.0.0',
        '1.0',
        '../1.0.0',
        '1.0.0+2',
      ]) {
        expect(() => StableVersion.parse(value), throwsFormatException);
      }
    },
  );
  test('release metadata requires stable newer version, exact repo installer, checksum and size', () {
    final current = StableVersion.parse('0.1.0');
    expect(
      ReleaseUpdate.fromJson(
        release(),
        repository,
        current,
      )!.version.toString(),
      '0.2.0',
    );
    expect(
      ReleaseUpdate.fromJson(release(version: '0.1.0'), repository, current),
      isNull,
    );
    expect(
      ReleaseUpdate.fromJson(
        release()..['prerelease'] = true,
        repository,
        current,
      ),
      isNull,
    );
    expect(
      ReleaseUpdate.fromJson(release()..['draft'] = true, repository, current),
      isNull,
    );
    for (final field in ['digest', 'size', 'browser_download_url']) {
      final json = release();
      json['assets'][0][field] = switch (field) {
        'digest' => '',
        'size' => 0,
        _ => 'https://example.com/setup.exe',
      };
      expect(
        () => ReleaseUpdate.fromJson(json, repository, current),
        throwsFormatException,
      );
    }
  });

  late Directory dir;
  late AppSettings settings;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('auralis-update-tests-');
    settings = AppSettings(File('${dir.path}/settings.json'));
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });

  Map<String, dynamic> androidRelease({String abi = 'arm64-v8a'}) {
    final json = release();
    final name = 'auralis-0.2.0-android-$abi-release.apk';
    (json['assets'] as List).add({
      'name': name,
      'size': installerBytes.length,
      'digest': 'sha256:${sha256.convert(installerBytes)}',
      'browser_download_url':
          'https://github.com/$repository/releases/download/v0.2.0/$name',
    });
    return json;
  }

  test(
    'Android selects only the signed APK for the installed architecture',
    () {
      for (final abi in ['arm64-v8a', 'x86_64']) {
        final json = androidRelease(abi: abi);
        final update = ReleaseUpdate.fromJson(
          json,
          repository,
          StableVersion.parse('0.1.0'),
          target: UpdateTarget.android,
          androidAbi: abi,
        )!;
        expect(update.url.path, endsWith('android-$abi-release.apk'));
        expect(
          () => ReleaseUpdate.fromJson(
            release(),
            repository,
            StableVersion.parse('0.1.0'),
            target: UpdateTarget.android,
            androidAbi: abi,
          ),
          throwsA(isA<UpdateAssetUnavailable>()),
        );
        json['assets'].add(json['assets'].last);
        expect(
          () => ReleaseUpdate.fromJson(
            json,
            repository,
            StableVersion.parse('0.1.0'),
            target: UpdateTarget.android,
            androidAbi: abi,
          ),
          throwsFormatException,
        );
      }
    },
  );

  test('Android verifies APK downloads and retries install permission without exiting', () async {
    var attempts = 0, exited = false;
    final updates = AppUpdater(
      currentVersion: '0.1.0',
      directory: Directory('${dir.path}/android'),
      settings: settings,
      client: Client([metadata(androidRelease()), Response(installerBytes)]),
      target: UpdateTarget.android,
      androidAbi: 'arm64-v8a',
      requestExit: () async {
        exited = true;
        return true;
      },
      installAndroid: (file, version, digest) async {
        attempts++;
        expect(file.path, endsWith('.apk'));
        expect(await file.readAsBytes(), installerBytes);
        expect(version, '0.2.0');
        expect(digest, sha256.convert(installerBytes).toString());
        if (attempts == 1) {
          throw PlatformException(
            code: 'permission',
            message: 'Allow installs from Auralis.',
          );
        }
      },
    );
    addTearDown(updates.dispose);
    await updates.check();
    await updates.download();
    expect(updates.downloaded, isNotNull);
    await updates.install();
    expect(updates.error, contains('Allow installs'));
    expect(updates.downloaded, isNotNull);
    await updates.install();
    expect(updates.error, isNull);
    expect(updates.status, contains('Android update submitted'));
    expect(exited, isFalse);
    expect(attempts, 2);
  });

  test(
    'Android automatically downloads verified updates but never auto-installs',
    () async {
      settings.automaticUpdates = false;
      var installed = false;
      final client = Client([
        metadata(androidRelease()),
        Response(installerBytes),
      ]);
      final updates = AppUpdater(
        currentVersion: '0.1.0',
        directory: Directory('${dir.path}/automatic'),
        settings: settings,
        client: client,
        target: UpdateTarget.android,
        androidAbi: 'arm64-v8a',
        installAndroid: (_, _, _) async {
          installed = true;
        },
      );
      addTearDown(updates.dispose);
      final ready = Completer<void>();
      updates.addListener(() {
        if (updates.downloaded != null && !ready.isCompleted) ready.complete();
      });
      await updates.setAutomatic(true);
      await ready.future.timeout(const Duration(seconds: 5));
      expect(client.requests, hasLength(2));
      expect(installed, isFalse);
      expect(await updates.downloaded!.readAsBytes(), installerBytes);
    },
  );

  testWidgets('the floating update card fits phone and desktop over lyrics', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 680);
    tester.view.padding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final prefs = MemorySettings()
      ..automaticLyrics = false
      ..automaticTranslation = false
      ..reducedMotion = true;
    const song = Track(
      id: 'update-song',
      title: 'Evening Waves',
      artist: 'Test Artist',
      source: 'Library',
    );
    final player =
        PlayerController(
            FakeAudio()..duration = const Duration(minutes: 5),
            TelegramStreamProxy((_) async => {}),
            prefs,
          )
          ..queue.add(song)
          ..index = 0;
    final telegram = TelegramService(
      Directory('unused'),
      MemoryVault(),
      transport: FakeTd(),
    );
    final updates = AppUpdater(
      currentVersion: '0.1.0',
      directory: dir,
      settings: prefs,
      client: Client([
        metadata(release()..['body'] = 'Changes for this version'),
        Response([], statusCode: 503),
        metadata(),
        metadata(release(version: '0.3.0')),
      ]),
    );
    addTearDown(updates.dispose);
    addTearDown(player.shutdown);
    addTearDown(telegram.shutdown);
    await tester.pumpWidget(
      AuralisApp(player: player, telegram: telegram, updater: updates),
    );
    final shell = tester.state(find.byType(PlayerShell)) as dynamic;
    (shell.lyrics as LyricsRepository).save(
      song,
      Lyrics.parse('[00:00]Evening light\n[00:10]Waves across the shore'),
    );
    await tester.tap(find.byKey(const ValueKey('open-current-track')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Lyrics').last);
    await tester.pumpAndSettle();
    final header = find.byKey(const ValueKey('lyrics-song-pill'));
    final originalHeader = tester.getRect(header);
    final card = find.byKey(const ValueKey('update-card'));
    expect(card, findsNothing);

    Future<void> check() async {
      await tester.runAsync(updates.check);
      await tester.pumpAndSettle();
    }

    await check();
    expect(tester.getRect(header), originalHeader);
    expect(tester.getSize(card).width, 336);
    expect(tester.getTopLeft(card).dx, 12);
    expect(tester.getTopLeft(card).dy, greaterThan(originalHeader.bottom));
    expect(find.byTooltip('Lyrics options').hitTestable(), findsOneWidget);
    expect(
      find.widgetWithText(FilledButton, 'Download').hitTestable(),
      findsOneWidget,
    );
    await tester.tap(find.text('What changed'));
    await tester.pumpAndSettle();
    expect(find.text('What’s new in 0.2.0'), findsOneWidget);
    expect(find.text('Changes for this version'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    tester.view.physicalSize = const Size(1280, 720);
    await tester.pumpAndSettle();
    expect(tester.getSize(card).width, 560);
    expect(tester.getCenter(card).dx, 640);
    tester.view.physicalSize = const Size(320, 680);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await tester.pumpAndSettle();
    expect(tester.getSize(card).width, 296);
    expect(
      tester.getTopLeft(card).dy,
      greaterThan(tester.getRect(header).bottom),
    );
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('Dismiss update notice'));
    await tester.pumpAndSettle();
    expect(card, findsNothing);
    await check();
    expect(card, findsNothing);
    await check();
    expect(find.text('Auralis 0.3.0'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'Android update actions align on phones and open the installer directly',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      var calls = 0;
      late Completer<void> started, finish;
      final updates = AppUpdater(
        currentVersion: '0.1.0',
        directory: dir,
        settings: settings,
        client: Client([metadata(androidRelease()), Response(installerBytes)]),
        target: UpdateTarget.android,
        androidAbi: 'arm64-v8a',
        installAndroid: (file, version, digest) async {
          expect(await file.readAsBytes(), installerBytes);
          expect(digest, sha256.convert(installerBytes).toString());
          calls++;
          started.complete();
          await finish.future;
        },
      );
      addTearDown(updates.dispose);
      await tester.runAsync(updates.check);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                UpdateBanner(updater: updates),
                UpdateSettings(updater: updates),
              ],
            ),
          ),
        ),
      );
      expect(calls, 0);
      final settingsCard = find.byType(UpdateSettings);
      final actions = find.byKey(const ValueKey('update-settings-actions'));
      final download = find.descendant(
        of: settingsCard,
        matching: find.widgetWithText(FilledButton, 'Download 0.2.0'),
      );
      expect(tester.getSize(download).width, tester.getSize(actions).width);
      expect(
        tester.getTopLeft(download).dy,
        greaterThan(tester.getRect(find.text('Check now')).bottom),
      );
      tester.view.physicalSize = const Size(720, 844);
      await tester.pumpAndSettle();
      expect(
        tester.getCenter(download).dy,
        tester.getCenter(find.text('Check now')).dy,
      );
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      await tester.runAsync(() async => tester.tap(download));
      await pumpUntil(
        tester,
        () => updates.downloaded != null,
        reason: 'The download button did not finish downloading the update',
      );
      await tester.pumpAndSettle();
      final bannerButton = find.descendant(
        of: find.byType(UpdateBanner),
        matching: find.widgetWithText(FilledButton, 'Install update'),
      );
      final settingsButton = find.descendant(
        of: settingsCard,
        matching: find.widgetWithText(FilledButton, 'Install update'),
      );
      expect(
        tester.getSize(settingsButton).width,
        tester.getSize(actions).width,
      );
      for (final button in [bannerButton, settingsButton]) {
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        expect(button.hitTestable(), findsOneWidget);
        await tester.runAsync(() async {
          started = Completer<void>();
          finish = Completer<void>();
          await tester.tap(button);
          await started.future.timeout(const Duration(seconds: 5));
        });
        await tester.pump();
        expect(find.byType(AlertDialog), findsNothing);
        expect(updates.installing, isTrue);
        expect(tester.widget<FilledButton>(bannerButton).onPressed, isNull);
        await tester.runAsync(() async => finish.complete());
        await tester.pumpAndSettle();
        expect(updates.installing, isFalse);
        expect(updates.error, isNull);
      }
      expect(calls, 2);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('Android missing APK reports publishing delay instead of claiming latest version', () async {
    final updates = AppUpdater(
      currentVersion: '0.1.0',
      directory: dir,
      settings: settings,
      client: Client([metadata()]),
      target: UpdateTarget.android,
      androidAbi: 'arm64-v8a',
    );
    addTearDown(updates.dispose);
    await updates.check();
    expect(updates.available, isNull);
    expect(updates.error, isNull);
    expect(updates.status, contains('not available'));
  });

  AppUpdater updater(
    Client client, {
    String currentVersion = '0.1.0',
    Future<Process> Function(File, List<String>)? launch,
    Future<bool> Function()? exit,
  }) {
    final result = AppUpdater(
      currentVersion: currentVersion,
      directory: Directory('${dir.path}/updates'),
      settings: settings,
      client: client,
      launchInstaller: launch,
      requestExit: exit,
    );
    addTearDown(result.dispose);
    return result;
  }

  test(
    'direct installer launch failure keeps the app open and permits retry',
    () async {
      var exited = false, fail = true;
      final updates = updater(
        Client([metadata(), Response(installerBytes)]),
        launch: (_, _) async {
          if (fail) {
            throw const ProcessException('setup.exe', [], 'fixture failure');
          }
          return Helper();
        },
        exit: () async {
          exited = true;
          return true;
        },
      );
      await updates.check();
      await updates.download();
      await updates.install();
      expect(exited, isFalse);
      expect(updates.error, contains('stayed open'));
      expect(updates.downloaded, isNotNull);
      fail = false;
      await updates.install();
      expect(exited, isTrue);
      expect(updates.error, isNull);
    },
  );

  test('verified installer starts directly before graceful exit', () async {
    final events = <String>[];
    final client = Client([metadata(), Response(installerBytes)]);
    final updates = updater(
      client,
      launch: (file, arguments) async {
        events.add('helper');
        expect(arguments, contains('/AURALISUPDATE=1'));
        expect(arguments, contains('/AURALISPID=$pid'));
        expect(arguments.any((arg) => arg.startsWith('/DIR=')), isTrue);
        expect(arguments.any((arg) => arg.startsWith('/LOG=')), isTrue);
        expect(
          await file.parent.list().any((file) => file.path.endsWith('.ps1')),
          isFalse,
        );
        expect(await file.readAsBytes(), installerBytes);
        return Helper();
      },
      exit: () async {
        events.add('exit');
        return true;
      },
    );
    await updates.check();
    expect(updates.available, isNotNull);
    await updates.download();
    expect(updates.error, isNull);
    expect(updates.downloaded, isNotNull);
    expect(updates.progress, 1);
    expect(client.requests.first.host, 'api.github.com');
    await updates.install();
    expect(events, ['helper', 'exit']);
    expect(updates.error, isNull);
  });
  test(
    'tampered and truncated installers are rejected and partial files removed',
    () async {
      for (final bytes in [
        utf8.encode('same length incorrect contents...............'),
        installerBytes.sublist(0, 8),
      ]) {
        final updates = updater(
          Client([metadata(), Response(bytes, size: installerBytes.length)]),
        );
        await updates.check();
        await updates.download();
        expect(updates.downloaded, isNull);
        expect(updates.error, contains('verified'));
      }
      expect(
        await dir
            .list(recursive: true)
            .where((f) => f.path.endsWith('.part'))
            .length,
        0,
      );
    },
  );
  test(
    'installer is hashed again before launch; cancelled exit reports recovery',
    () async {
      var launched = false;
      final updates = updater(
        Client([metadata(), Response(installerBytes)]),
        launch: (_, _) async {
          launched = true;
          return Helper();
        },
        exit: () async => true,
      );
      await updates.check();
      await updates.download();
      await updates.downloaded!.writeAsString('tampered');
      await updates.install();
      expect(launched, isFalse);
      expect(updates.downloaded, isNull);
      final helper = Helper();
      final cancelled = updater(
        Client([metadata(), Response(installerBytes)]),
        launch: (_, _) async => helper,
        exit: () async => false,
      );
      await cancelled.check();
      await cancelled.download();
      await cancelled.install();
      expect(cancelled.error, contains('Cancel the installer'));
    },
  );
  test('404 is a normal no-release state; rate limits surface without quitting the app', () async {
    final absent = updater(Client([Response([], statusCode: 404)]));
    await absent.check();
    expect(absent.available, isNull);
    expect(absent.error, isNull);
    final limited = updater(
      Client([
        Response([], statusCode: 403)
          ..headers.set('x-ratelimit-remaining', '0'),
        Response([], statusCode: 503),
      ]),
    );
    await limited.check();
    expect(limited.error, contains('rate-limited'));
    expect(limited.checking, isFalse);
  });
  test('Android falls back from a GitHub API timeout to the signed release download', () async {
    const name = 'auralis-0.2.0-android-arm64-v8a-release.apk';
    final digest = sha256.convert(installerBytes).toString();
    final asset = Uri.https(
      'github.com',
      '/$repository/releases/download/v0.2.0/$name',
    );
    final client = Client([
      TimeoutException('API unavailable'),
      Response(
        [],
        statusCode: 302,
        redirect: '/$repository/releases/tag/v0.2.0',
      ),
      Response(utf8.encode('$digest  $name\r\n')),
      Response(
        [],
        statusCode: 302,
        redirect: 'https://release-assets.githubusercontent.com/asset',
      ),
      Response([], size: installerBytes.length),
      Response(installerBytes),
      notesCatalog('0.2.0', 'Release-tag notes'),
    ]);
    final updates = AppUpdater(
      currentVersion: '0.1.0',
      directory: dir,
      settings: settings,
      client: client,
      target: UpdateTarget.android,
      androidAbi: 'arm64-v8a',
    );
    addTearDown(updates.dispose);
    await updates.check();
    expect(updates.error, isNull);
    expect(updates.available?.url, asset);
    expect(updates.available?.sha256, digest);
    expect(updates.available?.size, installerBytes.length);
    expect(client.requests[1], updates.releasesPage);
    expect(
      client.requests[2].path,
      endsWith('/SHA256SUMS-android-arm64-v8a.txt'),
    );
    expect(client.headRequests, [
      asset,
      Uri.https('release-assets.githubusercontent.com', '/asset'),
    ]);

    await updates.download();
    expect(updates.error, isNull);
    expect(await updates.downloaded!.readAsBytes(), installerBytes);
    expect(
      await updates.releaseNotes(updates.available!),
      '• Release-tag notes',
    );
    expect(
      client.requests.last,
      Uri.https(
        'raw.githubusercontent.com',
        '/$repository/refs/tags/v0.2.0/assets/release-notes.json',
      ),
    );
  });

  test(
    'fallback rejects off-repository release links and ambiguous checksums',
    () async {
      const name = 'auralis-0.2.0-windows-x64-setup.exe';
      final digest = sha256.convert(installerBytes).toString();
      for (final responses in [
        [
          Response([], statusCode: 429),
          Response(
            [],
            statusCode: 302,
            redirect: '/other/auralis/releases/tag/v0.2.0',
          ),
        ],
        [
          Response([], statusCode: 503),
          Response(
            [],
            statusCode: 302,
            redirect: '/$repository/releases/tag/v0.2.0',
          ),
          Response(utf8.encode('$digest  $name\n$digest  $name\n')),
        ],
      ]) {
        final client = Client(responses);
        final updates = updater(client);
        await updates.check();
        expect(updates.available, isNull);
        expect(updates.error, isNotNull);
        expect(client.headRequests, isEmpty);
        expect(client.responses, isEmpty);
      }
    },
  );

  test(
    'launch and cleanup failures retain the verified installer for recovery',
    () async {
      for (final duringCleanup in [false, true]) {
        final helper = Helper();
        var exitCalled = false;
        final updates = updater(
          Client([metadata(), Response(installerBytes)]),
          launch: (_, _) async {
            if (!duringCleanup) {
              throw const ProcessException(
                'powershell.exe',
                [],
                'test launch failure',
                5,
              );
            }
            return helper;
          },
          exit: () async {
            exitCalled = true;
            throw StateError('test cleanup failed');
          },
        );
        await updates.check();
        await updates.download();
        await updates.install();
        expect(
          updates.error,
          contains(duringCleanup ? 'finish closing' : 'could not open'),
        );
        expect(updates.error, contains('Download folder'));
        expect(updates.downloaded, isNotNull);
        expect(updates.installing, isFalse);
        expect(exitCalled, duringCleanup);
      }
    },
  );
  test(
    'redirects allow GitHub CDN over HTTPS and reject an arbitrary host',
    () async {
      final good = updater(
        Client([
          metadata(),
          Response(
            [],
            statusCode: 302,
            redirect: 'https://release-assets.githubusercontent.com/asset',
          ),
          Response(installerBytes),
        ]),
      );
      await good.check();
      await good.download();
      expect(good.downloaded, isNotNull);
      final client = Client([
        metadata(),
        Response(
          [],
          statusCode: 302,
          redirect: 'https://example.com/installer.exe',
        ),
      ]);
      final bad = updater(client);
      await bad.check();
      await bad.download();
      expect(bad.downloaded, isNull);
      expect(client.requests.length, 2);
    },
  );
  test(
    'release notes come from the verified release metadata and are bounded',
    () {
      final json = release()..['body'] = 'Changes for this version';
      final update = ReleaseUpdate.fromJson(
        json,
        repository,
        StableVersion.parse('0.1.0'),
      )!;
      expect(update.notes, 'Changes for this version');
      json['body'] = 'x' * 13000;
      expect(
        ReleaseUpdate.fromJson(
          json,
          repository,
          StableVersion.parse('0.1.0'),
        )!.notes.length,
        12000,
      );
      json.remove('body');
      expect(
        ReleaseUpdate.fromJson(
          json,
          repository,
          StableVersion.parse('0.1.0'),
        )!.notes,
        isEmpty,
      );
    },
  );

  test('an unavailable or mismatched tagged catalog can be retried', () async {
    final client = Client([
      metadata(release()..['body'] = '  \n '),
      Response([], statusCode: 503),
      notesCatalog('0.3.0', 'Other release'),
      notesCatalog('0.2.0', 'Matching release'),
    ]);
    final updates = updater(client);
    await updates.check();
    final available = updates.available!;
    expect(await updates.releaseNotes(available), isNull);
    expect(await updates.releaseNotes(available), isNull);
    expect(await updates.releaseNotes(available), '• Matching release');
    expect(await updates.releaseNotes(available), '• Matching release');
    expect(client.requests, hasLength(4));
    expect(updates.error, isNull);
  });

  testWidgets('What changed shares all skipped releases during a download', (
    tester,
  ) async {
    final response = Completer<Response>();
    final client = Client([
      metadata(release(version: '0.1.416')..['body'] = 'Latest release only'),
      response.future,
    ]);
    final updates = updater(client, currentVersion: '0.1.412');
    await tester.runAsync(updates.check);
    updates.downloading = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              UpdateBanner(updater: updates),
              UpdateSettings(updater: updates),
            ],
          ),
        ),
      ),
    );
    final buttons = find.text('What changed');
    expect(buttons, findsNWidgets(2));
    await tester.tap(buttons.first);
    await tester.pumpAndSettle();
    expect(find.text('Loading release notes…'), findsOneWidget);
    expect(find.text('What’s new in 0.1.416'), findsOneWidget);
    response.complete(
      Response(
        utf8.encode(
          jsonEncode({
            'current': '0.1.416',
            'releases': [
              {
                'version': '0.1.417',
                'changes': ['Future changes'],
              },
              {
                'version': '0.1.414',
                'changes': ['Season and edition picker'],
              },
              {
                'version': '0.1.416',
                'changes': ['Fix cleanup'],
              },
              {
                'version': '0.1.412',
                'changes': ['Installed changes'],
              },
              {
                'version': '0.1.413',
                'changes': ['Group anime episodes'],
              },
              {
                'version': '0.1.415',
                'changes': ['Library search'],
              },
              {
                'version': '0.1.415-beta',
                'changes': ['Preview changes'],
              },
            ],
          }),
        ),
      ),
    );
    final loading = find.text('Loading release notes…');
    for (var frame = 0; frame < 10 && loading.evaluate().isNotEmpty; frame++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(loading, findsNothing);
    final history = find.text(
      '0.1.413\n\n• Group anime episodes\n\n'
      '0.1.414\n\n• Season and edition picker\n\n'
      '0.1.415\n\n• Library search\n\n'
      '0.1.416\n\n• Fix cleanup',
    );
    expect(history, findsOneWidget);

    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.tap(buttons.last);
    await tester.pumpAndSettle();
    expect(history, findsOneWidget);
    expect(client.requests, hasLength(2));
    expect(updates.downloading, isTrue);
  });

  testWidgets(
    'the first launch after an update uses the previous seen version',
    (tester) async {
      final prefs = MemorySettings()..lastSeenRelease = '0.1.412';
      final bundle = _ReleaseNotesBundle(
        File('assets/release-notes.json').readAsStringSync(),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: DefaultAssetBundle(
            bundle: bundle,
            child: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => maybeShowWhatsNew(context, prefs, '0.1.416'),
                  child: const Text('Show update notes'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Show update notes'));
      await tester.pumpAndSettle();
      final text = find.byType(SelectableText);
      expect(text, findsOneWidget);
      final notes = tester.widget<SelectableText>(text);
      expect(
        RegExp(
          r'^0\.1\.\d+$',
          multiLine: true,
        ).allMatches(notes.data!).map((match) => match[0]),
        ['0.1.413', '0.1.414', '0.1.415', '0.1.416'],
      );
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(prefs.lastSeenRelease, '0.1.416');
    },
  );

  test(
    'automatic update preference persists independently of existing settings',
    () async {
      final updates = updater(Client([]));
      await updates.setAutomatic(false);
      final restored = AppSettings(settings.file);
      await restored.load();
      expect(restored.automaticUpdates, isFalse);
      await settings.file.writeAsString('{}');
      await restored.load();
      expect(restored.automaticUpdates, isTrue);
    },
  );
}
