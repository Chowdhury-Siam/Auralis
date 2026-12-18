part of 'video_library.dart';

class _VideoHistoryLayout extends StatelessWidget {
  const _VideoHistoryLayout({
    required this.content,
    required this.trailing,
    required this.embedded,
    required this.bottomPadding,
    required this.scrollHorizontally,
  });

  final Widget content;
  final Widget? trailing;
  final bool embedded;
  final bool scrollHorizontally;
  final double bottomPadding;

  @override
  Widget build(BuildContext context) {
    final horizontal = embedded ? 8.0 : 16.0;
    final header = Row(
      key: const ValueKey('video-collection-header'),
      children: [
        if (!embedded) const BackButton(),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Semantics(
              header: true,
              child: Text(
                'Video history',
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ),
        ?trailing,
      ],
    );
    if (scrollHorizontally) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: horizontal),
            child: header,
          ),
          Expanded(
            child: LibraryRefresh(
              horizontal: true,
              jumpButton: true,
              bottomInset: bottomPadding + 8,
              child: Padding(
                padding: EdgeInsets.only(bottom: bottomPadding),
                child: CustomScrollView(
                  key: const PageStorageKey('horizontal-video-history'),
                  scrollDirection: Axis.horizontal,
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.symmetric(horizontal: horizontal),
                      sliver: content,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }
    final scroll = CustomScrollView(
      key: const ValueKey('video-collection-scroll'),
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            horizontal,
            embedded ? 4 : 12,
            horizontal,
            8,
          ),
          sliver: SliverToBoxAdapter(child: header),
        ),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: horizontal),
          sliver: content,
        ),
        SliverToBoxAdapter(child: SizedBox(height: bottomPadding)),
      ],
    );
    if (embedded) {
      return AppPageWidth(
        maxWidth: 1120,
        child: LibraryRefresh(
          jumpButton: true,
          bottomInset: bottomPadding + 8,
          child: scroll,
        ),
      );
    }
    return Scaffold(
      body: SafeArea(child: AppPageWidth(maxWidth: 1120, child: scroll)),
    );
  }
}

class _EmptyVideoHistory extends StatelessWidget {
  const _EmptyVideoHistory();

  @override
  Widget build(BuildContext context) => const MediaStatusCard(
    key: ValueKey('video-collection-empty'),
    icon: Icons.history_rounded,
    title: 'A fresh start',
    description: 'Videos you open will appear here, with watched status and saved resume points.',
  );
}

class VideoEpisodePlaceholder extends StatelessWidget {
  const VideoEpisodePlaceholder({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        image: const DecorationImage(
          image: AssetImage('assets/branding/video-thumbnail-placeholder.webp'),
          fit: BoxFit.cover,
        ),
      ),
      child: Center(
        child: Icon(
          Icons.movie_outlined,
          color: Colors.white70,
          semanticLabel: 'Video artwork unavailable',
        ),
      ),
    );
  }
}

class _VideoHistoryDate extends StatelessWidget {
  const _VideoHistoryDate(this.day);
  final DateTime day;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    // Compare calendar days so daylight-saving changes do not shift groups.
    final days = DateTime.utc(
      now.year,
      now.month,
      now.day,
    ).difference(DateTime.utc(day.year, day.month, day.day)).inDays;
    final label = switch (days) {
      0 => 'Today',
      1 => 'Yesterday',
      >= 2 && < 7 => '$days days ago',
      _ => MaterialLocalizations.of(context).formatShortDate(day),
    };
    return Padding(
      key: ValueKey(('video-history-date', day)),
      padding: const EdgeInsets.fromLTRB(8, 16, 8, 10),
      child: Semantics(
        header: true,
        child: Text(
          label,
          style: Theme.of(context).textTheme.titleSmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _VideoHistoryCard extends StatelessWidget {
  const _VideoHistoryCard({
    super.key,
    required this.entry,
    required this.runtime,
    required this.position,
    required this.watched,
    required this.onTap,
    required this.onWatch,
    required this.onRemove,
    required this.onActions,
    this.lookupDuration,
    this.artwork,
    required this.displayTitle,
  });

  final VideoHistoryEntry entry;
  final Duration runtime;
  final Duration? position;
  final bool watched;
  final VoidCallback onTap, onWatch, onRemove;
  final ValueChanged<String> onActions;
  final Future<Duration?>? lookupDuration;
  final Widget? artwork;
  final String displayTitle;

  Widget _details(BuildContext context, Duration duration) {
    final local = entry.playedAt.toLocal();
    final time = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(local),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    final resume = position == null || position == Duration.zero
        ? null
        : '${clockText(position!)} / ${duration > Duration.zero ? clockText(duration) : '—:—'}';
    return Text(
      [time, ?resume].join(' · '),
      semanticsLabel: [
        time,
        if (resume != null) 'Resume at ${clockText(position!)}',
        if (watched) 'Watched',
      ].join(', '),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.bodySmall
          ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final poster = artwork ?? const VideoEpisodePlaceholder();
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      color: colors.surfaceContainerLow,
      elevation: 0,
      shape: auralisSurfaceShape(colors, radius: 18, borderOpacity: .35),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: () => onActions(displayTitle),
        onSecondaryTap: () => onActions(displayTitle),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(width: 52, height: 78, child: poster),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    if (runtime > Duration.zero || lookupDuration == null)
                      _details(context, runtime)
                    else
                      FutureBuilder<Duration?>(
                        future: lookupDuration,
                        builder: (context, snapshot) =>
                            _details(context, snapshot.data ?? Duration.zero),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: watched ? 'Mark as unwatched' : 'Mark as watched',
                isSelected: watched,
                constraints: const BoxConstraints(minWidth: 40, minHeight: 48),
                padding: const EdgeInsets.all(8),
                icon: const Icon(
                  Icons.radio_button_unchecked_rounded,
                  size: 22,
                ),
                selectedIcon: Icon(
                  Icons.check_circle_rounded,
                  size: 22,
                  color: colors.primary,
                ),
                onPressed: onWatch,
              ),
              IconButton(
                tooltip: 'Remove from history',
                constraints: const BoxConstraints(minWidth: 40, minHeight: 48),
                padding: const EdgeInsets.all(8),
                icon: const Icon(Icons.delete_outline_rounded, size: 22),
                onPressed: onRemove,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
