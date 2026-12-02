import 'package:flutter/material.dart';

import 'app_popups.dart';

class VideoSettingsDialog extends StatelessWidget {
  const VideoSettingsDialog({
    super.key,
    required this.title,
    required this.icon,
    required this.content,
    this.description,
    this.actions = const [],
    this.width = 560,
  });

  final String title;
  final String? description;
  final IconData icon;
  final Widget content;
  final List<Widget> actions;
  final double width;

  @override
  Widget build(BuildContext context) => AuralisDialog(
    title: AuralisDialogTitle(
      title,
      leading: AuralisDialogIcon(icon),
      actions: const [AuralisDialogClose(tooltip: 'Close settings dialog')],
    ),
    description: description == null ? null : Text(description!),
    content: content,
    actions: actions,
    width: width,
    scrollKey: ValueKey('video-settings-dialog-$title'),
  );
}

class VideoSettingsIcon extends StatelessWidget {
  const VideoSettingsIcon({super.key, required this.icon});
  final IconData icon;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: colors.primaryContainer,
        borderRadius: BorderRadius.circular(15),
      ),
      child: Icon(icon, size: 23, color: colors.onPrimaryContainer),
    );
  }
}

class VideoSettingsGroup extends StatelessWidget {
  const VideoSettingsGroup({
    super.key,
    required this.title,
    required this.children,
    this.description,
  });
  final String title;
  final String? description;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Material(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text(
                  title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (description != null) ...[
                const SizedBox(height: 4),
                Text(
                  description!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              ...children,
            ],
          ),
        ),
      ),
    );
  }
}
