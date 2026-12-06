import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:auralis/release_notes.dart';
import 'package:auralis/sync/controller.dart';
import 'package:auralis/sync/deployment.dart';
import 'package:auralis/sync/deployment_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';
import 'updater_test.dart' show Headers, Response;

class DeployRequest extends Fake implements HttpClientRequest {
  DeployRequest(this.method, this.uri, this.reply);
  @override
  final String method;
  @override
  final Uri uri;
  final Response Function(DeployRequest) reply;
  final bytes = <int>[];
  @override
  final headers = Headers();
  @override
  bool followRedirects = true;
  @override
  int contentLength = -1;
  @override
  void add(List<int> data) => bytes.addAll(data);
  @override
  Future<HttpClientResponse> close() async => reply(this);
}

class DeployClient extends Fake implements HttpClient {
  DeployClient(this.reply);
  final Response Function(DeployRequest) reply;
  final requests = <DeployRequest>[];
  @override
  Duration? connectionTimeout;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final request = DeployRequest(method, url, reply);
    requests.add(request);
    return request;
  }

  @override
  void close({bool force = false}) {}
}

SyncDeploymentConfig config({
  String database = 'libsql://auralis-test.turso.io',
}) => SyncDeploymentConfig(
  worker: 'auralis-sync',
  account: 'a' * 32,
  cloudflareToken: 'cloudflare-token',
  database: database,
  databaseToken: 'database-token',
  key: 'b' * 64,
);
Response response(Map<String, dynamic> data, {int status = 200}) =>
    Response(utf8.encode(jsonEncode(data)), statusCode: status);

Map<String, dynamic> workerSettings(String version) => {
  'success': true,
  'result': {
    'bindings': [
      {
        'name': 'ROOM',
        'type': 'durable_object_namespace',
        'class_name': 'AuralisRoom',
      },
      {
        'name': 'TURSO_DATABASE_URL',
        'type': 'plain_text',
        'text': config().databaseHttp(),
      },
      {'name': 'AURALIS_VERSION', 'type': 'plain_text', 'text': version},
      for (final name in ['AURALIS_SYNC_KEY', 'JWT_SECRET', 'TURSO_AUTH_TOKEN'])
        {'name': name, 'type': 'secret_text'},
    ],
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final offline in [false, true]) {
    test(
      offline
          ? 'startup updates the linked Worker when its public URL is offline'
          : 'startup updates the owner’s linked Worker to the installed release',
      () async {
        const endpoint = 'https://auralis-sync.test-account.workers.dev';
        const installedVersion = '0.1.400';
        final deployment = config();
        var deployedVersion = '0.1.371';
        var uploads = 0, recoveryReads = 0;
        var publicEnabled = !offline;
        final client = DeployClient((request) {
          final path = request.uri.path;
          if (path == '/v1/account/deployment') {
            expect(request.method, 'GET');
            recoveryReads++;
            return response({
              'deployment': deployment.toJson(),
              'version': deployedVersion,
            });
          }
          if (request.uri.host == Uri.parse(endpoint).host && !publicEnabled) {
            expect(path, '/v1/info');
            return Response(
              utf8.encode('<h1>Worker unavailable</h1>'),
              statusCode: 503,
            );
          }
          if (path == '/health') {
            return response({
              'service': 'auralis-sync',
              'configured': true,
              'accounts': true,
              'backend': 'turso',
              'version': deployedVersion,
            });
          }
          if (path == '/v1/info') {
            expect(
              request.headers.value('authorization'),
              'Bearer ${deployment.key}',
            );
            return response({
              'service': 'auralis-sync',
              'version': deployedVersion,
            });
          }
          if (request.uri.host == 'api.cloudflare.com') {
            expect(
              request.headers.value('authorization'),
              'Bearer ${deployment.cloudflareToken}',
            );
            if (path.endsWith('/workers/subdomain')) {
              return response({
                'success': true,
                'result': {'subdomain': 'test-account'},
              });
            }
            if (path.endsWith('/settings')) {
              return response(workerSettings(deployedVersion));
            }
            if (request.method == 'PUT') {
              uploads++;
              final body = utf8.decode(request.bytes);
              expect(request.contentLength, request.bytes.length);
              expect(request.uri.queryParameters['bindings_inherit'], 'strict');
              expect(
                body,
                contains('"name":"AURALIS_VERSION","text":"$installedVersion"'),
              );
              expect(body, contains('filename="worker.mjs"'));
              expect(body, contains('filename="accounts.mjs"'));
              for (final name in [
                'ROOM',
                'TURSO_DATABASE_URL',
                'TURSO_AUTH_TOKEN',
                'JWT_SECRET',
                'AURALIS_SYNC_KEY',
              ]) {
                expect(body, contains('"type":"inherit","name":"$name"'));
              }
              expect(body, isNot(contains(deployment.key)));
              expect(body, isNot(contains(deployment.databaseToken)));
              expect(body, isNot(contains('"migrations"')));
              deployedVersion = installedVersion;
            } else {
              expect(request.method, 'POST');
              expect(path, endsWith('/scripts/auralis-sync/subdomain'));
              publicEnabled = true;
            }
            return response({'success': true});
          }
          throw StateError('Unexpected request to $path');
        });
        final owner = SyncAccount({
          'id': 'a' * 32,
          'username': 'owner',
          'admin': true,
          'url': endpoint,
          'token': 'owner-session',
          'expires': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 86400,
        });
        final vault = MemoryVault()
          ..data = {
            'format': 2,
            'profiles': [owner.data],
            'active': owner.identity,
          };
        final deploymentVault = MemoryVault();
        if (offline) {
          deploymentVault.data = {
            ...deployment.toJson(),
            'url': endpoint,
            'version': deployedVersion,
            'ownerId': owner.id,
          };
        }
        await HttpOverrides.runZoned(() async {
          final sync = SyncController(
            MemorySettings(),
            vault,
            onApplied: () {},
            paused: () => true,
            deploymentVault: deploymentVault,
            workerVersion: installedVersion,
          );
          try {
            final updated = Completer<void>();
            final phases = <String>{};
            sync.addListener(() {
              if (sync.workerUpdateProgress case final phase?) {
                phases.add(phase);
              }
              if (sync.status == 'Sync Worker updated.' &&
                  !updated.isCompleted) {
                updated.complete();
              }
            });
            await sync.start();
            await updated.future.timeout(const Duration(seconds: 5));
            expect(
              phases,
              containsAll([
                'Checking for Worker updates…',
                'Checking Cloudflare…',
                'Checking deployed service…',
              ]),
            );
            expect(sync.workerUpdating, isFalse);
            expect(sync.workerUpdateProgress, isNull);
            expect(deploymentVault.data['version'], installedVersion);
            await sync.checkWorkerUpdates();
            expect(uploads, 1);
            expect(recoveryReads, offline ? 0 : 1);
            expect(sync.workerUpdateError, isNull);
          } finally {
            await sync.close();
          }
        }, createHttpClient: (_) => client);
      },
    );
  }

  test(
    'automatic update repairs a disabled route after an earlier upload',
    () async {
      const endpoint = 'https://auralis-sync.test-account.workers.dev';
      var enabled = false;
      final client = DeployClient((request) {
        final path = request.uri.path;
        if (path.endsWith('/workers/subdomain')) {
          return response({
            'success': true,
            'result': {'subdomain': 'test-account'},
          });
        }
        if (path.endsWith('/settings')) {
          return response(workerSettings(currentSyncWorkerVersion));
        }
        if (path.endsWith('/scripts/auralis-sync/subdomain')) {
          if (request.method == 'GET') {
            return response({
              'success': true,
              'result': {'enabled': enabled},
            });
          }
          expect(request.method, 'POST');
          enabled = true;
          return response({'success': true});
        }
        if (!enabled) return response({'error': 'Not found'}, status: 404);
        expect(request.uri.host, Uri.parse(endpoint).host);
        return response({
          'service': 'auralis-sync',
          'configured': true,
          'backend': 'turso',
          'accounts': true,
          'version': currentSyncWorkerVersion,
        });
      });
      final deployment = SyncDeployment(client: client);
      addTearDown(deployment.close);
      expect(
        await deployment.deploy(config(), (_) {}, updateEndpoint: endpoint),
        endpoint,
      );
      expect(enabled, isTrue);
      expect(
        client.requests
            .where((request) => request.method != 'GET')
            .single
            .method,
        'POST',
      );
    },
  );

  test(
    'automatic update refuses invalid ownership or a newer Cloudflare version',
    () async {
      const endpoint = 'https://auralis-sync.test-account.workers.dev';
      for (final (cloudVersion, publicStatus) in [
        ('0.1.371', 401),
        ('99.0.0', 503),
      ]) {
        final client = DeployClient((request) {
          final path = request.uri.path;
          expect(request.method, 'GET');
          if (path.endsWith('/workers/subdomain')) {
            return response({
              'success': true,
              'result': {'subdomain': 'test-account'},
            });
          }
          if (path.endsWith('/settings')) {
            return response(workerSettings(cloudVersion));
          }
          expect(path, '/v1/info');
          return response({
            'error': 'Worker unavailable',
          }, status: publicStatus);
        });
        final deployment = SyncDeployment(client: client);
        addTearDown(deployment.close);
        await expectLater(
          deployment.deploy(config(), (_) {}, updateEndpoint: endpoint),
          throwsFormatException,
        );
      }
    },
  );

  test('automatic deployment requires the existing linked Worker', () async {
    for (final (endpoint, expectedGets) in [
      ('https://other.test-account.workers.dev', 1),
      ('https://auralis-sync.test-account.workers.dev', 2),
    ]) {
      final client = DeployClient(
        (request) => request.uri.path.endsWith('/workers/subdomain')
            ? response({
                'success': true,
                'result': {'subdomain': 'test-account'},
              })
            : response({'success': false}, status: 404),
      );
      final service = SyncDeployment(client: client);
      addTearDown(service.close);
      await expectLater(
        service.deploy(config(), (_) {}, updateEndpoint: endpoint),
        throwsFormatException,
      );
      expect(
        client.requests.map((request) => request.method),
        List.filled(expectedGets, 'GET'),
      );
    }
  });

  test('automatic deployment verifies and uses the linked custom domain', () async {
    const canonical = 'https://auralis-sync.test-account.workers.dev';
    const alternate = 'https://auralis.example.com';
    final configForWorker = config();
    var deployedVersion = '0.1.379';
    var uploads = 0;
    final client = DeployClient((request) {
      final path = request.uri.path;
      if (request.uri.host == 'api.cloudflare.com') {
        if (path.endsWith('/workers/subdomain')) {
          return response({'success': true, 'result': {'subdomain': 'test-account'}});
        }
        if (path.endsWith('/workers/domains')) {
          expect(request.uri.queryParameters['hostname'], 'auralis.example.com');
          return response({
            'success': true,
            'result': [
              {'hostname': 'auralis.example.com', 'service': 'auralis-sync', 'enabled': true},
            ],
          });
        }
        if (path.endsWith('/settings')) return response(workerSettings(deployedVersion));
        expect(request.method, 'PUT');
        expect(path, endsWith('/workers/scripts/auralis-sync'));
        uploads++;
        deployedVersion = '0.1.380';
        return response({'success': true});
      }
      expect(request.uri.host, 'auralis.example.com');
      expect(path, anyOf('/v1/info', '/health'));
      if (path == '/v1/info') {
        expect(request.headers.value('authorization'), 'Bearer ${configForWorker.key}');
      }
      return response({
        'service': 'auralis-sync',
        'configured': true,
        'accounts': true,
        'backend': 'turso',
        'version': deployedVersion,
      });
    });
    final service = SyncDeployment(client: client, version: '0.1.380');
    addTearDown(service.close);
    expect(
      await service.deploy(
        configForWorker,
        (_) {},
        updateEndpoint: canonical,
        serviceEndpoint: alternate,
      ),
      canonical,
    );
    expect(uploads, 1);
  });

  test('Cloudflare preflight retries a dropped connection and HTTP 502', () async {
    var subdomainReads = 0, settingsReads = 0;
    final client = DeployClient((request) {
      expect(request.method, 'GET');
      expect(request.uri.host, 'api.cloudflare.com');
      if (request.uri.path.endsWith('/workers/subdomain')) {
        if (++subdomainReads == 1) {
          throw const SocketException('Connection reset');
        }
        return response({
          'success': true,
          'result': {'subdomain': 'test-account'},
        });
      }
      if (++settingsReads == 1) {
        return Response(utf8.encode('<h1>Bad gateway</h1>'), statusCode: 502);
      }
      return response({'success': false}, status: 404);
    });
    final deployment = SyncDeployment(client: client);
    addTearDown(deployment.close);
    await deployment.checkNewWorker(config());
    expect(subdomainReads, 2);
    expect(settingsReads, 2);
  });

  test('Cloudflare access and transport failures report the specific cause', () async {
    for (final (reply, expected, attempts) in [
      (
        () => response({'success': false}, status: 403),
        'Cloudflare denied access (HTTP 403)',
        1,
      ),
      (
        () => throw const SocketException('Connection reset'),
        'Could not reach Cloudflare',
        2,
      ),
    ]) {
      final client = DeployClient((_) => reply());
      final deployment = SyncDeployment(client: client);
      addTearDown(deployment.close);
      await expectLater(
        deployment.deploy(config(), (_) {}),
        throwsA(isA<FormatException>().having(
          (failure) => failure.message,
          'message',
          contains(expected),
        )),
      );
      expect(client.requests.map((request) => request.method), List.filled(attempts, 'GET'));
    }
  });

  test('deployment rejects non-Turso endpoints before sending credentials',() async {
    final client=DeployClient((_)=>throw StateError('must not send'));
    final service=SyncDeployment(client:client);addTearDown(service.close);
    for(final url in [
      'http://auralis-test.turso.io', 'https://evil.example',
      'https://a.turso.io@evil.example', 'https://user@a.turso.io',
      'libsql://a.turso.io/path', 'https://a.turso.io?token=x',
      'https://a.turso.io#fragment', 'https://a.turso.io:8443',
      'https://db.region.turso.io.evil.example', 'https://db.region.turso.io@evil.example',
      'https://user@db.region.turso.io', 'libsql://db.region.turso.io/path',
      'https://db.region.turso.io?token=x', 'https://db.region.turso.io#fragment',
      'https://db..region.turso.io', 'https://-db.region.turso.io',
      'https://db-.region.turso.io', 'https://db_bad.region.turso.io',
      'https://turso.io', 'https://${'a'*64}.turso.io',
      for(final scheme in ['https', 'libsql', 'turso']) '$scheme://db.region.turso.io:443',
      for(final scheme in ['https', 'libsql', 'turso']) '$scheme://a.turso.io:443',
    ]) {
      await expectLater(service.deploy(config(database:url),(_){}),throwsFormatException);
    }
    expect(client.requests,isEmpty);
  });
  test('deployment accepts Turso URL schemes and optional trailing slash',() {
    for(final scheme in ['https', 'libsql', 'turso']) {
      for(final host in ['auralis-test.turso.io','music-example.aws-ap-south-1.turso.io','music-example.eu-west-1.aws.turso.io']) {
        for(final suffix in ['', '/']) {
          expect(config(database:'$scheme://$host$suffix').databaseHttp(), 'https://$host');
        }
      }
    }
  });
  for(final (existing,host) in [
    (false,'auralis-test.turso.io'),(true,'auralis-test.turso.io'),
    (false,'music-example.aws-ap-south-1.turso.io'),(true,'music-example.aws-ap-south-1.turso.io'),
  ]) {
    test('deployment ${existing?'updates':'creates'} Cloudflare with bundled modules and Turso bindings for $host',() async {
      var uploads=0;
      final client=DeployClient((r) {
        expect(r.followRedirects,isFalse);
        if(r.uri.host==host) {
          expect(r.headers.value('authorization'),'Bearer database-token');
          return response({'results':List.generate(5,(_)=>{'type':'ok'})});
        }
        if(r.uri.host=='api.cloudflare.com') {
          expect(r.headers.value('authorization'),'Bearer cloudflare-token');
          if(r.uri.path.endsWith('/workers/subdomain')) return response({'success':true,'result':{'subdomain':'test-account'}});
          if(r.uri.path.endsWith('/settings')) {
            return response(existing?{'success':true,'result':{'bindings':[
              {'name':'ROOM','class_name':'AuralisRoom'}, {'name':'TURSO_DATABASE_URL','text':'https://$host'},
            ]}}:{'success':false},status:existing?200:404);
          }
          if(r.method=='PUT') {
            uploads++;
            final body=utf8.decode(r.bytes);
            expect(body,contains('filename="worker.mjs"'));
            expect(body,contains('filename="turso.mjs"'));
            expect(body,contains('"name":"TURSO_DATABASE_URL","text":"https://$host"'));
            expect(body,contains('"name":"TURSO_AUTH_TOKEN","text":"database-token"'));
            expect(body,contains('"type":"secret_text"'));
            expect(body.contains('"migrations"'),!existing);
            return response({'success':true});
          }
          return response({'success':true});
        }
        if(r.uri.path=='/v1/info') return response({'service':'auralis-sync'});
        if(r.uri.path=='/health') return response({'service':'auralis-sync','configured':true,'backend':'turso','version':currentSyncWorkerVersion});
        expect(uploads,1);
        return response({'cursor':0,'more':false,'records':<String,dynamic>{}});
      });
      final service=SyncDeployment(client:client);addTearDown(service.close);
      expect(await service.deploy(config(database:'libsql://$host'),(_){}),'https://auralis-sync.test-account.workers.dev');
      expect(uploads,1);
    });
  }
  test('deployment refuses another service before database or Worker writes',() async {
    final client=DeployClient((r)=>r.uri.path.endsWith('/workers/subdomain')
      ?response({'success':true,'result':{'subdomain':'test-account'}})
      :response({'success':true,'result':{'bindings':<dynamic>[]}}));
    final service=SyncDeployment(client:client);addTearDown(service.close);
    await expectLater(service.deploy(config(),(_){}),throwsFormatException);
    expect(client.requests.every((r)=>r.method=='GET'),isTrue);
  });

  testWidgets(
    'JWT generation checks the selected Worker even with a linked service',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 1440);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const endpoint = 'https://auralis-sync.test-account.workers.dev';
      final client = DeployClient((request) {
        expect(request.method, 'GET');
        expect(request.uri.host, 'api.cloudflare.com');
        final path = request.uri.path;
        if (path.endsWith('/workers/subdomain')) {
          return response({
            'success': true,
            'result': {'subdomain': 'test-account'},
          });
        }
        if (path.endsWith('/auralis-sync/settings')) {
          return response({'success': true});
        }
        expect(path, endsWith('/another-worker/settings'));
        return response({'success': false}, status: 404);
      });
      await HttpOverrides.runZoned(() async {
        final sync = SyncController(
          MemorySettings(),
          MemoryVault(),
          onApplied: () {},
          paused: () => true,
          deploymentVault: MemoryVault()
            ..data = {
              ...config().toJson(),
              'url': endpoint,
              'version': currentReleaseVersion,
              'key': '',
            },
        );
        addTearDown(sync.close);
        await sync.rememberService(endpoint);
        await tester.pumpWidget(
          MaterialApp(home: SyncDeploymentPage(sync: sync)),
        );
        await tester.pumpAndSettle();
        final generate = find.text('Generate secure JWT secret');
        final button = find.ancestor(
          of: generate,
          matching: find.byWidgetPredicate((widget) => widget is TextButton),
        );
        expect(tester.widget<TextButton>(button).onPressed, isNotNull);
        expect(sync.beginWorkerOperation(), isTrue);
        await tester.pump();
        expect(tester.widget<TextButton>(button).onPressed, isNull);
        expect(client.requests, isEmpty);
        sync.endWorkerOperation();
        await tester.pumpAndSettle();
        expect(tester.widget<TextButton>(button).onPressed, isNotNull);

        Future<void> generateKey() async {
          await tester.runAsync(() async {
            final finished = Completer<void>();
            void onSyncChanged() {
              if (!sync.workerUpdating && !finished.isCompleted) {
                finished.complete();
              }
            }

            sync.addListener(onSyncChanged);
            try {
              await tester.tap(generate);
              await finished.future.timeout(const Duration(seconds: 5));
            } finally {
              sync.removeListener(onSyncChanged);
            }
          });
          await tester.pumpAndSettle();
        }

        await generateKey();

        final key = find.byKey(const ValueKey('deploy-key'));
        expect(tester.widget<TextField>(key).controller!.text, isEmpty);
        expect(
          find.textContaining('This Worker already exists'),
          findsOneWidget,
        );

        final worker = find.byKey(const ValueKey('deploy-worker'));
        await tester.enterText(worker, 'another-worker');
        await generateKey();
        expect(
          tester.widget<TextField>(key).controller!.text,
          matches(r'^[a-f0-9]{64}$'),
        );
        expect(client.requests, hasLength(4));
        await tester.pumpWidget(const SizedBox());
      }, createHttpClient: (_) => client);
    },
  );

  testWidgets('setup fits phone, landscape and desktop with protected saved values', (tester) async {
    final vault=MemoryVault()..data={...config().toJson(),'version':currentReleaseVersion};
    final sync=SyncController(MemorySettings(),MemoryVault(),onApplied:(){},paused:()=>false,deploymentVault:vault);
    addTearDown(sync.close);
    tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
    for(final size in [const Size(360,480),const Size(844,390),const Size(1280,800)]) {
      tester.view.physicalSize=size;
      await tester.pumpWidget(MaterialApp(home:SyncDeploymentPage(sync:sync)));
      await tester.pumpAndSettle();
      expect(tester.takeException(),isNull,reason:'$size');
      final worker=find.byKey(const ValueKey('deploy-worker'));
      await tester.scrollUntilVisible(worker,120,scrollable:find.byType(Scrollable).first);
      expect(tester.widget<TextField>(worker).controller!.text,'auralis-sync');
      for(final field in ['cloudflareToken','databaseToken','key']) {
        final finder=find.byKey(ValueKey('deploy-$field'));
        await tester.scrollUntilVisible(finder,120,scrollable:find.byType(Scrollable).first);
        expect(tester.widget<TextField>(finder).obscureText,isTrue);
      }
      await tester.pumpWidget(const SizedBox());
    }
  });
}
