import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../release_notes.dart' show currentReleaseVersion;

const currentSyncWorkerVersion = currentReleaseVersion;

class SyncDeploymentConfig {
  SyncDeploymentConfig({
    required String worker,
    required String account,
    required String cloudflareToken,
    required String database,
    required String databaseToken,
    required String key,
    this.automatic = true,
  }) : worker = worker.trim().toLowerCase(),
       account = account.trim(),
       cloudflareToken = cloudflareToken.trim(),
       database = database.trim(),
       databaseToken = databaseToken.trim(),
       key = key.trim();
  final bool automatic;
  factory SyncDeploymentConfig.fromJson(Map<String, dynamic> p) =>
      SyncDeploymentConfig(
        worker: p['worker'] as String? ?? '',
        account: p['account'] as String? ?? '',
        cloudflareToken: p['cloudflareToken'] as String? ?? '',
        database: p['database'] as String? ?? '',
        databaseToken: p['databaseToken'] as String? ?? '',
        key: p['key'] as String? ?? '',
        automatic: p['automatic'] != false,
      );
  final String worker, account, cloudflareToken, database, databaseToken, key;
  String databaseHttp() {
    final normalized = database.replaceFirst(
      RegExp(r'^(libsql|turso)://'),
      'https://',
    );
    // Include regional Turso labels; check before Uri removes explicit port 443.
    if (!RegExp(
      r'^https://(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+turso\.io/?$',
    ).hasMatch(normalized)) {
      throw const FormatException(
        'Enter your Turso database URL, such as libsql://auralis-yourname.turso.io.',
      );
    }
    return Uri.parse(normalized).origin;
  }

  void validateWorkerTarget() {
    if (!RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$').hasMatch(worker)) {
      throw const FormatException(
        'Use 1–63 lowercase letters, numbers or dashes for the Worker name.',
      );
    }
    if (!RegExp(r'^[a-fA-F0-9]{32}$').hasMatch(account)) {
      throw const FormatException(
        'Enter your 32-character Cloudflare Account ID.',
      );
    }
    if (cloudflareToken.isEmpty || cloudflareToken.contains(RegExp(r'\s'))) {
      throw const FormatException('Enter your Cloudflare API token.');
    }
  }

  void validate() {
    validateWorkerTarget();
    if (databaseToken.isEmpty || databaseToken.contains(RegExp(r'\s'))) {
      throw const FormatException('Enter your Turso database token.');
    }
    databaseHttp();
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(key)) {
      throw const FormatException('Use a 64-character private sync key.');
    }
  }

  Map<String, dynamic> toJson() => {
    'worker': worker,
    'account': account,
    'cloudflareToken': cloudflareToken,
    'database': database,
    'databaseToken': databaseToken,
    'key': key,
    'automatic': automatic,
  };
}

class SyncDeployment {
  SyncDeployment({
    HttpClient? client,
    Future<String> Function(String)? loadAsset,
    this.version = currentSyncWorkerVersion,
  }) : _client =
           client ??
           (HttpClient()..connectionTimeout = const Duration(seconds: 15)),
       _asset = loadAsset ?? rootBundle.loadString;
  final HttpClient _client;
  final Future<String> Function(String) _asset;
  final String version;

  bool updateAvailable(Object? deployedVersion) {
    final pattern = RegExp(r'^\d+\.\d+\.\d+$');
    if (deployedVersion is! String ||
        !pattern.hasMatch(deployedVersion) ||
        !pattern.hasMatch(version)) {
      return false;
    }
    final bundled = version.split('.').map(int.tryParse).toList();
    final deployed = deployedVersion.split('.').map(int.tryParse).toList();
    for (var i = 0; i < bundled.length; i++) {
      final local = bundled[i], remote = deployed[i];
      if (local == null || remote == null) return false;
      if (local != remote) return local > remote;
    }
    return false;
  }

  void close() => _client.close(force: true);
  Future<(int, Map<String, dynamic>)> _request(
    String method,
    Uri url, {
    String? token,
    List<int>? bytes,
    String contentType = 'application/json',
  }) async {
    final service = switch (url.host) {
      'api.cloudflare.com' => 'Cloudflare',
      final host when host.endsWith('.turso.io') => 'Turso',
      _ => 'the Sync Worker',
    };
    var retry = method == 'GET' && url.host == 'api.cloudflare.com';
    while (true) {
      try {
        final (status, body) = await _requestOnce(
          method,
          url,
          token: token,
          bytes: bytes,
          contentType: contentType,
        );
        if (retry && (status == 502 || status == 503 || status == 504)) {
          retry = false;
          continue;
        }
        if (body == null) {
          throw FormatException(
            '$service returned an unreadable response (HTTP $status).',
          );
        }
        return (status, body);
      } catch (failure) {
        final message = switch (failure) {
          TimeoutException() => 'The request to $service timed out.',
          SocketException() || HttpException() =>
            'Could not reach $service. Check your connection and retry.',
          TlsException() => 'Could not establish a secure connection to $service.',
          _ => null,
        };
        if (message == null) rethrow;
        if (!retry || failure is TlsException) throw FormatException(message);
        retry = false;
      }
    }
  }

  Future<(int, Map<String, dynamic>?)> _requestOnce(
    String method,
    Uri url, {
    required String? token,
    required List<int>? bytes,
    required String contentType,
  }) async {
    final request = await _client
        .openUrl(method, url)
        .timeout(const Duration(seconds: 20));
    request.followRedirects = false;
    if (token != null) request.headers.set('Authorization', 'Bearer $token');
    if (bytes != null) {
      request.headers.set('Content-Type', contentType);
      request.add(bytes);
    }
    final response = await request.close().timeout(const Duration(seconds: 20));
    final output = <int>[];
    await for (final chunk in response.timeout(const Duration(seconds: 20))) {
      if (output.length + chunk.length > 4 * 1024 * 1024) {
        throw const FormatException('Deployment response is too large.');
      }
      output.addAll(chunk);
    }
    try {
      final decoded = jsonDecode(utf8.decode(output));
      return (response.statusCode, decoded is Map<String, dynamic> ? decoded : null);
    } on FormatException {
      return (response.statusCode, null);
    }
  }

  FormatException _cloudflareFailure(int status) {
    final message = status == 401 || status == 403
        ? 'Cloudflare denied access (HTTP $status). Check the API token and its access to this account.'
        : 'Cloudflare request failed (HTTP $status).';
    return FormatException(message);
  }

  Future<Map<String, dynamic>> _cf(
    SyncDeploymentConfig c,
    String method,
    String path, {
    Map<String, dynamic>? data,
  }) async {
    final (status, body) = await _request(
      method,
      Uri.parse(
        'https://api.cloudflare.com/client/v4/accounts/${c.account}/$path',
      ),
      token: c.cloudflareToken,
      bytes: data == null ? null : utf8.encode(jsonEncode(data)),
    );
    if (status < 200 || status >= 300 || body['success'] != true) {
      throw _cloudflareFailure(status);
    }
    return body;
  }

  Future<void> _verify(String url, String key, {bool turso = false}) async {
    final (status, health) = await _request('GET', Uri.parse('$url/health'));
    if (status != 200 ||
        health['service'] != 'auralis-sync' ||
        health['configured'] != true ||
        (turso &&
            (health['backend'] != 'turso' || health['version'] != version))) {
      throw const FormatException('The Auralis sync service is not ready.');
    }
    if (health['accounts'] == true) {
      final (code, info) = await _request(
        'GET',
        Uri.parse('$url/v1/info'),
        token: key,
      );
      if (code != 200 || info['service'] != 'auralis-sync') {
        throw const FormatException('Could not verify Worker ownership.');
      }
      return;
    }
    final (syncStatus, data) = await _request(
      'POST',
      Uri.parse('$url/v1/sync'),
      token: key,
      bytes: utf8.encode('{"cursor":0,"ops":{}}'),
    );
    if (syncStatus != 200 ||
        data['records'] is! Map ||
        data['cursor'] is! int) {
      throw const FormatException(
        'Could not verify the sync key and database.',
      );
    }
  }

  Future<String> _workerUrl(SyncDeploymentConfig c) async {
    final account = await _cf(c, 'GET', 'workers/subdomain');
    final subdomain = (account['result'] as Map?)?['subdomain'];
    if (subdomain is! String || !RegExp(r'^[a-z0-9-]+$').hasMatch(subdomain)) {
      throw const FormatException(
        'Create your workers.dev subdomain in Cloudflare Workers & Pages first.',
      );
    }
    return 'https://${c.worker}.$subdomain.workers.dev';
  }

  Future<Map<String, dynamic>?> _workerSettings(SyncDeploymentConfig c) async {
    final (status, settings) = await _request(
      'GET',
      Uri.parse(
        'https://api.cloudflare.com/client/v4/accounts/${c.account}/workers/scripts/${c.worker}/settings',
      ),
      token: c.cloudflareToken,
    );
    if (status == 404) return null;
    if (status != 200 || settings['success'] != true) {
      throw _cloudflareFailure(status);
    }
    return settings;
  }

  Future<void> checkNewWorker(SyncDeploymentConfig c) async {
    c.validateWorkerTarget();
    await _workerUrl(c);
    if (await _workerSettings(c) != null) {
      throw const FormatException(
        'This Worker already exists. Enter its original JWT secret or sign in as its administrator to recover saved deployment values.',
      );
    }
  }

  Future<String> deploy(
    SyncDeploymentConfig c,
    void Function(String) progress, {
    String? updateEndpoint,
  }) async {
    c.validate();
    progress('Checking Cloudflare…');
    final url = await _workerUrl(c), path = 'workers/scripts/${c.worker}';
    if (updateEndpoint != null && url != updateEndpoint) {
      throw const FormatException(
        'The saved deployment points to a different Worker. Check the deployment settings.',
      );
    }
    final settings = await _workerSettings(c);
    final existing = settings != null;
    if (!existing && updateEndpoint != null) {
      throw const FormatException('The linked Worker could not be found.');
    }
    if (settings != null) {
      final bindings = (settings['result'] as Map?)?['bindings'];
      if (bindings is! List ||
          !bindings.any(
            (b) =>
                b is Map &&
                b['name'] == 'ROOM' &&
                b['class_name'] == 'AuralisRoom',
          )) {
        throw const FormatException(
          'That Worker name belongs to another service. Choose a new name.',
        );
      }
      final database = bindings
          .whereType<Map>()
          .where((b) => b['name'] == 'TURSO_DATABASE_URL')
          .toList();
      if (database.length != 1 || database.single['text'] != c.databaseHttp()) {
        throw const FormatException(
          'Use a new Worker name for a different database or an older sync service. Existing cloud data is kept.',
        );
      }
      final (authStatus, identity) = await _request(
        'GET',
        Uri.parse('$url/v1/info'),
        token: c.key,
      );
      if (authStatus != 200 || identity['service'] != 'auralis-sync') {
        throw const FormatException(
          'Use this service’s existing private sync key when redeploying.',
        );
      }
      if (identity['version'] case final String live
          when updateEndpoint != null) {
        if (live == version) return url;
        if (!updateAvailable(live)) {
          throw const FormatException(
            'The linked Worker requires a newer version of Auralis to update.',
          );
        }
      }
    }
    progress('Preparing Turso database…');
    final schema = await _asset('cloud/worker/schema.sql');
    final statements = schema
        .split(';')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty);
    final (dbStatus, db) = await _request(
      'POST',
      Uri.parse('${c.databaseHttp()}/v2/pipeline'),
      token: c.databaseToken,
      bytes: utf8.encode(
        jsonEncode({
          'requests': [
            for (final sql in statements)
              {
                'type': 'execute',
                'stmt': {'sql': sql},
              },
            {'type': 'close'},
          ],
        }),
      ),
    );
    final results = db['results'];
    if (dbStatus != 200 ||
        results is! List ||
        results.length != statements.length + 1 ||
        results.any((r) => r is! Map || r['type'] != 'ok')) {
      throw const FormatException(
        'Could not prepare Turso. Check the database URL and write token.',
      );
    }
    progress('Deploying Auralis Worker…');
    final metadata = <String, dynamic>{
      'main_module': 'worker.mjs',
      'compatibility_date': '2026-10-01',
      if (!existing)
        'migrations': {
          'new_tag': 'v1',
          'new_sqlite_classes': ['AuralisRoom'],
        },
      'bindings': [
        {
          'type': 'durable_object_namespace',
          'name': 'ROOM',
          'class_name': 'AuralisRoom',
        },
        {'type': 'plain_text', 'name': 'AURALIS_VERSION', 'text': version},
        {
          'type': 'plain_text',
          'name': 'TURSO_DATABASE_URL',
          'text': c.databaseHttp(),
        },
        {
          'type': 'secret_text',
          'name': 'TURSO_AUTH_TOKEN',
          'text': c.databaseToken,
        },
        {'type': 'secret_text', 'name': 'AURALIS_SYNC_KEY', 'text': c.key},
        {'type': 'secret_text', 'name': 'JWT_SECRET', 'text': c.key},
      ],
    };
    final boundary = 'auralis-${DateTime.now().microsecondsSinceEpoch}';
    final body = StringBuffer();
    void part(String name, String type, String value, {bool file = false}) {
      body.write(
        '--$boundary\r\nContent-Disposition: form-data; name="$name"${file ? '; filename="$name"' : ''}\r\nContent-Type: $type\r\n\r\n$value\r\n',
      );
    }

    part('metadata', 'application/json', jsonEncode(metadata));
    for (final name in ['worker.mjs', 'turso.mjs', 'accounts.mjs']) {
      part(
        name,
        'application/javascript+module',
        await _asset('cloud/worker/$name'),
        file: true,
      );
    }
    body.write('--$boundary--\r\n');
    final (uploadStatus, uploaded) = await _request(
      'PUT',
      Uri.parse(
        'https://api.cloudflare.com/client/v4/accounts/${c.account}/$path',
      ),
      token: c.cloudflareToken,
      contentType: 'multipart/form-data; boundary=$boundary',
      bytes: utf8.encode(body.toString()),
    );
    if (uploadStatus < 200 ||
        uploadStatus >= 300 ||
        uploaded['success'] != true) {
      throw FormatException(
        'Worker upload failed (HTTP $uploadStatus). Check Workers Scripts Edit permissions and retry.',
      );
    }
    await _cf(
      c,
      'POST',
      '$path/subdomain',
      data: {'enabled': true, 'previews_enabled': false},
    );
    progress('Checking deployed service…');
    for (var attempt = 0; attempt < 6; attempt++) {
      try {
        await _verify(url, c.key, turso: true);
        if (updateEndpoint != null) return url;
        final (_, health) = await _request('GET', Uri.parse('$url/health'));
        if (health['accounts'] == true) {
          final (saved, _) = await _request(
            'PUT',
            Uri.parse('$url/v1/bootstrap/deployment'),
            token: c.key,
            bytes: utf8.encode(jsonEncode(c.toJson())),
          );
          if (saved != 200) {
            throw const FormatException(
              'Could not save owner recovery credentials. Retry with the same JWT secret.',
            );
          }
        }
        return url;
      } catch (_) {
        if (attempt == 5) rethrow;
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    }
    throw const FormatException(
      'Deployment health check failed. Retry deployment.',
    );
  }
}
