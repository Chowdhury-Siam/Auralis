import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import 'app_popups.dart';
import 'external_links.dart';

import 'package:flutter/services.dart';

import 'storage.dart';

const currentReleaseVersion = '0.1.350';
const _notesUnavailable =
    'Could not load release notes. Try opening the release.';

String? formatReleaseNotes(Object? catalog, String version) {
  if (catalog is! Map || catalog['releases'] is! List) return null;
  for (final release in (catalog['releases'] as List).whereType<Map>()) {
    if (release['version'] != version || release['changes'] is! List) continue;
    final notes = (release['changes'] as List)
        .whereType<String>()
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .map((line) => '• $line')
        .join('\n\n');
    return notes.isEmpty ? null : notes;
  }
  return null;
}

Future<void> showReleaseChanges(
  BuildContext context,
  String version,
  FutureOr<String?> notes, {
  Uri? releasePage,
}) => showAuralisDialog<void>(
  context: context,
  builder: (c) => AuralisDialog(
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
                ScaffoldMessenger.of(c).showSnackBar(
                  const SnackBar(
                    content: Text('Could not open GitHub Releases.'),
                  ),
                );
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
Future<void> showInstalledChanges(BuildContext context, String version) async {
  String notes;
  try {
    final catalog = jsonDecode(
      await rootBundle.loadString('assets/release-notes.json'),
    );
    notes =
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
  await showInstalledChanges(context, version);
  if (!context.mounted) return;
  settings.lastSeenRelease = version;
  try {
    await settings.save();
  } catch (_) {
    /* Retry the notice next launch if storage failed. */
  }
}
