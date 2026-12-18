import 'package:flutter/material.dart';

import 'preference_widgets.dart';
import 'settings_view.dart';

import 'data_backup.dart';

class BackupExportPage extends StatefulWidget {
  const BackupExportPage({
    super.key,
    required this.showTelegram,
    required this.telegramAvailable,
    required this.onExport,
  });

  final bool showTelegram, telegramAvailable;
  final Future<({bool saved, String? error})> Function(
    Set<BackupSection> sections,
    bool includeTelegram,
  )
  onExport;

  @override
  State<BackupExportPage> createState() => _BackupExportPageState();
}

class _BackupExportPageState extends State<BackupExportPage> {
  static const _groups = {
    'Activity': {
      BackupSection.recent: Icons.history_rounded,
      BackupSection.listening: Icons.insights_rounded,
      BackupSection.videoHistory: Icons.video_library_outlined,
      BackupSection.watching: Icons.bar_chart_rounded,
      BackupSection.videoBookmarks: Icons.bookmarks_outlined,
    },
    'Library': {
      BackupSection.playlists: Icons.playlist_play_rounded,
      BackupSection.favorites: Icons.favorite_border_rounded,
      BackupSection.channels: Icons.campaign_outlined,
      BackupSection.hiddenChannels: Icons.visibility_off_outlined,
    },
    'Preferences': {
      BackupSection.preferences: Icons.settings_outlined,
      BackupSection.musicPlayback: Icons.music_note_rounded,
      BackupSection.lyrics: Icons.lyrics_outlined,
      BackupSection.visualizer: Icons.graphic_eq_rounded,
      BackupSection.videoPlayback: Icons.play_circle_outline_rounded,
      BackupSection.videoControls: Icons.tune_rounded,
      BackupSection.videoSubtitles: Icons.subtitles_outlined,
    },
  };

  final _sections = BackupSection.values.toSet();
  late bool _includeTelegram = widget.telegramAvailable;
  bool _busy = false;
  String? _error;

  int get _selected => _sections.length + (_includeTelegram ? 1 : 0);
  int get _available =>
      BackupSection.values.length + (widget.telegramAvailable ? 1 : 0);

  void _selectAll(bool selected) => setState(() {
    _sections.clear();
    if (selected) _sections.addAll(BackupSection.values);
    _includeTelegram = selected && widget.telegramAvailable;
    _error = null;
  });

  Future<void> _export() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await widget.onExport(Set.of(_sections), _includeTelegram);
    if (!mounted) return;
    if (result.saved) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _busy = false;
        _error = result.error;
      });
    }
  }

  Widget _section({
    required IconData icon,
    required String title,
    required String description,
    required bool selected,
    required ValueChanged<bool>? onChanged,
  }) => PreferenceSwitch(
    icon: icon,
    title: Text(title),
    subtitle: Text(description),
    value: selected,
    onChanged: _busy ? null : onChanged,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return PopScope<void>(
      canPop: !_busy,
      child: SettingsScaffold(
        title: 'Export Backup',
        parent: 'Backup & Restore',
        maxWidth: 680,
        leading: IconButton.filledTonal(
          tooltip: 'Close export',
          onPressed: _busy ? null : () => Navigator.pop(context),
          icon: const Icon(Icons.close_rounded),
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PreferenceSection(
                title: 'Choose what to include in your backup.',
                description: '$_selected of $_available sections selected',
              ),
              for (final group in _groups.entries) ...[
                PreferenceSection(title: group.key),
                for (final MapEntry(key: section, value: icon)
                    in group.value.entries)
                  _section(
                    icon: icon,
                    title: section.label,
                    description: section.description,
                    selected: _sections.contains(section),
                    onChanged: (selected) => setState(() {
                      if (selected) {
                        _sections.add(section);
                      } else {
                        _sections.remove(section);
                      }
                      _error = null;
                    }),
                  ),
              ],
              if (widget.showTelegram) ...[
                const PreferenceSection(title: 'Account'),
                _section(
                  icon: Icons.lock_outline_rounded,
                  title: 'Include Telegram account',
                  description: widget.telegramAvailable
                      ? 'Adds your sign-in in a password-protected backup. Playback briefly pauses.'
                      : 'Connect Telegram to include your sign-in.',
                  selected: _includeTelegram,
                  onChanged: widget.telegramAvailable
                      ? (selected) =>
                            setState(() => _includeTelegram = selected)
                      : null,
                ),
              ],
            ],
          ),
        ),
        footer: Material(
          color: colors.surfaceContainer,
          child: SafeArea(
            top: false,
            child: Align(
              alignment: Alignment.center,
              heightFactor: 1,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_busy && ModalRoute.isCurrentOf(context) == true)
                        const LinearProgressIndicator(),
                      if (_error case final error?)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Semantics(
                            liveRegion: true,
                            child: Text(
                              error,
                              style: TextStyle(color: colors.error),
                            ),
                          ),
                        ),
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 10,
                        runSpacing: 8,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton.filledTonal(
                                tooltip: 'Select all',
                                onPressed: _busy || _selected == _available
                                    ? null
                                    : () => _selectAll(true),
                                icon: const Icon(Icons.select_all_rounded),
                              ),
                              const SizedBox(width: 8),
                              IconButton.filledTonal(
                                tooltip: 'Deselect all',
                                onPressed: _busy || _selected == 0
                                    ? null
                                    : () => _selectAll(false),
                                icon: const Icon(Icons.deselect_rounded),
                              ),
                            ],
                          ),
                          FilledButton.icon(
                            key: const ValueKey('export-backup-submit'),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 50),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                            ),
                            onPressed: _busy || _selected == 0 ? null : _export,
                            icon: const Icon(Icons.save_rounded),
                            label: const Text('Export Backup'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
