import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

enum WorkerDeploymentStage {
  checkingAccount('Checking Cloudflare account'),
  preparingDatabase('Preparing Turso database'),
  uploadingWorker('Uploading Worker'),
  enablingRoute('Enabling Worker URL'),
  checkingHealth('Checking Worker health');

  const WorkerDeploymentStage(this.label);
  final String label;
}

class WorkerDeploymentException implements Exception {
  const WorkerDeploymentException(this.message);
  final String message;
}

class WorkerDeploymentConfig {
  WorkerDeploymentConfig({
    required String name,
    required String accountId,
    required String cloudflareToken,
    required String databaseUrl,
    required String databaseToken,
    required this.jwtSecret,
    required this.bootstrapCode,
  }) : name = name.trim(),
       accountId = accountId.trim().toLowerCase(),
       cloudflareToken = cloudflareToken.trim(),
       databaseToken = databaseToken.trim(),
       database = _databaseUri(databaseUrl) {
    if (!_dnsLabel.hasMatch(this.name)) {
      throw const WorkerDeploymentException(
        'Use a Worker name with 1–63 lowercase letters, digits, or hyphens.',
      );
    }
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(this.accountId)) {
      throw const WorkerDeploymentException(
        'Enter a 32-character Cloudflare account ID.',
      );
    }
    if (!_token.hasMatch(this.cloudflareToken) ||
        !_token.hasMatch(this.databaseToken)) {
      throw const WorkerDeploymentException(
        'Enter valid Cloudflare and Turso API tokens.',
      );
    }
    if (!_generatedSecret.hasMatch(jwtSecret) ||
        !_generatedSecret.hasMatch(bootstrapCode) ||
        jwtSecret == bootstrapCode) {
      throw const WorkerDeploymentException(
        'Generate fresh Worker secrets and try again.',
      );
    }
  }

  final String name, accountId, cloudflareToken, databaseToken;

  WorkerUpdateTarget updateTarget(Uri backend) => WorkerUpdateTarget(
    backend: backend,
    name: name,
    accountId: accountId,
    token: cloudflareToken,
  );
  final String jwtSecret, bootstrapCode;
  final Uri database;

  static final _dnsLabel = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
  static final _token = RegExp(r'^[A-Za-z0-9_.-]{12,4096}$');
  static final _generatedSecret = RegExp(r'^[A-Za-z0-9_-]{43}$');

  static String generateSecret() {
    final random = Random.secure();
    return base64UrlEncode(List<int>.generate(32, (_) => random.nextInt(256)))
        .replaceAll('=', '');
  }

  static Uri _databaseUri(String input) {
    final uri = Uri.tryParse(input.trim());
    if (uri == null ||
        uri.scheme != 'libsql' ||
        !uri.host.endsWith('.turso.io') ||
        uri.host.length > 253 ||
        !uri.host.split('.').every(_dnsLabel.hasMatch) ||
        uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const WorkerDeploymentException(
        'Enter a libsql:// database URL from Turso.',
      );
    }
    return Uri.https(uri.host, '/v2/pipeline');
  }

  // The public marker is a one-way proof of the exact in-memory deployment.
  String get deploymentId => sha256
      .convert(
        utf8.encode(
          'auralis-deployment-v1:$accountId:$name:${database.host}:$jwtSecret',
        ),
      )
      .toString();
}

class WorkerUpdateTarget {
  WorkerUpdateTarget({
    required this.backend,
    required String accountId,
    required String name,
    required String token,
  }) : accountId = accountId.trim().toLowerCase(),
       name = name.trim(),
       token = token.trim() {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(this.accountId) ||
        !WorkerDeploymentConfig._dnsLabel.hasMatch(this.name) ||
        !WorkerDeploymentConfig._token.hasMatch(this.token)) {
      throw const WorkerDeploymentException(
        'Check the Cloudflare account ID, Worker name and API token.',
      );
    }
  }

  factory WorkerUpdateTarget.stored(Map<String, dynamic> data) =>
      WorkerUpdateTarget(
        backend: WorkerDeploymentService.backendUri(data['backend'] as String),
        name: data['name'] as String,
        accountId: data['accountId'] as String,
        token: data['token'] as String,
      );

  final Uri backend;
  final String accountId, name, token;

  Map<String, dynamic> toJson() => {
    'backend': backend.origin,
    'accountId': accountId,
    'name': name,
    'token': token,
  };
}

class WorkerDeploymentService {
  WorkerDeploymentService({AssetBundle? assets})
    : _assets = assets ?? rootBundle;

  final AssetBundle _assets;

  static Uri backendUri(String input) {
    final url = Uri.tryParse(input.trim());
    if (url == null ||
        url.scheme != 'https' ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        url.hasPort && url.port != 443 ||
        url.hasQuery ||
        url.hasFragment ||
        (url.path.isNotEmpty && url.path != '/')) {
      throw const WorkerDeploymentException(
        'Enter the Worker’s HTTPS URL without a path.',
      );
    }
    return Uri.https(url.host);
  }

  Future<String> checkHealth(Uri url) async {
    final (status, data) = await requestJson(
      'GET',
      url.replace(path: '/health'),
    );
    if (data['service'] != 'auralis-sync') {
      throw const WorkerDeploymentException(
        'This URL did not identify itself as an Auralis Sync Worker.',
      );
    }
    if (status != 200 ||
        data['ok'] != true ||
        data['configured'] != true ||
        data['registrationMode'] != 'first-user' ||
        data['databaseReachable'] != true ||
        data['schemaReady'] != true ||
        data['realtimeSyncAvailable'] != true) {
      throw const WorkerDeploymentException(
        'The Worker is online but its database or realtime setup is incomplete.',
      );
    }
    final version = data['workerVersion'];
    if (version is! String || !RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version)) {
      throw const WorkerDeploymentException(
        'The Worker did not report a valid version.',
      );
    }
    return version;
  }

  Future<void> createOwner(
    Uri url, {
    required String username,
    required String password,
    required String bootstrapCode,
  }) async {
    username = username.trim().toLowerCase();
    if (!RegExp(r'^[a-z0-9][a-z0-9._-]{1,30}[a-z0-9]$').hasMatch(username)) {
      throw const WorkerDeploymentException(
        'Use a 3–32 character username with letters, digits, dots, hyphens, or underscores.',
      );
    }
    if (password.length < 8 || password.length > 256) {
      throw const WorkerDeploymentException(
        'Use a password of 8–256 characters.',
      );
    }
    if (!WorkerDeploymentConfig._generatedSecret.hasMatch(bootstrapCode)) {
      throw const WorkerDeploymentException(
        'Enter the deployment’s owner setup code.',
      );
    }
    await checkHealth(url);
    final (status, data) = await requestJson(
      'POST',
      url.replace(path: '/v1/auth/register'),
      payload: jsonEncode({
        'username': username,
        'password': password,
        'bootstrapCode': bootstrapCode,
        'deviceId': WorkerDeploymentConfig.generateSecret(),
        'deviceName': 'Owner setup',
        'platform': Platform.isWindows ? 'windows' : 'android',
      }),
    );
    if (status != 201 || data['ok'] != true || data['isOwner'] != true) {
      throw WorkerDeploymentException(switch (data['code']) {
        'REGISTRATION_MANAGED' => 'This Worker already has an owner account.',
        'INVALID_BOOTSTRAP_CODE' =>
          'That owner setup code does not match this Worker.',
        'RATE_LIMITED' =>
          'The Worker received too many attempts. Try again later.',
        _ => 'The Worker could not create the owner account (HTTP $status).',
      });
    }
    if (data['accessToken'] case final String token) {
      try {
        await requestJson(
          'POST',
          url.replace(path: '/v1/auth/logout'),
          token: token,
        );
      } on WorkerDeploymentException {
        // The registration is committed and the setup session can expire.
      }
    }
  }

  Future<Uri> deploy(
    WorkerDeploymentConfig config, {
    required String appVersion,
    required void Function(WorkerDeploymentStage stage) onProgress,
  }) async {
    final manifest = _jsonObject(
      await _assets.loadString('assets/worker/manifest.json'),
    );
    final module = await _assets.loadString(
      'assets/worker/auralis_sync_worker.js',
    );
    final schema = await _assets.loadString('cloud/worker/schema.sql');
    final date = manifest['compatibilityDate'];
    final migration = manifest['initialMigrationTag'];
    if (manifest['version'] != appVersion ||
        date is! String ||
        migration is! String ||
        module.length < 10000 ||
        !module.contains('auralis-sync') ||
        !module.contains('SyncHub')) {
      throw const WorkerDeploymentException(
        'This build is missing the matching Worker bundle.',
      );
    }
    onProgress(WorkerDeploymentStage.checkingAccount);
    final workers = '/client/v4/accounts/${config.accountId}/workers';
    final info = await _cloudflare(config, 'GET', '$workers/subdomain');
    final subdomain = info?['subdomain'];
    if (subdomain is! String ||
        !WorkerDeploymentConfig._dnsLabel.hasMatch(subdomain)) {
      throw const WorkerDeploymentException(
        'Set up a workers.dev subdomain in Cloudflare and try again.',
      );
    }
    final url = Uri.https('${config.name}.$subdomain.workers.dev');
    final script = '$workers/scripts/${config.name}';
    final existing = await _cloudflare(
      config,
      'GET',
      '$script/settings',
      allowMissing: true,
    );
    final bindings = existing?['bindings'];
    final resume =
        bindings is List &&
        bindings.whereType<Map>().any(
          (binding) =>
              binding['type'] == 'plain_text' &&
              binding['name'] == 'AURALIS_DEPLOYMENT_ID' &&
              binding['text'] == config.deploymentId,
        );
    if (existing != null && !resume) {
      throw const WorkerDeploymentException(
        'This Worker name is already in use. Choose a new name or check the existing Worker URL.',
      );
    }

    onProgress(WorkerDeploymentStage.preparingDatabase);
    await _initializeDatabase(config, schema);

    if (!resume) {
      onProgress(WorkerDeploymentStage.uploadingWorker);
      final metadata = {
        'main_module': 'worker.js',
        'compatibility_date': date,
        'migrations': {
          'new_tag': migration,
          'new_sqlite_classes': ['SyncHub'],
        },
        'bindings': [
          _binding('secret_text', 'TURSO_DATABASE_URL', config.database.origin),
          _binding('secret_text', 'TURSO_AUTH_TOKEN', config.databaseToken),
          _binding('secret_text', 'JWT_SECRET', config.jwtSecret),
          _binding('secret_text', 'OWNER_BOOTSTRAP_CODE', config.bootstrapCode),
          _binding('plain_text', 'AURALIS_WORKER_VERSION', appVersion),
          _binding('plain_text', 'AURALIS_DEPLOYMENT_ID', config.deploymentId),
          {
            'type': 'durable_object_namespace',
            'name': 'SYNC_HUB',
            'class_name': 'SyncHub',
          },
        ],
      };
      final boundary = 'auralis-${WorkerDeploymentConfig.generateSecret()}';
      final multipart = _multipart(boundary, metadata, module);
      await _cloudflare(
        config,
        'PUT',
        script,
        payload: multipart,
        contentType: 'multipart/form-data; boundary=$boundary',
        timeout: const Duration(minutes: 2),
      );
    }
    onProgress(WorkerDeploymentStage.enablingRoute);
    await _cloudflare(
      config,
      'POST',
      '$script/subdomain',
      payload: jsonEncode({'enabled': true, 'previews_enabled': false}),
    );
    onProgress(WorkerDeploymentStage.checkingHealth);
    for (var attempt = 0; attempt < 12; attempt++) {
      try {
        if (await checkHealth(url) == appVersion) return url;
      } on WorkerDeploymentException {
        // Public DNS, routing, and TLS can take time after the script upload.
      }
      if (attempt < 11) await Future<void>.delayed(const Duration(seconds: 5));
    }
    throw const WorkerDeploymentException(
      'The Worker was uploaded but its public health check timed out. Retry with the same details.',
    );
  }

  Future<void> update(
    WorkerUpdateTarget target, {
    required String appVersion,
    required void Function(WorkerDeploymentStage stage) onProgress,
    Future<void> Function()? onVerified,
    void Function()? onUnchanged,
  }) async {
    final manifest = _jsonObject(
      await _assets.loadString('assets/worker/manifest.json'),
    );
    final module = await _assets.loadString(
      'assets/worker/auralis_sync_worker.js',
    );
    final date = manifest['compatibilityDate'];
    if (manifest['version'] != appVersion ||
        date is! String ||
        !module.contains('SyncHub') ||
        !module.contains('listenTogetherProtocol')) {
      throw const WorkerDeploymentException(
        'This build is missing the matching Worker bundle.',
      );
    }
    onProgress(WorkerDeploymentStage.checkingAccount);
    final root = '/client/v4/accounts/${target.accountId}/workers';
    final script = '$root/scripts/${target.name}';
    Future<Object?> call(
      String method,
      String path, {
      String? payload,
      String? contentType,
    }) async {
      final (status, response) = await requestJson(
        method,
        Uri.https(
          'api.cloudflare.com',
          path,
          method == 'PUT' ? {'bindings_inherit': 'strict'} : null,
        ),
        token: target.token,
        payload: payload,
        contentType: contentType ?? 'application/json',
        timeout: Duration(seconds: payload == null ? 30 : 120),
      );
      if (status < 200 || status >= 300 || response['success'] != true) {
        throw WorkerDeploymentException(switch (status) {
          401 || 403 =>
            'Cloudflare rejected the token. Check its Workers permissions.',
          _ => 'Cloudflare could not update the Worker (HTTP $status).',
        });
      }
      return response['result'];
    }

    if (target.backend.host.endsWith('.workers.dev')) {
      final subdomain = await call('GET', '$root/subdomain');
      if (subdomain is! Map ||
          target.backend.host !=
              '${target.name}.${subdomain['subdomain']}.workers.dev') {
        throw const WorkerDeploymentException(
          'This Worker does not match the selected Auralis URL.',
        );
      }
    } else {
      final domains = await call('GET', '$root/domains');
      if (domains is! List ||
          !domains.whereType<Map>().any(
            (domain) =>
                domain['hostname'] == target.backend.host &&
                domain['service'] == target.name,
          )) {
        throw const WorkerDeploymentException(
          'This HTTPS address is not a Cloudflare custom domain for the selected Worker.',
        );
      }
    }
    final settings = await call('GET', '$script/settings');
    final raw = settings is Map ? settings['bindings'] : null;
    if (raw is! List) {
      throw const WorkerDeploymentException(
        'Cloudflare did not return the Worker bindings.',
      );
    }
    final bindings = raw.whereType<Map>();
    final names = {
      for (final binding in bindings.where(
        (item) => item['type'] == 'secret_text',
      ))
        binding['name'],
    };
    final version = bindings
        .where(
          (item) =>
              item['type'] == 'plain_text' &&
              item['name'] == 'AURALIS_WORKER_VERSION',
        )
        .firstOrNull?['text'];
    final hub = bindings
        .where(
          (item) =>
              item['type'] == 'durable_object_namespace' &&
              item['name'] == 'SYNC_HUB' &&
              item['class_name'] == 'SyncHub',
        )
        .firstOrNull;
    if (version is! String ||
        !RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version) ||
        hub == null ||
        !names.containsAll({
          'TURSO_DATABASE_URL',
          'TURSO_AUTH_TOKEN',
          'JWT_SECRET',
          'OWNER_BOOTSTRAP_CODE',
        })) {
      throw const WorkerDeploymentException(
        'The selected script does not match the Auralis Worker setup.',
      );
    }
    await onVerified?.call();
    final difference = _compareVersions(appVersion, version);
    if (difference < 0) {
      onUnchanged?.call();
      return;
    }
    // The upload may have completed even if the prior health check timed out.
    if (difference > 0) {
      onProgress(WorkerDeploymentStage.uploadingWorker);
      final metadata = {
        'main_module': 'worker.js',
        'compatibility_date': date,
        'keep_bindings': ['secret_text'],
        'bindings': [
          for (final binding in bindings)
            if (binding['type'] == 'plain_text' &&
                binding['name'] != 'AURALIS_WORKER_VERSION' &&
                binding['name'] is String &&
                binding['text'] is String)
              _binding(
                'plain_text',
                binding['name'] as String,
                binding['text'] as String,
              ),
          for (final binding in bindings)
            if (binding['name'] is String &&
                binding['name'] != 'SYNC_HUB' &&
                binding['type'] != 'plain_text' &&
                binding['type'] != 'secret_text')
              {'type': 'inherit', 'name': binding['name'] as String},
          _binding('plain_text', 'AURALIS_WORKER_VERSION', appVersion),
          {
            'type': 'durable_object_namespace',
            'name': 'SYNC_HUB',
            'class_name': 'SyncHub',
          },
        ],
      };
      final boundary = 'auralis-${WorkerDeploymentConfig.generateSecret()}';
      await call(
        'PUT',
        script,
        payload: _multipart(boundary, metadata, module),
        contentType: 'multipart/form-data; boundary=$boundary',
      );
    } else {
      onUnchanged?.call();
    }
    onProgress(WorkerDeploymentStage.checkingHealth);
    for (var attempt = 0; attempt < 8; attempt++) {
      try {
        final ready = await checkHealth(target.backend);
        if (_compareVersions(ready, appVersion) >= 0) return;
      } on WorkerDeploymentException {
        // The public route can briefly continue serving the previous deployment.
      }
      if (attempt < 7) await Future<void>.delayed(const Duration(seconds: 3));
    }
    throw const WorkerDeploymentException(
      'Cloudflare saved the Worker, but its public health check timed out. Try again.',
    );
  }

  static int _compareVersions(String first, String second) {
    final a = first.split('.').map(int.parse).toList();
    final b = second.split('.').map(int.parse).toList();
    for (var i = 0; i < 3; i++) {
      if (a[i] != b[i]) return a[i].compareTo(b[i]);
    }
    return 0;
  }

  static String _multipart(
    String boundary,
    Map<String, Object> metadata,
    String module,
  ) =>
      '--$boundary\r\n'
      'Content-Disposition: form-data; name="metadata"\r\n'
      'Content-Type: application/json\r\n\r\n'
      '${jsonEncode(metadata)}\r\n'
      '--$boundary\r\n'
      'Content-Disposition: form-data; name="worker.js"; filename="worker.js"\r\n'
      'Content-Type: application/javascript+module\r\n\r\n'
      '$module\r\n'
      '--$boundary--\r\n';

  static Map<String, String> _binding(String type, String name, String text) =>
      {'type': type, 'name': name, 'text': text};

  Future<Map<String, dynamic>?> _cloudflare(
    WorkerDeploymentConfig config,
    String method,
    String path, {
    bool allowMissing = false,
    String? payload,
    String contentType = 'application/json',
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final (status, data) = await requestJson(
      method,
      Uri.https('api.cloudflare.com', path),
      token: config.cloudflareToken,
      payload: payload,
      contentType: contentType,
      timeout: timeout,
    );
    final errors = data['errors'];
    final missingScript =
        errors is List &&
        errors.whereType<Map>().any((error) => error['code'] == 10007);
    if (allowMissing && status == 404 && missingScript) return null;
    if (status < 200 || status >= 300 || data['success'] != true) {
      throw WorkerDeploymentException(switch (status) {
        401 || 403 => 'Cloudflare rejected the token. Check its account and Workers permissions.',
        429 => 'Cloudflare is rate limiting requests. Wait a moment and retry.',
        _ => 'Cloudflare could not complete this step (HTTP $status).',
      });
    }
    final result = data['result'];
    // Upload and subdomain updates may return an empty result.
    return result is Map<String, dynamic> ? result : {};
  }

  Future<void> _initializeDatabase(
    WorkerDeploymentConfig config,
    String schema,
  ) async {
    final statements = schema
        .trim()
        .split(';')
        .map((sql) => sql.trim())
        .where((sql) => sql.isNotEmpty)
        .toList();
    if (statements.isEmpty ||
        !statements.first.startsWith(
          'CREATE TABLE IF NOT EXISTS worker_state',
        )) {
      throw const WorkerDeploymentException(
        'This build is missing the Auralis database schema.',
      );
    }
    final first = statements.first;
    final key = 'auralis_deployment_id';
    final guard = '''
      INSERT INTO worker_state (key, value) VALUES (?, CASE
        WHEN EXISTS (SELECT 1 FROM worker_state WHERE key = ? AND value = ?) THEN ?
        WHEN NOT EXISTS (SELECT 1 FROM worker_state)
          AND NOT EXISTS (SELECT 1 FROM sqlite_schema WHERE type = 'table'
            AND name NOT GLOB 'sqlite_*' AND name <> 'worker_state') THEN ?
        ELSE NULL END)
      ON CONFLICT (key) DO UPDATE SET value = excluded.value
    ''';
    Map<String, Object> stmt(String sql, [List<String> args = const []]) => {
      'sql': sql,
      'want_rows': false,
      'args': [
        for (final item in args) {'type': 'text', 'value': item},
      ],
    };
    final id = config.deploymentId;
    final sql = [
      stmt('BEGIN IMMEDIATE'),
      stmt(first),
      stmt(guard, [key, key, id, id, id]),
      for (final statement in statements.skip(1)) stmt(statement),
      stmt('COMMIT'),
    ];
    final (status, data) = await requestJson(
      'POST',
      config.database,
      token: config.databaseToken,
      timeout: const Duration(seconds: 45),
      payload: jsonEncode({
        'requests': [
          {
            'type': 'batch',
            'batch': {
              'steps': [
                for (var i = 0; i < sql.length; i++)
                  {
                    'stmt': sql[i],
                    if (i > 0) 'condition': {'type': 'ok', 'step': i - 1},
                  },
              ],
            },
          },
          {'type': 'close'},
        ],
      }),
    );
    if (status == 401 || status == 403) {
      throw const WorkerDeploymentException(
        'Turso rejected the database token. Check that it has read and write access.',
      );
    }
    final results = data['results'];
    final batch = results is List && results.isNotEmpty && results.first is Map
        ? results.first['response']
        : null;
    final result = batch is Map ? batch['result'] : null;
    final steps = result is Map ? result['step_results'] : null;
    final errors = result is Map ? result['step_errors'] : null;
    if (status != 200 ||
        steps is! List ||
        steps.length != sql.length ||
        steps.last == null ||
        errors is! List ||
        errors.length != sql.length ||
        errors.any((error) => error != null)) {
      throw const WorkerDeploymentException(
        'Turso could not initialize the schema. Use an empty database dedicated to Auralis, or retry this deployment with the same details.',
      );
    }
  }

  static Map<String, dynamic> _jsonObject(String text) {
    final value = jsonDecode(text);
    if (value is! Map<String, dynamic>) {
      throw const FormatException('Expected an object');
    }
    return value;
  }

  Future<(int, Map<String, dynamic>)> requestJson(
    String method,
    Uri url, {
    String? token,
    String? payload,
    String contentType = 'application/json',
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      return await (() async {
        final request = await client.openUrl(method, url);
        request.followRedirects = false;
        request.headers.set(HttpHeaders.acceptHeader, 'application/json');
        if (token != null) {
          request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        }
        if (payload != null) {
          request.headers.set(HttpHeaders.contentTypeHeader, contentType);
          final encoded = utf8.encode(payload);
          request.contentLength = encoded.length;
          request.add(encoded);
        }
        final response = await request.close();
        final bytes = <int>[];
        await for (final chunk in response) {
          if (bytes.length + chunk.length > 1024 * 1024) {
            throw const WorkerDeploymentException(
              'The provider returned a response that was too large.',
            );
          }
          bytes.addAll(chunk);
        }
        try {
          return (response.statusCode, _jsonObject(utf8.decode(bytes)));
        } on FormatException {
          return (response.statusCode, <String, dynamic>{});
        }
      })().timeout(timeout);
    } on TimeoutException {
      throw const WorkerDeploymentException(
        'The server did not respond in time.',
      );
    } on IOException {
      throw const WorkerDeploymentException(
        'Could not reach the server. Check your connection and retry.',
      );
    } finally {
      client.close(force: true);
    }
  }
}
