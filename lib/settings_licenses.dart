import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'app_popups.dart';
import 'preference_widgets.dart';
import 'settings_view.dart';

class SettingsLicenses extends StatefulWidget {
  const SettingsLicenses({super.key, required this.version});

  final String version;

  @override
  State<SettingsLicenses> createState() => _SettingsLicensesState();
}

class _SettingsLicensesState extends State<SettingsLicenses> {
  late final _licenses = _loadLicenses();
  String? _selected;

  Future<Map<String, List<LicenseEntry>>> _loadLicenses() async {
    final packages = <String, List<LicenseEntry>>{};
    await for (final license in LicenseRegistry.licenses) {
      for (final package in license.packages) {
        (packages[package] ??= []).add(license);
      }
    }
    if (packages.isEmpty) return packages;
    final first = packages.keys.first;
    final names = packages.keys.skip(1).toList()
      ..sort(
        (left, right) => left.toLowerCase().compareTo(right.toLowerCase()),
      );
    return {
      first: packages[first]!,
      for (final name in names) name: packages[name]!,
    };
  }

  @override
  Widget build(BuildContext context) {
    final labels = MaterialLocalizations.of(context);
    return SettingsScaffold(
      title: labels.licensesPageTitle,
      parent: 'About',
      maxWidth: 1080,
      body: FutureBuilder<Map<String, List<LicenseEntry>>>(
        future: _licenses,
        builder: (context, snapshot) {
          final packages = snapshot.data;
          if (packages == null) {
            return Center(
              child: snapshot.hasError
                  ? Text('Could not load licenses. ${snapshot.error}')
                  : const CircularProgressIndicator(),
            );
          }
          final names = packages.keys.toList(growable: false);
          final selected = _selected ?? names.firstOrNull;
          return LayoutBuilder(
            builder: (context, box) {
              final wide =
                  selected != null &&
                  box.maxWidth >= 760 &&
                  MediaQuery.textScalerOf(context).scale(16) <= 24;
              final directory = ListView.builder(
                key: const PageStorageKey('license-directory'),
                primary: !wide,
                itemCount: names.length + 1,
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return SettingsActionTile(
                      icon: Icons.graphic_eq_rounded,
                      title: 'Auralis',
                      subtitle: '${widget.version} · Powered by Flutter',
                    );
                  }
                  final name = names[index - 1];
                  final entries = packages[name]!;
                  return SettingsActionTile(
                    icon: Icons.description_outlined,
                    title: name,
                    subtitle: labels.licensesPackageDetailText(entries.length),
                    accent: wide && selected == name,
                    onTap: () {
                      if (wide) {
                        setState(() => _selected = name);
                      } else {
                        Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => SettingsScaffold(
                              title: name,
                              parent: labels.licensesPageTitle,
                              body: _LicenseText(entries: entries),
                            ),
                          ),
                        );
                      }
                    },
                  );
                },
              );
              if (!wide) return directory;
              return Row(
                spacing: 12,
                children: [
                  Expanded(flex: 2, child: directory),
                  Expanded(
                    flex: 3,
                    child: _LicenseText(
                      key: ValueKey(selected),
                      entries: packages[selected]!,
                      title: selected,
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _LicenseText extends StatefulWidget {
  const _LicenseText({super.key, required this.entries, this.title});
  final List<LicenseEntry> entries;
  final String? title;

  @override
  State<_LicenseText> createState() => _LicenseTextState();
}

class _LicenseTextState extends State<_LicenseText> {
  late final _paragraphs = [
    for (final entry in widget.entries) ...entry.paragraphs,
  ];

  @override
  Widget build(BuildContext context) => SelectionArea(
    contextMenuBuilder: auralisSelectionContextMenu,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.title case final name?) PreferenceSection(title: name),
        Expanded(
          child: ListView.builder(
            primary: widget.title == null,
            padding: const EdgeInsets.only(bottom: 16),
            itemCount: _paragraphs.length,
            itemBuilder: (context, index) {
              final paragraph = _paragraphs[index];
              final centered =
                  paragraph.indent == LicenseParagraph.centeredIndent;
              return Padding(
                padding: EdgeInsetsDirectional.only(
                  start: centered ? 0 : paragraph.indent * 12,
                  bottom: 8,
                ),
                child: Text(
                  paragraph.text,
                  textAlign: centered ? TextAlign.center : TextAlign.start,
                ),
              );
            },
          ),
        ),
      ],
    ),
  );
}
