import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import 'app_popups.dart';
import 'external_links.dart';
import 'stable_version.dart';
import 'storage.dart';

const currentReleaseVersion = '0.1.427';
const _maxReleaseNotesLength = 12000;
const _notesUnavailable =
    'Could not load release notes. Try opening the release.';

String limitReleaseNotes(String notes) => notes.length > _maxReleaseNotesLength
    ? notes.substring(0, _maxReleaseNotesLength)
    : notes;

String? formatReleaseNotes(Object? catalog, String version) {
  if (catalog is! Map || catalog['releases'] is! List) return null;
  for (final release in (catalog['releases'] as List).whereType<Map>()) {
    if (release['version'] != version || release['changes'] is! List) continue;
    final notes = _formatChanges(release['changes']);
    return notes.isEmpty ? null : notes;
  }
  return null;
}

String _formatChanges(Object? changes) => changes is List
    ? changes
          .whereType<String>()
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty)
          .map((line) => '• $line')
          .join('\n\n')
    : '';

String? formatUpdateReleaseNotes(
  Object? catalog, {
  required StableVersion installed,
  required StableVersion target,
}) {
  if (catalog is! Map || catalog['releases'] is! List) return null;
  final releases = <String, (StableVersion, String)>{};
  for (final release in (catalog['releases'] as List).whereType<Map>()) {
    final version = StableVersion.tryParse(release['version']);
    if (version == null ||
        version.compareTo(installed) <= 0 ||
        version.compareTo(target) > 0) {
      continue;
    }
    final notes = _formatChanges(release['changes']);
    if (notes.isNotEmpty) {
      releases.putIfAbsent(
        version.toString(),
        () => (version, limitReleaseNotes(notes)),
      );
    }
  }
  final latest = releases[target.toString()];
  if (latest == null) return null;
  if (releases.length == 1) return latest.$2;

  final ordered = releases.values.toList()
    ..sort((a, b) => a.$1.compareTo(b.$1));
  return [for (final (version, notes) in ordered) '$version\n\n$notes']
      .join('\n\n');
}

Future<void> showReleaseChanges(
  BuildContext context,
  String version,
  FutureOr<String?> notes, {
  Uri? releasePage,
}) => showAuralisDialog<void>(
  context: context,
  builder: (c) => AuralisDialog(
    clampScroll: true,
    icon: Icons.auto_awesome_rounded,
    title: Text('What’s new in $version'),
    content: switch (notes) {
      final Future<String?> pending => FutureBuilder<String?>(
        future: pending,
        builder: (context, snapshot) =>
            snapshot.connectionState == ConnectionState.done
            ? SelectableText(
                snapshot.data ?? _notesUnavailable,
                contextMenuBuilder: auralisTextContextMenu,
              )
            : const Text('Loading release notes…'),
      ),
      final String text => SelectableText(
        text,
        contextMenuBuilder: auralisTextContextMenu,
      ),
      null => const SelectableText(
        _notesUnavailable,
        contextMenuBuilder: auralisTextContextMenu,
      ),
    },
    actions: [
      if (releasePage != null)
        TextButton(
          onPressed: () async {
            try {
              await openExternalLink(releasePage.toString());
            } catch (_) {
              if (c.mounted) {
                showAuralisNotice(c, 'Could not open GitHub Releases.');
              }
            }
          },
          child: const Text('Open release'),
        ),
      FilledButton(
        onPressed: () => Navigator.pop(c),
        child: const Text('Close'),
      ),
    ],
  ),
);
Future<void> showInstalledChanges(
  BuildContext context,
  String version, {
  String? previousVersion,
}) async {
  String notes;
  try {
    final catalog = jsonDecode(
      await DefaultAssetBundle.of(context)
          .loadString('assets/release-notes.json'),
    );
    final installed = StableVersion.tryParse(previousVersion);
    final target = StableVersion.tryParse(version);
    final history = installed != null && target != null
        ? formatUpdateReleaseNotes(
            catalog,
            installed: installed,
            target: target,
          )
        : null;
    notes =
        history ??
        formatReleaseNotes(catalog, version) ??
        'Release notes are unavailable for this version.';
  } catch (_) {
    notes = 'Release notes could not be loaded. Please try again.';
  }
  if (context.mounted) await showReleaseChanges(context, version, notes);
}

Future<void> maybeShowWhatsNew(
  BuildContext context,
  AppSettings settings,
  String version,
) async {
  if (settings.lastSeenRelease == version) return;
  await showInstalledChanges(
    context,
    version,
    previousVersion: settings.lastSeenRelease,
  );
  if (!context.mounted) return;
  settings.lastSeenRelease = version;
  try {
    await settings.save();
  } catch (_) {
    /* Retry the notice next launch if storage failed. */
  }
}
