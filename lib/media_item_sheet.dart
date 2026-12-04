import 'package:flutter/material.dart';

import 'app_popups.dart';
import 'models.dart';

class MediaItemAction {
  const MediaItemAction(
    this.id,
    this.label,
    this.icon, {
    this.primary = false,
    this.selected = false,
    this.destructive = false,
  });

  final String id, label;
  final IconData icon;
  final bool primary, selected, destructive;
}

List<(String, String)> mediaItemDetails(
  Track track, {
  required bool video,
  Duration? videoDuration,
}) => [
  ('Mode', video ? 'Video' : 'Music'),
  if (!video && track.artist.isNotEmpty) ('Artist', track.artist),
  if (track.source.isNotEmpty) ('Channel', track.source),
  if (video)
    ('Duration', videoDurationText(videoDuration ?? track.duration))
  else if (track.duration > Duration.zero)
    ('Duration', clockText(track.duration)),
  if (track.mime.isNotEmpty && track.mime != 'application/octet-stream')
    ('Format', track.mime),
  if (track.size > 0)
    (
      'File size',
      track.size >= 1024 * 1024
          ? '${(track.size / (1024 * 1024)).toStringAsFixed(1)} MB'
          : track.size >= 1024
          ? '${(track.size / 1024).toStringAsFixed(1)} KB'
          : '${track.size} bytes',
    ),
  if (video && (track.videoWidth ?? 0) > 0 && (track.videoHeight ?? 0) > 0)
    ('Resolution', '${track.videoWidth} × ${track.videoHeight}'),
];

/// Return a choice before running it, so playback and follow-up dialogs never
/// compete with a still-open modal route.
Future<String?> showMediaItemSheet({
  required BuildContext context,
  required String title,
  required String subtitle,
  required Widget artwork,
  required List<MediaItemAction> actions,
  required List<(String, String)> details,
  Map<String, Widget> detailValues = const {},
}) => showAuralisDialog<String>(
  context: context,
  builder: (_) => _MediaItemDialog(
    title: title,
    subtitle: subtitle,
    artwork: artwork,
    actions: actions,
    details: details,
    detailValues: detailValues,
  ),
);

class _MediaItemDialog extends StatefulWidget {
  const _MediaItemDialog({
    required this.title,
    required this.subtitle,
    required this.artwork,
    required this.actions,
    required this.details,
    required this.detailValues,
  });
  final String title, subtitle;
  final Widget artwork;
  final List<MediaItemAction> actions;
  final List<(String, String)> details;
  final Map<String, Widget> detailValues;

  @override
  State<_MediaItemDialog> createState() => _MediaItemDialogState();
}

class _MediaItemDialogState extends State<_MediaItemDialog> {
  bool _info = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget tab(String label, IconData icon, bool info) {
      final selected = _info == info;
      final shape = auralisOptionShape(colors, selected: selected);
      return Semantics(
        selected: selected,
        child: TextButton.icon(
          style: TextButton.styleFrom(
            backgroundColor: auralisOptionColor(colors, selected: selected),
            foregroundColor: selected
                ? colors.onPrimaryContainer
                : colors.onSurface,
            shape: shape,
            side: shape.side,
          ),
          onPressed: () => setState(() => _info = info),
          icon: Icon(icon, size: 16),
          label: Text(label),
        ),
      );
    }

    return AuralisDialog(
      width: 460,
      scrollKey: const ValueKey('media-item-sheet'),
      title: AuralisDialogTitle(
        widget.title,
        leading: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: SizedBox.square(dimension: 40, child: widget.artwork),
        ),
        actions: const [AuralisDialogClose(tooltip: 'Close actions')],
      ),
      description: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 6,
        children: [
          if (widget.subtitle.isNotEmpty)
            Text(widget.subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
          Wrap(
            spacing: 6,
            children: [
              tab('Options', Icons.tune_rounded, false),
              tab('Info', Icons.info_outline_rounded, true),
            ],
          ),
        ],
      ),
      content: _info
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (label, value) in widget.details)
                  AuralisOptionCard(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 2,
                        children: [
                          Text(
                            label,
                            style: Theme.of(context).textTheme.labelMedium
                                ?.copyWith(color: colors.primary),
                          ),
                          widget.detailValues[label] ??
                              SelectableText(
                                value,
                                contextMenuBuilder: auralisTextContextMenu,
                              ),
                        ],
                      ),
                    ),
                  ),
              ],
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final action in widget.actions)
                  AuralisChoiceTile(
                    key: ValueKey('media-action-${action.id}'),
                    title: Text(action.label),
                    leading: Icon(action.icon, size: 18),
                    selected: action.selected,
                    emphasized: action.primary,
                    destructive: action.destructive,
                    onTap: () => Navigator.pop(context, action.id),
                  ),
              ],
            ),
    );
  }
}
