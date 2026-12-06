import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../release_notes.dart' show currentReleaseVersion;

const currentSyncWorkerVersion = currentReleaseVersion;
final _workerVersionPattern = RegExp(r'^\d+\.\d+\.\d+$');

class _DeploymentConnectionFailure extends FormatException {
  const _DeploymentConnectionFailure(super.message);
}

class _DeploymentResponseFailure extends FormatException {
  const _DeploymentResponseFailure(this.status, super.message);

  final int status;
}

bool _publicWorkerUnavailable(int status) => status == 404 || status >= 500;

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
    if (deployedVersion is! String ||
        !_workerVersionPattern.hasMatch(deployedVersion) ||
        !_workerVersionPattern.hasMatch(version)) {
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
          throw _DeploymentResponseFailure(
            status,
            '$service returned an unreadable response (HTTP $status).',
          );
        }
        return (status, body);
      } catch (failure) {
        final message = switch (failure) {
          TimeoutException() => 'The request to $service timed out.',
          SocketException() || HttpException() =>
            'Could not reach $service. Check your connection and retry.',
          TlsException() =>
            'Could not establish a secure connection to $service.',
          _ => null,
        };
        if (message == null) rethrow;
        if (!retry || failure is TlsException) {
          if (failure is TlsException) throw FormatException(message);
          throw _DeploymentConnectionFailure(message);
        }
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
      request.contentLength = bytes.length;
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
      return (
        response.statusCode,
        decoded is Map<String, dynamic> ? decoded : null,
      );
    } on FormatException {
      return (response.statusCode, null);
    }
  }

  FormatException _cloudflareFailure(
    int status,
    Map<String, dynamic> body,
    String operation,
  ) {
    final errors = body['errors'];
    final codes = errors is List
        ? errors.whereType<Map>().map((error) => error['code']).whereType<int>()
        : const <int>[];
    final details = codes.isEmpty
        ? 'HTTP $status'
        : 'HTTP $status, API ${codes.join(', ')}';
    final message = status == 401 || status == 403
        ? 'Cloudflare denied access ($details) while $operation. Check the API token and its access to this account.'
        : 'Cloudflare failed while $operation ($details).';
    return FormatException(message);
  }

  Future<Map<String, dynamic>> _cf(
    SyncDeploymentConfig c,
    String method,
    String path, {
    required String operation,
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
      throw _cloudflareFailure(status, body, operation);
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
    final account = await _cf(
      c,
      'GET',
      'workers/subdomain',
      operation: 'looking up your workers.dev subdomain',
    );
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
      throw _cloudflareFailure(status, settings, 'reading Worker bindings');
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

  Future<void> verifyCustomDomain(
    SyncDeploymentConfig c,
    String linkedUrl,
    String endpoint,
  ) async {
    c.validateWorkerTarget();
    if (await _workerUrl(c) != linkedUrl) {
      throw const FormatException(
        'The saved deployment points to a different Worker.',
      );
    }
    await _checkCustomDomain(c, endpoint);
  }

  Future<void> _checkCustomDomain(
    SyncDeploymentConfig c,
    String endpoint,
  ) async {
    final address = Uri.tryParse(endpoint);
    if (address == null ||
        address.scheme != 'https' ||
        address.host.isEmpty ||
        address.origin != endpoint) {
      throw const FormatException('Enter the HTTPS custom domain without a path.');
    }
    final host = address.host;
    final query = Uri(queryParameters: {'hostname': host, 'service': c.worker})
        .query;
    final response = await _cf(
      c,
      'GET',
      'workers/domains?$query',
      operation: 'verifying the custom domain',
    );
    final domains = response['result'];
    if (domains is! List ||
        !domains.whereType<Map>().any(
          (domain) =>
              domain['hostname'] == host &&
              domain['service'] == c.worker &&
              domain['enabled'] == true,
        )) {
      throw const FormatException(
        'Add this custom domain to the linked Worker in Cloudflare first.',
      );
    }
  }

  Future<String?> _liveVersion(
    String url,
    String key, {
    required bool allowOffline,
  }) async {
    try {
      final (status, info) = await _request(
        'GET',
        Uri.parse('$url/v1/info'),
        token: key,
      );
      if (allowOffline && _publicWorkerUnavailable(status)) return null;
      if (status == 200 && info['service'] == 'auralis-sync') {
        return info['version'] is String ? info['version'] as String : '';
      }
      throw const FormatException(
        'Use this service’s existing private sync key when redeploying.',
      );
    } on _DeploymentConnectionFailure {
      if (allowOffline) return null;
      rethrow;
    } on _DeploymentResponseFailure catch (failure) {
      if (allowOffline && _publicWorkerUnavailable(failure.status)) return null;
      rethrow;
    }
  }

  Future<void> _enablePublicUrl(SyncDeploymentConfig c, String path) => _cf(
    c,
    'POST',
    '$path/subdomain',
    operation: 'enabling the Worker URL',
    data: {'enabled': true, 'previews_enabled': false},
  );

  Future<String> deploy(
    SyncDeploymentConfig c,
    void Function(String) progress, {
    String? updateEndpoint,
    String? serviceEndpoint,
  }) async {
    c.validate();
    progress('Checking Cloudflare…');
    final workerUrl = await _workerUrl(c), path = 'workers/scripts/${c.worker}';
    if (updateEndpoint != null && workerUrl != updateEndpoint) {
      throw const FormatException(
        'The saved deployment points to a different Worker. Check the deployment settings.',
      );
    }
    final settings = await _workerSettings(c);
    final existing = settings != null;
    if (!existing && updateEndpoint != null) {
      throw const FormatException('The linked Worker could not be found.');
    }
    final url = serviceEndpoint ?? workerUrl;
    if (url != workerUrl) await _checkCustomDomain(c, url);
    final bindings = <String, Map>{};
    if (settings != null) {
      final liveBindings = (settings['result'] as Map?)?['bindings'];
      if (liveBindings is List) {
        for (final binding in liveBindings.whereType<Map>()) {
          if (binding['name'] case final String name) bindings[name] = binding;
        }
      }
      final room = bindings['ROOM'];
      final roomScript = room?['script_name'];
      if (room?['class_name'] != 'AuralisRoom' ||
          (roomScript is String &&
              roomScript.isNotEmpty &&
              roomScript != c.worker)) {
        throw const FormatException(
          'That Worker name belongs to another service. Choose a new name.',
        );
      }
      if (bindings['TURSO_DATABASE_URL']?['text'] != c.databaseHttp()) {
        throw const FormatException(
          'Use a new Worker name for a different database or an older sync service. Existing cloud data is kept.',
        );
      }

      final automatic = updateEndpoint != null;
      final reportedVersion = bindings['AURALIS_VERSION']?['text'];
      final cloudVersion =
          reportedVersion is String &&
              _workerVersionPattern.hasMatch(reportedVersion)
          ? reportedVersion
          : null;
      // A linked Worker can be unreachable while Cloudflare still manages it.
      // Only the automatic update may fall back to the authenticated bindings.
      final liveVersion = await _liveVersion(
        url,
        c.key,
        allowOffline: automatic && cloudVersion != null,
      );
      if (automatic) {
        final versions = [
          ?cloudVersion,
          if (liveVersion != null &&
              _workerVersionPattern.hasMatch(liveVersion))
            liveVersion,
        ];
        if (versions.isEmpty) {
          throw const FormatException(
            'Could not determine the linked Worker version.',
          );
        }
        if (versions.any(
          (value) => value != version && !updateAvailable(value),
        )) {
          throw const FormatException(
            'The linked Worker requires a newer version of Auralis to update.',
          );
        }
        if (versions.contains(version)) {
          if (liveVersion == null && url == workerUrl) {
            final route = await _cf(
              c,
              'GET',
              '$path/subdomain',
              operation: 'checking the Worker URL',
            );
            if ((route['result'] as Map?)?['enabled'] == false) {
              progress('Restoring the Worker URL…');
              await _enablePublicUrl(c, path);
            }
          }
          progress('Checking deployed service…');
          await _verifyDeployment(url, c, automatic: true);
          return workerUrl;
        }
        if ([
          'AURALIS_SYNC_KEY',
          'JWT_SECRET',
          'TURSO_AUTH_TOKEN',
        ].any((name) => bindings[name]?['type'] != 'secret_text')) {
          throw const FormatException(
            'The Worker is missing required secrets. Check the saved values in Deploy Database and deploy manually.',
          );
        }
      }
    }

    if (updateEndpoint == null) {
      progress('Preparing Turso database…');
      await _prepareDatabase(c);
    }
    progress('Deploying Auralis Worker…');
    // Automatic updates replace code and its version marker. Cloudflare copies
    // the existing storage bindings and secrets without reading their values.
    await _upload(
      c,
      path,
      existing: existing,
      inherit: updateEndpoint == null ? null : bindings.keys,
    );
    if (url == workerUrl) await _enablePublicUrl(c, path);
    progress('Checking deployed service…');
    await _verifyDeployment(url, c, automatic: updateEndpoint != null);
    return workerUrl;
  }

  Future<void> _prepareDatabase(SyncDeploymentConfig c) async {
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
  }

  Future<void> _upload(
    SyncDeploymentConfig c,
    String path, {
    required bool existing,
    Iterable<String>? inherit,
  }) async {
    final metadata = <String, dynamic>{
      'main_module': 'worker.mjs',
      'compatibility_date': '2026-10-01',
      if (!existing)
        'migrations': {
          'new_tag': 'v1',
          'new_sqlite_classes': ['AuralisRoom'],
        },
      'bindings': [
        {'type': 'plain_text', 'name': 'AURALIS_VERSION', 'text': version},
        if (inherit != null)
          for (final name in inherit)
            if (name != 'AURALIS_VERSION') {'type': 'inherit', 'name': name},
        if (inherit == null) ...[
          {
            'type': 'durable_object_namespace',
            'name': 'ROOM',
            'class_name': 'AuralisRoom',
          },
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
        'https://api.cloudflare.com/client/v4/accounts/${c.account}/$path${inherit == null ? '' : '?bindings_inherit=strict'}',
      ),
      token: c.cloudflareToken,
      contentType: 'multipart/form-data; boundary=$boundary',
      bytes: utf8.encode(body.toString()),
    );
    if (uploadStatus < 200 ||
        uploadStatus >= 300 ||
        uploaded['success'] != true) {
      throw _cloudflareFailure(uploadStatus, uploaded, 'uploading the Worker');
    }
  }

  Future<void> _verifyDeployment(
    String url,
    SyncDeploymentConfig c, {
    required bool automatic,
  }) async {
    for (var attempt = 0; attempt < 6; attempt++) {
      try {
        await _verify(url, c.key, turso: true);
        if (automatic) return;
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
        return;
      } catch (_) {
        if (attempt == 5) rethrow;
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    }
  }
}
