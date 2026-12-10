import 'package:flutter/material.dart';

import 'preference_widgets.dart';

enum SettingsSection {
  general(
    'Music playback',
    Icons.graphic_eq_rounded,
    'Crossfade and repeat',
    'automix audio queue song',
  ),
  video(
    'Video player',
    Icons.movie_outlined,
    'Autoplay, gestures and controls',
    'picture in picture pip preload next episode seek speed subtitles volume brightness '
        'snapshot gpu renderer refresh rate double tap touch shortcuts sensitivity zones '
        'swipe zoom space hold hide boost keyboard bindings command mpv decoder diagnostics',
  ),
  library(
    'Library',
    Icons.sort_rounded,
    'Scrolling, sort orders and title metadata',
    'horizontal vertical scroll alphabetical newest episodes most played sorting tmdb movie tv api token',
  ),
  media(
    'Lyrics & translation',
    Icons.lyrics_rounded,
    'Sources, languages and DeepL',
    'lyrics management fallback translator usage google mymemory lrclib api key',
  ),
  appearance(
    'Appearance & startup',
    Icons.palette_rounded,
    'Navigation, animations and startup view',
    'theme interface corners radius reduced motion access accessibility switch music video',
  ),
  privacy(
    'Accounts & sync',
    Icons.manage_accounts_outlined,
    'Telegram, cloud sync and sign-in',
    'privacy security logout worker cloudflare turso password device protection deploy proxy mtproto',
  ),
  listenTogether(
    'Listen Together',
    Icons.groups_rounded,
    'Telegram bot and track delivery',
    'rooms music invite bot token',
  ),
  data(
    'Storage & backup',
    Icons.storage_rounded,
    'Caches, backups and activity',
    'data space cache management clear delete export restore stats watch history listening watching',
  ),
  about(
    'About & updates',
    Icons.info_outline_rounded,
    'App version, releases and licenses',
    'download install version changelog what’s new setup wizard automatic',
  );

  const SettingsSection(this.title, this.icon, this.description, this.keywords);
  final String title;
  final IconData icon;
  final String description, keywords;

  bool matches(String query) {
    final searchable = '$title $description $keywords'.toLowerCase();
    return query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .every(searchable.contains);
  }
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
    required this.search,
    required this.onSelected,
    required this.bottomPadding,
  });
  final List<SettingsSection> sections;
  final TextEditingController search;
  final ValueChanged<SettingsSection> onSelected;
  final double bottomPadding;

  static const _groups = {
    'Playback & library': [
      SettingsSection.general,
      SettingsSection.video,
      SettingsSection.library,
      SettingsSection.media,
    ],
    'App & accounts': [
      SettingsSection.appearance,
      SettingsSection.privacy,
      SettingsSection.listenTogether,
    ],
    'Storage & support': [SettingsSection.data, SettingsSection.about],
  };

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final colors = Theme.of(context).colorScheme;
      final descriptions = MediaQuery.textScalerOf(context).scale(16) <= 24;
      final columns = box.maxWidth >= 720 && descriptions ? 2 : 1;
      final tileWidth = (box.maxWidth - (columns - 1) * 8) / columns;
      return ValueListenableBuilder<TextEditingValue>(
        valueListenable: search,
        builder: (context, value, searchField) {
          final groups = {
            for (final group in _groups.entries)
              group.key: group.value
                  .where(
                    (section) =>
                        sections.contains(section) &&
                        section.matches(value.text),
                  )
                  .toList(),
          }..removeWhere((_, matches) => matches.isEmpty);
          return SingleChildScrollView(
            key: const PageStorageKey('settings-directory'),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsets.only(bottom: bottomPadding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                searchField!,
                for (final group in groups.entries) ...[
                  PreferenceSection(title: group.key),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final section in group.value)
                        SizedBox(
                          width: tileWidth,
                          child: SettingsActionTile(
                            tileKey: ValueKey('settings-${section.name}'),
                            icon: section.icon,
                            title: section.title,
                            subtitle: descriptions ? section.description : null,
                            onTap: () {
                              FocusScope.of(context).unfocus();
                              onSelected(section);
                            },
                          ),
                        ),
                    ],
                  ),
                ],
                if (groups.isEmpty)
                  const PreferenceSection(
                    title: 'No matching settings',
                    description: 'Try a term like autoplay, lyrics or backups.',
                  ),
              ],
            ),
          );
        },
        child: Padding(
          padding: const EdgeInsets.only(bottom: 3),
          child: SearchBar(
            key: const ValueKey('settings-search'),
            controller: search,
            constraints: const BoxConstraints(minHeight: 48),
            hintText: descriptions ? 'Search settings' : 'Search',
            onSubmitted: (query) {
              final matches = sections.where(
                (section) => section.matches(query),
              );
              if (matches.length == 1) {
                FocusScope.of(context).unfocus();
                onSelected(matches.first);
              }
            },
            leading: Icon(
              Icons.search_rounded,
              color: colors.primary,
              size: 21,
            ),
            trailing: [
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: search,
                builder: (context, value, _) => value.text.isEmpty
                    ? const SizedBox.shrink()
                    : IconButton(
                        tooltip: 'Clear settings search',
                        onPressed: search.clear,
                        icon: const Icon(Icons.close_rounded),
                      ),
              ),
            ],
            elevation: const WidgetStatePropertyAll(0),
            backgroundColor: WidgetStatePropertyAll(
              colors.surfaceContainerHigh,
            ),
            shape: WidgetStatePropertyAll(
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(17)),
            ),
          ),
        ),
      );
    },
  );
}
