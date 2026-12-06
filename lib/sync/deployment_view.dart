import 'dart:convert';

import 'package:flutter/material.dart';

import '../app_popups.dart';
import '../preference_widgets.dart';
import '../settings_view.dart';

import '../external_links.dart';
import 'controller.dart';
import 'deployment.dart';
import 'document.dart';

class SyncDeploymentPage extends StatefulWidget {
  const SyncDeploymentPage({super.key, required this.sync});
  final SyncController sync;
  @override
  State<SyncDeploymentPage> createState() => _SyncDeploymentPageState();
}

class _SyncDeploymentPageState extends State<SyncDeploymentPage> {
  final _fields = {
    for (final key in [
      'worker',
      'account',
      'cloudflareToken',
      'database',
      'databaseToken',
      'key',
    ])
      key: TextEditingController(),
  };
  final _visible = <String>{};
  late final _deployment = SyncDeployment(version: widget.sync.workerVersion);
  bool _busy = true, _loaded = false, _automatic = true;
  String? _error, _keyError, _savedVersion;
  String _status = 'Loading saved deployment…';
  bool get _controlsBusy => _busy || widget.sync.busy;
  String get _visibleStatus => !_busy && widget.sync.busy
      ? widget.sync.workerUpdateProgress ??
            (widget.sync.workerUpdating
                ? 'Finishing Worker operation…'
                : 'Finishing account operation…')
      : widget.sync.bundledWorkerVerified && _savedVersion != _deployment.version
      ? 'Saved Worker ${_deployment.version} · bundled Worker ${_deployment.version}'
      : _status;
  String? get _visibleError =>
      _controlsBusy ? null : _error ?? widget.sync.workerUpdateError;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _busy = true);
    try {
      final profile = await widget.sync.deploymentProfile();
      if (!mounted) return;
      if (profile['locked'] == true) {
        setState(() {
          _loaded = false;
          _error = 'Sign in as the Worker owner to view saved deployment credentials.';
        });
        return;
      }
      for (final entry in _fields.entries) {
        entry.value.text = profile[entry.key] is String
            ? profile[entry.key] as String
            : '';
      }
      if (_fields['worker']!.text.isEmpty) {
        _fields['worker']!.text = 'auralis-sync';
      }
      if (_fields['key']!.text.isEmpty && widget.sync.legacyConnection) {
        final connection =
            jsonDecode(await widget.sync.connectionDetails()) as Map;
        if (!mounted) return;
        _fields['key']!.text = connection['key'] as String;
      }
      if (_fields['key']!.text.isEmpty && widget.sync.serviceUrl.isEmpty) {
        _fields['key']!.text = newSyncKey();
      }
      _savedVersion = profile['version'] as String?;
      _automatic = profile['automatic'] != false;
      setState(() {
        _loaded = true;
        _error = null;
        _keyError = null;
        _status = _savedVersion == null
            ? 'Ready to deploy your Auralis Worker.'
            : 'Saved Worker $_savedVersion · bundled Worker ${_deployment.version}';
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not unlock saved deployment values. Retry, or sign in as owner to recover them.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _begin() => widget.sync.beginWorkerOperation();

  SyncDeploymentConfig _config() => SyncDeploymentConfig(
    worker: _fields['worker']!.text,
    account: _fields['account']!.text,
    cloudflareToken: _fields['cloudflareToken']!.text,
    database: _fields['database']!.text,
    databaseToken: _fields['databaseToken']!.text,
    key: _fields['key']!.text,
    automatic: _automatic,
  );

  Future<void> _generateKey() async {
    if (!_begin()) return;
    final config = _config();
    setState(() {
      _busy = true;
      _keyError = null;
    });
    try {
      await _deployment.checkNewWorker(config);
      if (mounted) _fields['key']!.text = newSyncKey();
    } on FormatException catch (e) {
      if (mounted) setState(() => _keyError = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _keyError = 'Could not check Cloudflare. Try again.');
      }
    } finally {
      widget.sync.endWorkerOperation();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deploy() async {
    if (!_begin()) return;
    final config = _config();
    var syncAfterDeployment = false;
    setState(() {
      _busy = true;
      _error = null;
      _keyError = null;
    });
    try {
      config.validate();
      final sync = widget.sync;
      final saved = await sync.deploymentProfile(sync.url);
      final customEndpoint =
          sync.connected &&
              sync.syncEndpoint != sync.url &&
              saved['url'] == sync.url &&
              saved['worker'] == config.worker &&
              saved['account'] == config.account
          ? sync.syncEndpoint
          : null;
      await widget.sync.saveDeploymentProfile({
        ...config.toJson(),
        'version': _savedVersion,
      });
      final url = await _deployment.deploy(
            config,
            (s) {
              if (mounted) setState(() => _status = s);
            },
            serviceEndpoint: customEndpoint,
          ),
          profile = {
            ...config.toJson(),
            'url': url,
            'version': _deployment.version,
          };
      await widget.sync.saveDeploymentProfile(profile);
      await widget.sync.rememberService(url);
      await widget.sync.saveRecoveryDeployment(profile);
      widget.sync.workerUpdateError = null;
      syncAfterDeployment = widget.sync.signedIn && widget.sync.url == url;
      if (mounted) {
        setState(() {
          _savedVersion = _deployment.version;
          _status = syncAfterDeployment
              ? 'Worker updated. Your account remains signed in.'
              : 'Deployed. Return to Account & sync to create the owner account or sign in.';
        });
      }
    } on FormatException catch (e) {
      if (mounted) {
        setState(() {
          _status = 'Deployment stopped.';
          _error = e.message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _status = 'Deployment stopped.';
          _error = 'Deployment did not finish. Retry with the original JWT secret.';
        });
      }
    } finally {
      widget.sync.endWorkerOperation();
      if (mounted) setState(() => _busy = false);
    }
    if (syncAfterDeployment) await widget.sync.uploadLocalChanges();
  }

  Future<void> _setAutomatic(bool value) async {
    if (!_begin()) return;
    var localSaved = false;
    setState(() {
      _busy = true;
      _automatic = value;
      _error = null;
    });
    try {
      final profile = await widget.sync.deploymentProfile(),
          saved = {...profile, 'automatic': value};
      await widget.sync.saveDeploymentProfile(saved);
      localSaved = true;
      await widget.sync.saveRecoveryDeployment(saved);
    } catch (_) {
      if (mounted) {
        setState(() {
          if (!localSaved) _automatic = !value;
          _error = localSaved
              ? 'Saved on this device. The recovery copy could not be updated; retry when connected.'
              : 'Could not save the preference. Retry.';
        });
      }
    } finally {
      widget.sync.endWorkerOperation();
      if (mounted) setState(() => _busy = false);
    }
    if (localSaved && value) await widget.sync.checkWorkerUpdates();
  }

  Future<void> _forget() async {
    final yes = await confirmAuralisAction(
      context,
      title: 'Forget deployment credentials?',
      message: 'Remove deployment values from this device and, when signed in as owner, from its recovery vault. Automatic updates will need these values again. Your account and library are kept.',
      confirmLabel: 'Forget credentials',
      destructive: true,
    );
    if (yes != true || !mounted || !_begin()) return;
    setState(() => _busy = true);
    try {
      await widget.sync.forgetDeploymentCredentials();
      await _load();
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Could not forget credentials. Check your connection and retry.',
        );
      }
    } finally {
      widget.sync.endWorkerOperation();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _recover() async {
    if (!_begin()) return;
    setState(() => _busy = true);
    try {
      await widget.sync.recoverDeploymentCredentials();
      await _load();
      if (mounted && _loaded && _fields['key']!.text.isEmpty) {
        setState(
          () => _keyError = 'No saved JWT secret was found. Enter the original secret from this Worker’s deployment.',
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not recover saved values. Check your connection and retry.',
        );
      }
    } finally {
      widget.sync.endWorkerOperation();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _link(String url) async {
    try {
      await openExternalLink(url);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not open the browser. Visit $url to continue.',
        );
      }
    }
  }

  Widget _field(
    String key,
    String label,
    IconData icon, {
    bool secret = false,
    String? hint,
  }) => PreferenceCard(
    padding: const EdgeInsets.all(5),
    child: TextField(
      contextMenuBuilder: auralisTextContextMenu,
      key: ValueKey('deploy-$key'),
      controller: _fields[key],
      enabled: !_controlsBusy,
      obscureText: secret && !_visible.contains(key),
      autocorrect: false,
      enableSuggestions: false,
      onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: Icon(icon),
        suffixIcon: secret
            ? IconButton(
                tooltip: _visible.contains(key) ? 'Hide $label' : 'Show $label',
                onPressed: _busy
                    ? null
                    : () => setState(
                        () => _visible.contains(key)
                            ? _visible.remove(key)
                            : _visible.add(key),
                      ),
                icon: Icon(
                  _visible.contains(key)
                      ? Icons.visibility_off_rounded
                      : Icons.visibility_rounded,
                ),
              )
            : null,
      ),
    ),
  );
  Widget _step(String title, List<Widget> children) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      PreferenceSection(title: title),
      ...children,
    ],
  );
  @override
  void dispose() {
    _deployment.close();
    for (final field in _fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.sync,
    builder: _buildPage,
  );

  Widget _buildPage(BuildContext context, Widget? child) => PopScope<Object?>(
    canPop: !_busy,
    child: SettingsScaffold(
      title: 'Deploy Database',
      parent: 'Account & sync',
      maxWidth: 680,
      body: ListView(
        key: const PageStorageKey('worker-deployment'),
        padding: const EdgeInsets.only(bottom: 16),
        children: [
          _step('1. Get your Cloudflare values', [
            PreferenceCard(
              child: Column(
                spacing: 4,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Copy your Cloudflare Account ID and create an API token with Workers Scripts Edit permission. Your account must already have a workers.dev subdomain.',
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _link('https://dash.cloudflare.com/'),
                    icon: const Icon(Icons.open_in_new_rounded),
                    label: const Text('Open Cloudflare'),
                  ),
                ],
              ),
            ),
          ]),
          _step('2. Get your Turso values', [
            PreferenceCard(
              child: Column(
                spacing: 4,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Create or open a Turso database. Copy its libsql://…turso.io URL and a read/write database authentication token. Auralis prepares the required tables during deployment.',
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _link('https://app.turso.tech/'),
                    icon: const Icon(Icons.open_in_new_rounded),
                    label: const Text('Open Turso'),
                  ),
                ],
              ),
            ),
          ]),
          _step('3. Enter deployment values', [
            const Text(
              'With automatic updates enabled, Auralis updates your linked Worker the first time you open a newer app version with your saved deployment credentials.',
            ),
            const SizedBox(height: 16),
            _field('worker', 'Cloudflare Worker name', Icons.cloud_rounded),
            _field('account', 'Cloudflare Account ID', Icons.badge_rounded),
            _field(
              'cloudflareToken',
              'Cloudflare API token',
              Icons.key_rounded,
              secret: true,
            ),
            _field(
              'database',
              'Turso Database URL',
              Icons.storage_rounded,
              hint: 'libsql://auralis-yourname.turso.io',
            ),
            _field(
              'databaseToken',
              'Turso auth token',
              Icons.key_rounded,
              secret: true,
            ),
            _field('key', 'JWT secret', Icons.shield_rounded, secret: true),
            TextButton.icon(
              onPressed: _controlsBusy || !_loaded ? null : _generateKey,
              icon: const Icon(Icons.auto_awesome_rounded),
              label: const Text('Generate secure JWT secret'),
            ),
            if (_keyError case final error?)
              Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            const SizedBox(height: 12),
            const Text(
              'Generate a secret for a new Worker. When updating a Worker, use its original JWT secret or private sync key and keep the same Worker name and database.',
            ),
            const SizedBox(height: 12),
            const Text(
              'The first account becomes the administrator. Signing in as that owner after reinstalling recovers the saved deployment values from its encrypted Worker recovery vault.',
            ),
            const SizedBox(height: 12),
            PreferenceSwitch(
              title: const Text('Automatic Worker updates'),
              subtitle: const Text(
                'Keep deployment credentials on this device and redeploy when this app contains a newer Worker.',
              ),
              value: _automatic,
              onChanged: _controlsBusy ? null : _setAutomatic,
            ),
            if (widget.sync.account?.admin == true)
              TextButton.icon(
                onPressed: _controlsBusy ? null : _recover,
                icon: const Icon(Icons.cloud_download_rounded),
                label: const Text('Recover saved deployment values'),
              ),
            TextButton.icon(
              onPressed: _controlsBusy ? null : _forget,
              icon: const Icon(Icons.delete_outline_rounded),
              label: const Text('Forget saved deployment credentials'),
            ),
          ]),
          if (_controlsBusy) const LinearProgressIndicator(),
          const SizedBox(height: 8),
          Semantics(liveRegion: true, child: Text(_visibleStatus)),
          if (_visibleError case final error?)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          if (_automatic && widget.sync.workerUpdateError != null && _loaded)
            TextButton.icon(
              onPressed: _controlsBusy ? null : widget.sync.checkWorkerUpdates,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Retry automatic Worker update'),
            ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _controlsBusy || !_loaded ? null : _deploy,
            icon: const Icon(Icons.rocket_launch_rounded),
            label: const Text('Deploy Worker'),
          ),
          if (!_loaded)
            TextButton(
              onPressed: _busy ? null : _load,
              child: const Text('Retry loading'),
            ),
        ],
      ),
    ),
  );
}
