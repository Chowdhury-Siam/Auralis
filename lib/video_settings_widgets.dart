import 'package:flutter/material.dart';

import 'app_popups.dart';
import 'preference_widgets.dart';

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
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      PreferenceSection(title: title, description: description),
      ...children,
    ],
  );
}
