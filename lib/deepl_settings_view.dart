import 'dart:async';

import 'package:flutter/material.dart';

import 'app_navigation.dart';
import 'app_popups.dart';
import 'app_theme.dart';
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
                    decoration: const InputDecoration(
                      labelText: 'API Free key',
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
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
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
    return Material(
      key: const ValueKey('deepl-page-header'),
      shape: auralisSurfaceShape(colors, borderOpacity: .65),
      color: colors.surfaceContainer,
      clipBehavior: Clip.antiAlias,
      child: Ink(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: AlignmentDirectional.topStart,
            end: AlignmentDirectional.bottomEnd,
            colors: [
              Color.alphaBlend(
                colors.primary.withValues(alpha: .14),
                colors.surfaceContainer,
              ),
              colors.surfaceContainerLow,
            ],
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 14,
            children: [
              const PreferenceIcon(Icons.translate_rounded),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                spacing: 16,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 5,
                      children: [
                        Text(
                          'DeepL API keys',
                          style: theme.textTheme.headlineMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                            letterSpacing: -.7,
                          ),
                        ),
                        Text(
                          'Manage the DeepL API Free keys used for lyrics translation.',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (hasKeys && inlineAction) _addButton(enabled: canAdd),
                ],
              ),
              if (hasKeys && !inlineAction) _addButton(enabled: canAdd),
            ],
          ),
        ),
      ),
    );
  }

  Widget _empty({required bool canAdd}) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      key: const ValueKey('deepl-empty-state'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 36),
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
        Text('Usage on this device', style: theme.textTheme.titleSmall),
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
    return Card(
      key: ValueKey(('deepl-key-card', key.id)),
      margin: EdgeInsets.zero,
      shape: auralisSurfaceShape(colors, borderOpacity: .65),
      child: Padding(
        padding: const EdgeInsets.all(18),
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
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.api,
    builder: (context, _) {
      final keys = widget.api.keys;
      final theme = Theme.of(context);
      final canAdd =
          !_refreshing && _error == null && keys.length < DeepLApi.maxKeys;
      final padding = MediaQuery.sizeOf(context).width < 600 ? 16.0 : 24.0;
      return Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          titleSpacing: 0,
          title: AppPageWidth(
            maxWidth: _pageWidth,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: padding),
              child: Row(
                children: [
                  const BackButton(),
                  Expanded(
                    child: Text(
                      'Lyrics & translation',
                      style: theme.textTheme.titleSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (keys.isNotEmpty || _error != null)
                    IconButton.filledTonal(
                      tooltip: 'Refresh account usage',
                      onPressed: _refreshing ? null : _refresh,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                ],
              ),
            ),
          ),
        ),
        body: SafeArea(
          top: false,
          child: AppPageWidth(
            maxWidth: _pageWidth,
            child: ListView(
              padding: EdgeInsets.fromLTRB(padding, 12, padding, 28),
              children: [
                _header(hasKeys: keys.isNotEmpty, canAdd: canAdd),
                if (_refreshing) ...[
                  const SizedBox(height: 8),
                  const LinearProgressIndicator(
                    semanticsLabel: 'Refreshing DeepL usage',
                  ),
                ],
                const SizedBox(height: 18),
                if (_error case final error?)
                  Card(
                    margin: const EdgeInsets.only(bottom: 12),
                    child: ListTile(
                      leading: const Icon(Icons.error_outline_rounded),
                      title: Text(error),
                    ),
                  ),
                if (keys.isEmpty)
                  _empty(canAdd: canAdd)
                else ...[
                  Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('Saved keys', style: theme.textTheme.titleLarge),
                      Text(
                        '${keys.length} of ${DeepLApi.maxKeys} keys',
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    'Keys on the same DeepL account share its quota.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  for (final key in keys) ...[
                    _keyCard(key),
                    const SizedBox(height: 12),
                  ],
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}
