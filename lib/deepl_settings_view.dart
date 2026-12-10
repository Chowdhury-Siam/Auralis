import 'dart:async';

import 'package:flutter/material.dart';

import 'app_popups.dart';
import 'settings_view.dart';
import 'deepl_api.dart';
import 'preference_widgets.dart';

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

          return PopScope<void>(
            canPop: !saving,
            child: AuralisDialog(
              title: const Text('Add DeepL API Free key'),
              icon: Icons.vpn_key_rounded,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    contextMenuBuilder: auralisTextContextMenu,
                    autofocus: true,
                    enabled: !saving,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'Account label',
                      hintText: 'For example, Personal',
                      prefixIcon: Icon(Icons.badge_outlined, size: 19),
                    ),
                    onChanged: (value) => label = value,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    contextMenuBuilder: auralisTextContextMenu,
                    enabled: !saving,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.done,
                    decoration: InputDecoration(
                      labelText: 'API Free key',
                      prefixIcon: const Icon(
                        Icons.lock_outline_rounded,
                        size: 19,
                      ),
                      error: error == null
                          ? null
                          : Semantics(liveRegion: true, child: Text(error!)),
                    ),
                    onChanged: (value) => key = value,
                    onSubmitted: (_) => unawaited(add()),
                  ),
                  if (saving) ...[
                    const SizedBox(height: 12),
                    const LinearProgressIndicator(
                      semanticsLabel: 'Verifying the DeepL key',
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
            ),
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
        showAuralisNotice(context, error.message);
      }
    }
  }

  static const _pageWidth = 960.0;

  Widget _addButton({required bool enabled}) => FilledButton.icon(
    onPressed: enabled ? _addKey : null,
    icon: const Icon(Icons.add_rounded),
    label: const Text('Add key'),
  );

  Widget _header({required bool hasKeys, required bool canAdd}) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final inlineAction =
        MediaQuery.sizeOf(context).width >= 600 &&
        MediaQuery.textScalerOf(context).scale(16) <= 22;
    return PreferenceCard(
      key: const ValueKey('deepl-page-header'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          Row(
            spacing: 10,
            children: [
              const PreferenceIcon(Icons.translate_rounded),
              Expanded(
                child: Text(
                  'Manage the DeepL API Free keys used for lyrics translation.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
              if (hasKeys && inlineAction) _addButton(enabled: canAdd),
            ],
          ),
          if (hasKeys && !inlineAction)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: _addButton(enabled: canAdd),
            ),
        ],
      ),
    );
  }

  Widget _empty({required bool canAdd}) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return PreferenceCard(
      key: const ValueKey('deepl-empty-state'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            spacing: 12,
            children: [
              Container(
                width: 58,
                height: 58,
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  borderRadius: BorderRadius.circular(19),
                ),
                child: Icon(
                  Icons.vpn_key_rounded,
                  color: colors.onPrimaryContainer,
                  size: 28,
                ),
              ),
              Text(
                'Add your first API key',
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                'Paste a key from your DeepL account. Auralis verifies it before saving.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
              _addButton(enabled: canAdd),
            ],
          ),
        ),
      ),
    );
  }

  Widget _accountQuota(DeepLQuota? quota) {
    final theme = Theme.of(context);
    final format = MaterialLocalizations.of(context).formatDecimal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 7,
      children: [
        Text('Account quota', style: theme.textTheme.titleSmall),
        if (quota == null)
          const Text('Account quota unavailable')
        else ...[
          Text(
            format((quota.limit - quota.used).clamp(0, quota.limit)),
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          Text(
            'Characters remaining this billing period',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          LinearProgressIndicator(
            minHeight: 7,
            value: quota.limit == 0
                ? 1
                : (quota.used / quota.limit).clamp(0.0, 1.0),
            semanticsLabel: 'Account quota used',
          ),
          Text(
            '${format(quota.used)} of ${format(quota.limit)} account characters used',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  Widget _deviceUsage(DeepLKeyUsage key) {
    final theme = Theme.of(context);
    final format = MaterialLocalizations.of(context).formatDecimal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        Text(
          key.includesSyncedUsage
              ? 'Usage across linked devices'
              : 'Usage on this device',
          style: theme.textTheme.titleSmall,
        ),
        LayoutBuilder(
          builder: (context, box) {
            final columns =
                box.maxWidth >= 244 &&
                    MediaQuery.textScalerOf(context).scale(14) <= 21
                ? 2
                : 1;
            return Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (label, count) in [
                  ('Characters submitted', key.counts.submittedCharacters),
                  ('Characters billed', key.deviceCharacters),
                  ('Requests', key.counts.requests),
                  ('Translated segments', key.counts.translatedSegments),
                ])
                  Container(
                    width: (box.maxWidth - (columns - 1) * 8) / columns,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      color: theme.colorScheme.surfaceContainer,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        Text(
                          format(count),
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          label,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _keyCard(DeepLKeyUsage key) {
    final selected = widget.api.selectedId == key.id;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return PreferenceCard(
      key: ValueKey(('deepl-key-card', key.id)),
      selected: selected,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Row(
            spacing: 10,
            children: [
              const PreferenceIcon(Icons.key_rounded),
              Expanded(
                child: Text(
                  key.label,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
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
          if (selected)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  'Active key',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: colors.onPrimaryContainer,
                  ),
                ),
              ),
            ),
          LayoutBuilder(
            builder: (context, box) {
              final wide =
                  box.maxWidth >= 560 &&
                  MediaQuery.textScalerOf(context).scale(16) <= 22;
              final account = _accountQuota(key.quota);
              final device = _deviceUsage(key);
              return wide
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 24,
                      children: [
                        Expanded(child: account),
                        Expanded(child: device),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 16,
                      children: [account, device],
                    );
            },
          ),
          if (key.refreshError case final error?)
            Text(error, style: TextStyle(color: colors.error)),
          if (!selected)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton.tonal(
                onPressed: () => _save(() => widget.api.select(key.id)),
                child: const Text('Use key'),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.api,
    builder: (context, _) {
      final keys = widget.api.keys;
      final canAdd =
          !_refreshing && _error == null && keys.length < DeepLApi.maxKeys;
      return SettingsScaffold(
        title: 'DeepL API keys',
        parent: 'Lyrics & translation',
        maxWidth: _pageWidth,
        actions: [
          if (keys.isNotEmpty || _error != null)
            IconButton.filledTonal(
              tooltip: 'Refresh account usage',
              onPressed: _refreshing ? null : _refresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
        ],
        body: ListView(
          key: const PageStorageKey('deepl-keys'),
          padding: const EdgeInsets.only(bottom: 16),
          children: [
            _header(hasKeys: keys.isNotEmpty, canAdd: canAdd),
            if (_refreshing) ...[
              const SizedBox(height: 8),
              const LinearProgressIndicator(
                semanticsLabel: 'Refreshing DeepL usage',
              ),
            ],
            if (_error case final error?)
              SettingsActionTile(
                icon: Icons.error_outline_rounded,
                title: error,
                destructive: true,
              ),
            if (keys.isEmpty)
              _empty(canAdd: canAdd)
            else ...[
              PreferenceSection(
                title: 'Saved keys',
                description:
                    '${keys.length} of ${DeepLApi.maxKeys} keys. Keys on the same DeepL account share its quota.',
              ),
              for (final key in keys) _keyCard(key),
            ],
          ],
        ),
      );
    },
  );
}
