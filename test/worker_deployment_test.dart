import 'dart:convert';

import 'package:auralis/sync/worker_deployment.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

WorkerDeploymentConfig _config(String url) => WorkerDeploymentConfig(
  name: 'auralis',
  accountId: '0' * 32,
  cloudflareToken: 'cloudflare-test-token',
  databaseUrl: url,
  databaseToken: 'turso-test-token',
  jwtSecret: 'a' * 43,
  bootstrapCode: 'b' * 43,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('accepts standard and regional Turso database hostnames', () {
    for (final host in [
      'music-owner.turso.io',
      'music-owner.aws-ap-south-1.turso.io',
      'music-owner.ap-south-1.aws.turso.io',
    ]) {
      final config = _config('  libsql://$host/  ');
      expect(config.database, Uri.https(host, '/v2/pipeline'));
      expect(config.database.origin, 'https://$host');
    }
  });

  test('rejects URLs that could misdirect a Turso database token', () {
    for (final url in [
      'libsql://turso.io',
      'libsql://not-turso.io',
      'libsql://music.turso.io.example.com',
      'libsql://music.turso.io@example.com',
      'libsql://credentials@music.turso.io',
      'libsql://music..turso.io',
      'libsql://-music.turso.io',
      'libsql://music-.turso.io',
      'libsql://music_owner.turso.io',
      'libsql://${'a' * 64}.turso.io',
      'libsql://music.turso.io:8443',
      'libsql://music.turso.io/v2/pipeline',
      'libsql://music.turso.io?tls=0',
      'libsql://music.turso.io#fragment',
      'http://music.turso.io',
    ]) {
      expect(
        () => _config(url),
        throwsA(isA<WorkerDeploymentException>()),
        reason: url,
      );
    }
  });

  test(
    'uses the regional hostname for the database and Worker binding',
    () async {
      const host = 'music-owner.aws-ap-south-1.turso.io';
      final manifest = jsonDecode(
        await rootBundle.loadString('assets/worker/manifest.json'),
      ) as Map<String, dynamic>;
      final version = manifest['version'] as String;
      final service = _Deployment(version);
      final stages = <WorkerDeploymentStage>[];
      final deployed = await service.deploy(
        _config('libsql://$host'),
        appVersion: version,
        onProgress: stages.add,
      );

      expect(service.pipeline, Uri.https(host, '/v2/pipeline'));
      expect(service.databaseBinding, 'https://$host');
      expect(deployed, Uri.https('auralis.example.workers.dev'));
      expect(stages, WorkerDeploymentStage.values);
    },
  );

  test('updates an existing Worker in place with the original secrets and namespace', () async {
    final manifest = jsonDecode(
      await rootBundle.loadString('assets/worker/manifest.json'),
    );
    final version = manifest['version'] as String;
    final backend = Uri.https('auralis.example.workers.dev');
    final service = _Upgrade(version);
    final target = _config('libsql://music-owner.turso.io')
        .updateTarget(backend);
    var verified = false;
    await service.update(
      target,
      appVersion: version,
      onProgress: (_) {},
      onVerified: () async => verified = true,
    );
    expect(verified, isTrue);
    expect(service.puts, 1);
    expect(service.metadata?['migrations'], isNull);
    expect(service.metadata?['keep_bindings'], contains('secret_text'));
    final bindings = service.metadata?['bindings'] as List;
    expect(bindings.singleWhere((item) => item['name'] == 'SYNC_HUB'), {
      'type': 'durable_object_namespace',
      'name': 'SYNC_HUB',
      'class_name': 'SyncHub',
    });
    expect(bindings.where((item) => item['type'] == 'secret_text'), isEmpty);
    expect(bindings.singleWhere((item) => item['name'] == 'EXTRA_RESOURCE'), {
      'type': 'inherit',
      'name': 'EXTRA_RESOURCE',
    });
    await service.update(target, appVersion: version, onProgress: (_) {});
    expect(service.puts, 1);
  });
}

class _Deployment extends WorkerDeploymentService {
  _Deployment(this.version);
  final String version;
  Uri? pipeline;
  Object? databaseBinding;

  @override
  Future<(int, Map<String, dynamic>)> requestJson(
    String method,
    Uri url, {
    String? token,
    String? payload,
    String contentType = 'application/json',
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (url.path == '/v2/pipeline') {
      expect(method, 'POST');
      expect(token, 'turso-test-token');
      pipeline = url;
      final data = jsonDecode(payload!) as Map<String, dynamic>;
      final requests = data['requests'] as List<dynamic>;
      final batch =
          (requests.first as Map<String, dynamic>)['batch']
              as Map<String, dynamic>;
      final steps = (batch['steps'] as List<dynamic>).length;
      return (
        200,
        {
          'results': [
            {
              'response': {
                'result': {
                  'step_results': List.filled(steps, {}),
                  'step_errors': List.filled(steps, null),
                },
              },
            },
          ],
        },
      );
    }

    if (url.path == '/health') {
      return (
        200,
        {
          'service': 'auralis-sync',
          'workerVersion': version,
          'ok': true,
          'configured': true,
          'registrationMode': 'first-user',
          'databaseReachable': true,
          'schemaReady': true,
          'realtimeSyncAvailable': true,
        },
      );
    }

    expect(url.host, 'api.cloudflare.com');
    expect(token, 'cloudflare-test-token');
    if (url.path.endsWith('/settings')) {
      return (
        404,
        {
          'errors': [
            {'code': 10007},
          ],
        },
      );
    }
    if (method == 'PUT') {
      final parts = payload!.split('\r\n\r\n');
      final metadata = jsonDecode(parts[1].split('\r\n').first) as Map;
      final bindings = (metadata['bindings'] as List).cast<Map>();
      databaseBinding = bindings.singleWhere(
        (binding) => binding['name'] == 'TURSO_DATABASE_URL',
      )['text'];
    }
    return (
      200,
      {
        'success': true,
        'result': {'subdomain': 'example'},
      },
    );
  }
}

class _Upgrade extends WorkerDeploymentService {
  _Upgrade(this.version);
  final String version;
  int puts = 0;
  Map<String, dynamic>? metadata;

  @override
  Future<(int, Map<String, dynamic>)> requestJson(
    String method,
    Uri url, {
    String? token,
    String? payload,
    String contentType = 'application/json',
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (url.path == '/health') {
      expect(token, isNull);
      return (
        200,
        {
          'service': 'auralis-sync',
          'ok': true,
          'configured': true,
          'registrationMode': 'first-user',
          'databaseReachable': true,
          'schemaReady': true,
          'realtimeSyncAvailable': true,
          'workerVersion': version,
        },
      );
    }
    expect(url.host, 'api.cloudflare.com');
    if (url.path.endsWith('/workers/subdomain')) {
      return (
        200,
        {
          'success': true,
          'result': {'subdomain': 'example'},
        },
      );
    }
    if (url.path.endsWith('/settings')) {
      return (
        200,
        {
          'success': true,
          'result': {
            'bindings': [
              {
                'type': 'plain_text',
                'name': 'AURALIS_WORKER_VERSION',
                'text': puts == 0 ? '0.1.384' : version,
              },
              {
                'type': 'durable_object_namespace',
                'name': 'SYNC_HUB',
                'class_name': 'SyncHub',
              },
              {'type': 'kv_namespace', 'name': 'EXTRA_RESOURCE'},
              for (final name in [
                'TURSO_DATABASE_URL',
                'TURSO_AUTH_TOKEN',
                'JWT_SECRET',
                'OWNER_BOOTSTRAP_CODE',
              ])
                {'type': 'secret_text', 'name': name},
            ],
          },
        },
      );
    }
    expect(method, 'PUT');
    expect(url.path, endsWith('/workers/scripts/auralis'));
    expect(url.queryParameters['bindings_inherit'], 'strict');
    puts++;
    metadata = jsonDecode(
      payload!.split('\r\n\r\n')[1].split('\r\n').first,
    ) as Map<String, dynamic>;
    return (200, {'success': true});
  }
}
