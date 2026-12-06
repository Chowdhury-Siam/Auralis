import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'preference_widgets.dart';
import 'settings_view.dart';
import 'sync/worker_deployment.dart';

class AccountSyncPage extends StatefulWidget {
  const AccountSyncPage({super.key});

  @override
  State<AccountSyncPage> createState() => _AccountSyncPageState();
}

class _AccountSyncPageState extends State<AccountSyncPage> {
  final _service = WorkerDeploymentService();
  final _url = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _bootstrap = TextEditingController();
  String? _status;
  bool _busy = false;
  bool _ready = false;
  bool _ownerCreated = false;
  bool _error = false;

  @override
  void dispose() {
    for (final input in [_url, _username, _password, _bootstrap]) {
      input.dispose();
    }
    super.dispose();
  }

  Future<void> _check({bool create = false}) async {
    setState(() {
      _busy = true;
      _error = false;
      _status = create ? 'Creating owner account…' : 'Checking Worker…';
    });
    try {
      final url = WorkerDeploymentService.backendUri(_url.text);
      if (create) {
        await _service.createOwner(
          url,
          username: _username.text,
          password: _password.text,
          bootstrapCode: _bootstrap.text.trim(),
        );
        if (!mounted) return;
        _password.clear();
        _bootstrap.clear();
        setState(() {
          _ownerCreated = true;
          _status = 'Owner account created.';
        });
      } else {
        final version = await _service.checkHealth(url);
        if (!mounted) return;
        setState(() {
          _ready = true;
          _status = 'Worker $version is ready.';
        });
      }
    } on WorkerDeploymentException catch (error) {
      if (mounted) {
        setState(() {
          _status = error.message;
          _error = true;
          if (!create) _ready = false;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openDeployment() async {
    final result = await Navigator.of(context).push<(Uri, String)>(
      MaterialPageRoute(builder: (_) => _DeployDatabasePage(service: _service)),
    );
    if (!mounted || result == null) return;
    _ownerCreated = false;
    _url.text = result.$1.toString();
    _bootstrap.text = result.$2;
    await _check();
  }

  @override
  Widget build(BuildContext context) => SettingsScaffold(
    title: 'Account & sync',
    parent: 'Data & sync',
    body: ListView(
      children: [
        const PreferenceSection(
          title: 'Online sync setup',
          description: 'Set up your Worker and owner account. Your library data stays on this device in this build.',
        ),
        PreferenceCard(
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                TextField(
                  controller: _url,
                  enabled: !_busy,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'Worker URL',
                    hintText: 'https://name.account.workers.dev',
                  ),
                  onChanged: (_) => setState(() {
                    _ready = false;
                    _ownerCreated = false;
                    _bootstrap.clear();
                    _status = null;
                  }),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton(
                      onPressed: _busy ? null : () => _check(),
                      child: const Text('Check Worker'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : _openDeployment,
                      child: const Text('Deploy Database'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        _ProgressStatus(message: _status, busy: _busy, error: _error),
        if (_ready && !_ownerCreated) ...[
          const PreferenceSection(
            title: 'First owner account',
            description: 'Use the owner setup code generated when you deployed this Worker.',
          ),
          PreferenceCard(
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
                  TextField(
                    controller: _username,
                    enabled: !_busy,
                    autocorrect: false,
                    decoration: const InputDecoration(labelText: 'Username'),
                  ),
                  _SecretField(
                    label: 'Password',
                    controller: _password,
                    enabled: !_busy,
                  ),
                  _SecretField(
                    label: 'Owner setup code',
                    controller: _bootstrap,
                    enabled: !_busy,
                  ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: FilledButton(
                      onPressed: _busy ? null : () => _check(create: true),
                      child: const Text('Create owner account'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    ),
  );
}

class _DeployDatabasePage extends StatefulWidget {
  const _DeployDatabasePage({required this.service});
  final WorkerDeploymentService service;

  @override
  State<_DeployDatabasePage> createState() => _DeployDatabasePageState();
}

class _DeployDatabasePageState extends State<_DeployDatabasePage> {
  final _name = TextEditingController(text: 'auralis-sync');
  final _account = TextEditingController();
  final _cloudflare = TextEditingController();
  final _database = TextEditingController();
  final _turso = TextEditingController();
  final _jwt = WorkerDeploymentConfig.generateSecret();
  final _bootstrap = WorkerDeploymentConfig.generateSecret();
  var _busy = false, _error = false;
  String? _status;
  Uri? _url;

  @override
  void dispose() {
    for (final input in [_name, _account, _cloudflare, _database, _turso]) {
      input.dispose();
    }
    super.dispose();
  }

  Future<void> _deploy() async {
    setState(() {
      _busy = true;
      _error = false;
      _status = 'Preparing deployment…';
    });
    try {
      final config = WorkerDeploymentConfig(
        name: _name.text,
        accountId: _account.text,
        cloudflareToken: _cloudflare.text,
        databaseUrl: _database.text,
        databaseToken: _turso.text,
        jwtSecret: _jwt,
        bootstrapCode: _bootstrap,
      );
      final package = await PackageInfo.fromPlatform();
      final url = await widget.service.deploy(
        config,
        appVersion: package.version,
        onProgress: (stage) {
          if (mounted) setState(() => _status = '${stage.label}…');
        },
      );
      if (!mounted) return;
      _cloudflare.clear();
      _turso.clear();
      setState(() {
        _url = url;
        _status = 'Worker is ready.';
      });
    } on WorkerDeploymentException catch (error) {
      if (mounted) {
        setState(() {
          _error = true;
          _status = error.message;
        });
      }
    } on Exception {
      if (mounted) {
        setState(() {
          _error = true;
          _status =
              'Could not start deployment. Check this build and try again.';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final url = _url;
    return PopScope(
      canPop: !_busy,
      child: SettingsScaffold(
        title: 'Deploy Database',
        parent: 'Account & sync',
        body: ListView(
          children: [
            _ProgressStatus(message: _status, busy: _busy, error: _error),
            if (url == null) ...[
              const PreferenceSection(
                title: 'Cloudflare and Turso',
                description: 'Use a Cloudflare account with a workers.dev subdomain and an empty Turso database for Auralis.',
              ),
              PreferenceCard(
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 12,
                    children: [
                      _field('Worker name', _name),
                      _field('Cloudflare account ID', _account),
                      _SecretField(
                        label: 'Cloudflare Workers API token',
                        controller: _cloudflare,
                        enabled: !_busy,
                      ),
                      _field(
                        'Turso database URL',
                        _database,
                        hint: 'libsql://name.turso.io',
                      ),
                      _SecretField(
                        label: 'Turso database token',
                        controller: _turso,
                        enabled: !_busy,
                      ),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: FilledButton(
                          onPressed: _busy ? null : _deploy,
                          child: const Text('Deploy Worker'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ] else
              PreferenceCard(
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 12,
                    children: [
                      SelectableText(url.toString()),
                      const Text('Continue to create the first owner account.'),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton(
                            onPressed: () =>
                                Navigator.pop(context, (url, _bootstrap)),
                            child: const Text('Continue'),
                          ),
                          TextButton(
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(text: _bootstrap),
                              );
                              if (mounted) {
                                setState(
                                  () => _status = 'Owner setup code copied.',
                                );
                              }
                            },
                            child: const Text('Copy owner setup code'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _field(
    String label,
    TextEditingController controller, {
    String? hint,
  }) => TextField(
    controller: controller,
    enabled: !_busy,
    autocorrect: false,
    decoration: InputDecoration(labelText: label, hintText: hint),
  );
}

class _SecretField extends StatefulWidget {
  const _SecretField({
    required this.label,
    required this.controller,
    required this.enabled,
  });
  final String label;
  final TextEditingController controller;
  final bool enabled;

  @override
  State<_SecretField> createState() => _SecretFieldState();
}

class _SecretFieldState extends State<_SecretField> {
  bool _visible = false;

  @override
  Widget build(BuildContext context) => TextField(
    controller: widget.controller,
    enabled: widget.enabled,
    obscureText: !_visible,
    autocorrect: false,
    enableSuggestions: false,
    decoration: InputDecoration(
      labelText: widget.label,
      suffixIcon: IconButton(
        tooltip: _visible ? 'Hide ${widget.label}' : 'Show ${widget.label}',
        onPressed: widget.enabled
            ? () => setState(() => _visible = !_visible)
            : null,
        icon: Icon(
          _visible ? Icons.visibility_off_outlined : Icons.visibility_outlined,
        ),
      ),
    ),
  );
}

class _ProgressStatus extends StatelessWidget {
  const _ProgressStatus({
    required this.message,
    required this.busy,
    required this.error,
  });
  final String? message;
  final bool busy, error;

  @override
  Widget build(BuildContext context) {
    final message = this.message;
    if (message == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          if (busy) const LinearProgressIndicator(),
          Semantics(
            liveRegion: true,
            child: Text(
              message,
              style: TextStyle(
                color: error ? Theme.of(context).colorScheme.error : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
