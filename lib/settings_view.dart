import 'package:flutter/material.dart';

import 'preference_widgets.dart';

enum SettingsSection {
  general('General', Icons.widgets_rounded),
  appearance('Appearance', Icons.palette_rounded),
  media('Lyrics & artwork', Icons.lyrics_rounded),
  video('Settings & diagnostics', Icons.settings_outlined),
  data('Data & sync', Icons.cloud_sync_rounded),
  cache('Cache management', Icons.storage_rounded),
  privacy('Privacy & security', Icons.lock_rounded),
  updates('App updates', Icons.system_update_alt_rounded),
  about('About', Icons.info_rounded);

  const SettingsSection(this.title, this.icon);
  final String title;
  final IconData icon;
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
    Widget tile(int i, {required bool first, required bool last}) =>
        SettingsActionTile(
          tileKey: ValueKey('settings-${sections[i].name}'),
          icon: sections[i].icon,
          title: sections[i].title,
          first: first,
          last: last,
          onTap: () => onSelected(sections[i]),
        );

    return LayoutBuilder(
      builder: (context, box) {
        final desktop =
            box.maxWidth >= 800 &&
            MediaQuery.textScalerOf(context).scale(16) <= 24;
        return ListView(
          key: const PageStorageKey('settings-directory'),
          padding: EdgeInsets.only(bottom: bottomPadding),
          children: [
            if (desktop)
              for (var i = 0; i < sections.length; i += 2)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    spacing: 12,
                    children: [
                      Expanded(child: tile(i, first: true, last: true)),
                      Expanded(
                        child: i + 1 < sections.length
                            ? tile(i + 1, first: true, last: true)
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ),
                )
            else
              for (var i = 0; i < sections.length; i++)
                tile(i, first: i == 0, last: i == sections.length - 1),
          ],
        );
      },
    );
  }
}
