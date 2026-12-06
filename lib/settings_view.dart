import 'package:flutter/material.dart';

import 'preference_widgets.dart';

enum SettingsSection {
  general(
    'General',
    Icons.widgets_rounded,
    'Startup mode, repeat and library order',
  ),
  appearance(
    'Appearance',
    Icons.palette_rounded,
    'Navigation style and corner radius',
  ),
  media(
    'Lyrics management',
    Icons.lyrics_rounded,
    'Lyric sources, translations and API keys',
  ),
  video(
    'Settings & diagnostics',
    Icons.settings_outlined,
    'Playback, gestures and player controls',
  ),
  data(
    'Data & sync',
    Icons.storage_rounded,
    'Activity and backups',
  ),
  listenTogether(
    'Listen Together',
    Icons.groups_rounded,
    'Telegram bot and music delivery',
  ),
  cache(
    'Cache management',
    Icons.storage_rounded,
    'Review and clear temporary files',
  ),
  privacy(
    'Privacy & security',
    Icons.lock_rounded,
    'Telegram sign-in and device security',
  ),
  updates(
    'App updates',
    Icons.system_update_alt_rounded,
    'Installed version and update preferences',
  ),
  about('About', Icons.info_rounded, 'Release notes, setup and licenses');

  const SettingsSection(this.title, this.icon, this.description);
  final String title;
  final IconData icon;
  final String description;
}

class SettingsHeader extends StatelessWidget {
  const SettingsHeader({
    super.key,
    required this.title,
    this.titleKey,
    this.parent,
    required this.leading,
    this.actions = const [],
    this.compact = false,
  });

  final String title;
  final Key? titleKey;
  final String? parent;
  final Widget leading;
  final List<Widget> actions;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = MediaQuery.textScalerOf(context);
    final smallTitle = compact || text.scale(16) > 24;
    return Row(
      spacing: 10,
      children: [
        leading,
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (parent != null && !compact)
                Text(
                  parent!,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
              Semantics(
                header: true,
                child: Text(
                  title,
                  key: titleKey,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style:
                      (smallTitle
                              ? theme.textTheme.titleLarge
                              : theme.textTheme.headlineSmall)
                          ?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: -.35,
                          ),
                ),
              ),
            ],
          ),
        ),
        ...actions,
      ],
    );
  }
}

class SettingsBackButton extends StatelessWidget {
  const SettingsBackButton({
    super.key,
    required this.tooltip,
    required this.onPressed,
  });

  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return IconButton.filledTonal(
      tooltip: tooltip,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        backgroundColor: colors.primaryContainer,
        foregroundColor: colors.onPrimaryContainer,
      ),
      icon: const Icon(Icons.arrow_back_rounded, size: 20),
    );
  }
}

/// Gives routed settings the same header and content measure as the main shell.
class SettingsScaffold extends StatelessWidget {
  const SettingsScaffold({
    super.key,
    required this.title,
    required this.body,
    this.parent = 'Settings',
    this.leading,
    this.actions = const [],
    this.maxWidth = 760,
    this.onBack,
    this.footer,
  });

  final String title, parent;
  final Widget body;
  final Widget? leading, footer;
  final List<Widget> actions;
  final double maxWidth;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) => Scaffold(
    bottomNavigationBar: footer,
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 0),
            child: Column(
              spacing: 9,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SettingsHeader(
                  title: title,
                  parent: parent,
                  leading:
                      leading ??
                      SettingsBackButton(
                        tooltip: MaterialLocalizations.of(context)
                            .backButtonTooltip,
                        onPressed: onBack ?? () => Navigator.maybePop(context),
                      ),
                  actions: actions,
                ),
                Expanded(child: body),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class SettingsDirectory extends StatelessWidget {
  const SettingsDirectory({
    super.key,
    required this.sections,
    required this.onSelected,
    required this.bottomPadding,
  });
  final List<SettingsSection> sections;
  final ValueChanged<SettingsSection> onSelected;
  final double bottomPadding;

  @override
  Widget build(BuildContext context) {
    Widget tile(SettingsSection section, bool showDescription) =>
        SettingsActionTile(
          tileKey: ValueKey('settings-${section.name}'),
          icon: section.icon,
          title: section.title,
          subtitle: showDescription ? section.description : null,
          onTap: () => onSelected(section),
        );

    return LayoutBuilder(
      builder: (context, box) {
        final showDescription =
            MediaQuery.textScalerOf(context).scale(16) <= 24;
        final desktop = box.maxWidth >= 720 && showDescription;
        return ListView(
          key: const PageStorageKey('settings-directory'),
          padding: EdgeInsets.only(bottom: bottomPadding),
          children: [
            if (desktop)
              for (var i = 0; i < sections.length; i += 2)
                Row(
                  spacing: 8,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: tile(sections[i], showDescription)),
                    Expanded(
                      child: i + 1 < sections.length
                          ? tile(sections[i + 1], showDescription)
                          : const SizedBox.shrink(),
                    ),
                  ],
                )
            else
              for (final section in sections) tile(section, showDescription),
          ],
        );
      },
    );
  }
}
