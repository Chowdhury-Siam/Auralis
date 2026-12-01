import 'dart:async';

import 'package:flutter/material.dart';

import 'app_popups.dart';
import 'deepl_api.dart';

class DeepLSettingsView extends StatefulWidget {
  const DeepLSettingsView({super.key, required this.api});
  final DeepLApi api;

  @override
  State<DeepLSettingsView> createState() => _DeepLSettingsViewState();
}

class _DeepLSettingsViewState extends State<DeepLSettingsView> {
  bool _refreshing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() {
      _refreshing = true;
      _error = null;
    });
    try {
      await widget.api.refreshUsage();
    } on DeepLApiFailure catch (error) {
      if (mounted) setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _addKey() => showAuralisDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) {
      var label = '', key = '', saving = false;
      String? error;
      return StatefulBuilder(
        builder: (context, update) {
          Future<void> add() async {
            if (saving) return;
            update(() {
              saving = true;
              error = null;
            });
            try {
              await widget.api.add(label, key);
              if (context.mounted) Navigator.pop(context);
            } on DeepLApiFailure catch (failure) {
              if (!context.mounted) return;
              update(() {
                saving = false;
                error = failure.message;
              });
            }
          }

          return AuralisDialog(
            title: const Text('Add DeepL API Free key'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  autofocus: true,
                  enabled: !saving,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(
                    labelText: 'Account label',
                    hintText: 'For example, Personal',
                  ),
                  onChanged: (value) => label = value,
                ),
                const SizedBox(height: 12),
                TextField(
                  enabled: !saving,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.done,
                  decoration: const InputDecoration(labelText: 'API Free key'),
                  onChanged: (value) => key = value,
                  onSubmitted: (_) => unawaited(add()),
                ),
                if (saving) ...[
                  const SizedBox(height: 12),
                  const LinearProgressIndicator(
                    semanticsLabel: 'Verifying the DeepL key',
                  ),
                ],
                if (error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: saving ? null : add,
                child: const Text('Save key'),
              ),
            ],
          );
        },
      );
    },
  );

  Future<void> _remove(DeepLKeyUsage key) async {
    final confirmed = await confirmAuralisAction(
      context,
      title: 'Remove DeepL key?',
      message:
          'Remove the saved key and this device’s usage count for “${key.label}”.',
      confirmLabel: 'Remove key',
    );
    if (confirmed != true || !mounted) return;
    await _save(() => widget.api.remove(key.id));
  }

  Future<void> _save(Future<void> Function() operation) async {
    try {
      await operation();
    } on DeepLApiFailure catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
    }
  }

  Widget _keyCard(DeepLKeyUsage key) {
    final selected = widget.api.selectedId == key.id;
    final strings = MaterialLocalizations.of(context);
    final format = strings.formatDecimal;
    final quota = key.quota;
    final remaining = quota == null
        ? null
        : (quota.limit - quota.used).clamp(0, quota.limit);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 6, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    key.label,
                    style: Theme.of(context).textTheme.titleMedium,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: 'Remove ${key.label}',
                  onPressed: () => _remove(key),
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
              ],
            ),
            if (quota != null) ...[
              Text(
                '${format(quota.used)} of ${format(quota.limit)} account characters used',
              ),
              Text('${format(remaining!)} remaining this billing period'),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: LinearProgressIndicator(
                  value: quota.limit == 0
                      ? 1
                      : (quota.used / quota.limit).clamp(0.0, 1.0),
                  semanticsLabel: 'Account quota used',
                ),
              ),
            ] else
              const Text('Account quota unavailable'),
            const SizedBox(height: 8),
            Text(
              '${format(key.deviceCharacters)} characters used by Auralis on this device',
            ),
            Text(
              '${format(key.counts.submittedCharacters)} characters submitted · '
              '${format(key.counts.requests)} requests · '
              '${format(key.counts.translatedSegments)} translated segments',
            ),
            if (key.refreshError != null) ...[
              const SizedBox(height: 4),
              Text(
                key.refreshError!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 4),
            if (selected)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text('Active key'),
              )
            else
              TextButton(
                onPressed: () => _save(() => widget.api.select(key.id)),
                child: const Text('Use key'),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.api,
    builder: (context, _) {
      final keys = widget.api.keys;
      return Scaffold(
        appBar: AppBar(
          title: const Text('DeepL API keys'),
          actions: [
            IconButton(
              tooltip: 'Refresh account usage',
              onPressed: _refreshing ? null : _refresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        body: Column(
          children: [
            if (_refreshing)
              const LinearProgressIndicator(
                semanticsLabel: 'Refreshing DeepL usage',
              ),
            Expanded(
              child: Align(
                alignment: Alignment.topLeft,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                    children: [
                      const Text(
                        'Choose DeepL API Free as your first translator or fallback. Keys on the same account share its quota.',
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 12,
                        children: [
                          FilledButton.icon(
                            onPressed:
                                _refreshing ||
                                    _error != null ||
                                    keys.length >= DeepLApi.maxKeys
                                ? null
                                : _addKey,
                            icon: const Icon(Icons.add_rounded),
                            label: const Text('Add key'),
                          ),
                          Text('${keys.length} of ${DeepLApi.maxKeys} keys'),
                        ],
                      ),
                      const SizedBox(height: 12),
                      if (_error case final error?) Text(error),
                      for (final key in keys) _keyCard(key),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}
