import 'package:flutter/material.dart';

import 'listening.dart' show listeningTime, listeningDate;
import 'player.dart';
import 'preference_widgets.dart';
import 'stats_view.dart';
import 'video_playback_data.dart';

class WatchingStatsPage extends StatefulWidget {
  const WatchingStatsPage({super.key, required this.player});

  final PlayerController player;

  @override
  State<WatchingStatsPage> createState() => _WatchingStatsPageState();
}

enum _WatchingPeriod {
  today('Today'),
  week('This week'),
  month('This month'),
  year('This year'),
  all('All time');

  const _WatchingPeriod(this.label);
  final String label;
}

class _WatchingStatsPageState extends State<WatchingStatsPage> {
  _WatchingPeriod period = _WatchingPeriod.all;
  PlayerController get player => widget.player;

  @override
  Widget build(BuildContext context) => StatsPage(
    title: 'Watching stats',
    close: IconButton.filledTonal(
      tooltip: 'Close',
      onPressed: () => Navigator.pop(context),
      icon: const Icon(Icons.close_rounded, size: 20),
    ),
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      child: ListenableBuilder(
        listenable: player.viewChanges,
        builder: (context, _) {
          final data = player.settings.videoPlayback;
          final now = DateTime.now().toUtc();
          final from = switch (period) {
            _WatchingPeriod.today => now,
            _WatchingPeriod.week => now.subtract(
              Duration(days: now.weekday - 1),
            ),
            _WatchingPeriod.month => DateTime.utc(now.year, now.month),
            _WatchingPeriod.year => DateTime.utc(now.year),
            _WatchingPeriod.all => null,
          };
          final fromDay = from == null ? null : listeningDate(from);
          final telegram = data.watchingTotals(
            telegram: true,
            fromDay: fromDay,
          );
          final local = data.watchingTotals(telegram: false, fromDay: fromDay);
          final watchTime = telegram.milliseconds + local.milliseconds;
          final plays = telegram.plays + local.plays;
          return LayoutBuilder(
            builder: (context, box) {
              final largeText = MediaQuery.textScalerOf(context).scale(16) > 22;
              final overview = Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: ChoiceMenu<_WatchingPeriod>(
                      title: 'Watching period',
                      value: period,
                      values: _WatchingPeriod.values,
                      label: (value) => value.label,
                      onSelected: (value) => setState(() => period = value),
                    ),
                  ),
                  const SizedBox(height: 8),
                  StatsMetricCard(
                    label: 'Watch time',
                    value: listeningTime(watchTime),
                    icon: Icons.schedule_rounded,
                    highlighted: true,
                  ),
                  const SizedBox(height: 10),
                  if (box.maxWidth < 280 || largeText) ...[
                    _plays(plays),
                    const SizedBox(height: 10),
                    _watched(data),
                  ] else
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: _plays(plays)),
                          const SizedBox(width: 10),
                          Expanded(child: _watched(data)),
                        ],
                      ),
                    ),
                ],
              );
              final breakdown = _WatchingBreakdown(
                data: data,
                totalMilliseconds: watchTime,
                totalPlays: plays,
                fromDay: fromDay,
                period: period.label,
              );
              return box.maxWidth >= 730 && !largeText
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: overview),
                        const SizedBox(width: 16),
                        Expanded(child: breakdown),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        overview,
                        const SizedBox(height: 16),
                        breakdown,
                      ],
                    );
            },
          );
        },
      ),
    ),
  );

  Widget _plays(int plays) => StatsMetricCard(
    label: 'Video plays',
    value: '$plays',
    icon: Icons.play_circle_outline_rounded,
    secondary: true,
  );

  Widget _watched(VideoPlaybackData data) => StatsMetricCard(
    label: 'Videos marked watched',
    value: '${data.watchedCount}',
    icon: Icons.check_circle_outline_rounded,
  );
}

class _WatchingBreakdown extends StatelessWidget {
  const _WatchingBreakdown({
    required this.data,
    required this.totalMilliseconds,
    required this.totalPlays,
    required this.fromDay,
    required this.period,
  });

  final VideoPlaybackData data;
  final int totalMilliseconds, totalPlays;
  final String? fromDay;
  final String period;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return PreferenceCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Watching activity',
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            period,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          if (totalMilliseconds == 0 && totalPlays == 0) ...[
            const SizedBox(height: 16),
            const Text('Watch a video to start tracking your activity.'),
          ] else
            for (final (telegram, label, icon, accent) in [
              (true, 'Telegram', Icons.telegram, colors.primary),
              (false, 'On device', Icons.devices_rounded, colors.tertiary),
            ])
              _source(context, telegram, label, icon, accent),
        ],
      ),
    );
  }

  Widget _source(
    BuildContext context,
    bool telegram,
    String label,
    IconData icon,
    Color accent,
  ) {
    final theme = Theme.of(context);
    final (:milliseconds, :plays) = data.watchingTotals(
      telegram: telegram,
      fromDay: fromDay,
    );
    final time = listeningTime(milliseconds);
    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, size: 20, color: accent),
              const SizedBox(width: 10),
              Expanded(child: Text(label, style: theme.textTheme.titleSmall)),
            ],
          ),
          const SizedBox(height: 8),
          ExcludeSemantics(
            child: LinearProgressIndicator(
              value: totalMilliseconds == 0
                  ? 0
                  : milliseconds / totalMilliseconds,
              minHeight: 5,
              borderRadius: BorderRadius.circular(8),
              backgroundColor: theme.colorScheme.surfaceContainerHighest,
              color: accent,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            '$time · $plays ${plays == 1 ? 'play' : 'plays'}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
