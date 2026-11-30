part of 'telegram_video_view.dart';

extension _VideoHome on _TelegramVideoViewState {
  Widget _home(BuildContext context) {
    final data = widget.music.settings.videoPlayback;
    final recent =
        data.history.values
            .where((entry) => _ready || entry.source.telegram == null)
            .toList()
          ..sort((a, b) => b.playedAt.compareTo(a.playedAt));
    final resume = recent.where((entry) {
      final position = data.positions[entry.source.id];
      if (position == null) return false;
      final runtime = data.durationOf(entry.source);
      return runtime == Duration.zero ||
          runtime - position > const Duration(seconds: 1);
    }).firstOrNull;
    final library = _library;
    final latest = library?.latest;
    final featured =
        resume?.source ??
        (latest == null ? null : VideoSource.telegram(latest));
    final resumeAt = resume == null ? null : data.positions[resume.source.id];
    final recentSources = recent
        .where((entry) => entry.source.id != resume?.source.id)
        .take(5)
        .map((entry) => entry.source);
    final channels = [
      if (library != null) library.channel,
      ..._channels.where(
        (channel) =>
            _videoSources.contains(channel.id) &&
            channel.id != library?.channel.id,
      ),
    ].take(5);

    final spotlight = _VideoSpotlight(
      key: const ValueKey('video-home-hero'),
      featured: featured,
      displayTitle: featured == null ? null : _displayTitle(featured),
      resumeAt: resumeAt,
      runtime: featured == null ? Duration.zero : data.durationOf(featured),
      connected: _ready,
      artwork: _spotlightArtwork(featured),
      onPressed: featured != null
          ? () => unawaited(_playHomeSource(featured))
          : _ready
          ? _showChannelSearch
          : widget.onConnect,
    );
    Widget channelShelf({bool vertical = false}) => _VideoHomeShelf(
      title: 'Your channels',
      cardWidth: 208,
      vertical: vertical,
      action: TextButton(
        onPressed: _showChannelSearch,
        child: const Text('All channels'),
      ),
      children: [
        for (final channel in channels)
          _homeChannel(channel, selected: channel.id == library?.channel.id),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        final desktop =
            box.maxWidth >= 980 &&
            channels.isNotEmpty &&
            MediaQuery.textScalerOf(context).scale(16) <= 24;
        return ListView(
          key: const PageStorageKey('video-home-scroll'),
          padding: EdgeInsets.only(bottom: _bottomPadding(context)),
          children: [
            const HomeWordmark(),
            const SizedBox(height: 14),
            if (desktop)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 20,
                children: [
                  Expanded(child: spotlight),
                  SizedBox(
                    key: const ValueKey('video-home-channel-rail'),
                    width: 300,
                    child: channelShelf(vertical: true),
                  ),
                ],
              )
            else
              spotlight,
            if (recentSources.isNotEmpty) ...[
              const SizedBox(height: 26),
              _VideoHomeShelf(
                title: 'Recently opened',
                cardWidth: 225,
                children: [
                  for (final source in recentSources)
                    _homeRecentCard(source, data),
                ],
              ),
            ],
            if (!desktop && channels.isNotEmpty) ...[
              const SizedBox(height: 26),
              channelShelf(),
            ] else if (channels.isEmpty && featured != null && _ready) ...[
              const SizedBox(height: 14),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: _showChannelSearch,
                  icon: const Icon(Icons.explore_outlined),
                  label: const Text('Browse channels'),
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _spotlightArtwork(VideoSource? source) {
    const cinema = Image(
      image: AssetImage('assets/branding/video-home-cinema.webp'),
      fit: BoxFit.cover,
      alignment: Alignment(.35, -.35),
      excludeFromSemantics: true,
    );
    if (source == null) return cinema;
    const decodeSize = 640;
    final episodeArt = _historyArtwork(
      source,
      fallback: cinema,
      decodeSize: decodeSize,
    );
    return _homeSeriesArtwork(
      source,
      fallback: episodeArt ?? cinema,
      decodeSize: decodeSize,
      preferPoster: true,
    );
  }

  Widget _homeSeriesArtwork(
    VideoSource source, {
    required Widget fallback,
    int? decodeSize,
    bool preferPoster = false,
  }) {
    final channelId = int.tryParse(source.channelId ?? '');
    final repository = widget.channelMetadata;
    if (repository == null || channelId == null || !_ready) return fallback;
    final library = _library;
    return _VideoHomeSeriesArtwork(
      channelId: channelId,
      channelName: source.telegram!.source,
      repository: repository,
      knownMatch: library?.channel.id == channelId ? library?.metadata : null,
      fallback: fallback,
      decodeSize: decodeSize,
      preferPoster: preferPoster,
    );
  }

  Future<void> _playHomeSource(VideoSource source) {
    if (source.telegram case final Track video) return _play(video);
    return _launchPlayer([source], 0);
  }

  Widget _homeChannel(MusicChat channel, {required bool selected}) {
    return Builder(
      builder: (context) {
        final theme = Theme.of(context);
        final colors = theme.colorScheme;
        return Material(
          color: selected
              ? colors.primaryContainer
              : colors.surfaceContainerLow,
          shape: auralisSurfaceShape(colors, radius: 16, borderOpacity: .65),
          clipBehavior: Clip.antiAlias,
          child: Semantics(
            selected: selected,
            button: true,
            child: InkWell(
              onTap: () => _openHomeChannel(channel),
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(10, 11, 8, 11),
                child: Row(
                  children: [
                    ExcludeSemantics(
                      child: ClipOval(
                        child: SizedBox.square(
                          dimension: 40,
                          child: _VideoArtwork(
                            telegram: _telegram,
                            title: channel.title,
                            fileId: channel.photoFileId,
                            preview: channel.photoPreview,
                            placeholderIcon: Icons.video_library_outlined,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        channel.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: selected
                              ? colors.onPrimaryContainer
                              : colors.onSurface,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      selected
                          ? Icons.check_rounded
                          : Icons.chevron_right_rounded,
                      color: selected
                          ? colors.onPrimaryContainer
                          : colors.onSurfaceVariant,
                      size: 18,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _homeRecentCard(VideoSource source, VideoPlaybackData data) {
    final video = source.telegram;
    final title = _displayTitle(source);
    final watched = data.isWatched(source);
    const placeholder = Stack(
      fit: StackFit.expand,
      children: [
        Image(
          image: AssetImage('assets/branding/video-thumbnail-placeholder.webp'),
          fit: BoxFit.cover,
        ),
        Center(
          child: Icon(Icons.local_movies_outlined, color: Color(0xFFD4C6FA)),
        ),
      ],
    );
    const decodeSize = 480;
    final fallback = _homeSeriesArtwork(
      source,
      fallback: placeholder,
      decodeSize: decodeSize,
    );
    final artwork =
        _historyArtwork(source, fallback: fallback, decodeSize: decodeSize) ??
        fallback;
    return Builder(
      key: ValueKey(('home-recent', source.id)),
      builder: (context) {
        final theme = Theme.of(context);
        final colors = theme.colorScheme;
        return Material(
          color: colors.surfaceContainerLow,
          shape: auralisSurfaceShape(colors, radius: 18, borderOpacity: .5),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => unawaited(_playHomeSource(source)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ExcludeSemantics(child: artwork),
                      PositionedDirectional(
                        end: 8,
                        bottom: 8,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.primaryContainer,
                            shape: BoxShape.circle,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(7),
                            child: Icon(
                              Icons.play_arrow_rounded,
                              size: 18,
                              color: colors.onPrimaryContainer,
                            ),
                          ),
                        ),
                      ),
                      if (video != null)
                        PositionedDirectional(
                          start: 0,
                          end: 0,
                          bottom: 0,
                          child: _homeDownloadStatus(video),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 5, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 3),
                            DefaultTextStyle(
                              style:
                                  (theme.textTheme.labelMedium ??
                                          const TextStyle())
                                      .copyWith(color: colors.onSurfaceVariant),
                              child: VideoRuntimeLabel(
                                duration: data.durationOf(source),
                                lookup: _lookupVideoDuration(source),
                                status: watched
                                    ? 'Watched'
                                    : video?.source ?? 'On your device',
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (video != null) _videoActions(video, title),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _homeDownloadStatus(Track video) {
    final offline = _telegram.offline;
    return ListenableBuilder(
      listenable: offline,
      builder: (context, _) {
        if (offline.contains(video.id, video: true)) {
          return const Padding(
            padding: EdgeInsetsDirectional.only(start: 10, bottom: 9),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Icon(
                Icons.offline_pin_rounded,
                size: 19,
                color: Colors.white,
                semanticLabel: 'Available offline',
                shadows: [Shadow(blurRadius: 5, color: Colors.black)],
              ),
            ),
          );
        }
        final progress = offline.downloadProgress(video.id, video: true);
        if (progress == null) return const SizedBox.shrink();
        return ValueListenableBuilder<double?>(
          valueListenable: progress,
          builder: (context, fraction, _) => LinearProgressIndicator(
            value: fraction,
            minHeight: 3,
            semanticsLabel: 'Downloading video',
          ),
        );
      },
    );
  }
}

class _VideoHomeSeriesArtwork extends StatefulWidget {
  const _VideoHomeSeriesArtwork({
    required this.channelId,
    required this.channelName,
    required this.repository,
    required this.knownMatch,
    required this.fallback,
    this.decodeSize,
    required this.preferPoster,
  });

  final int channelId;
  final String channelName;
  final ChannelMetadataRepository repository;
  final Future<MetadataMatch>? knownMatch;
  final Widget fallback;
  final int? decodeSize;
  final bool preferPoster;

  @override
  State<_VideoHomeSeriesArtwork> createState() =>
      _VideoHomeSeriesArtworkState();
}

class _VideoHomeSeriesArtworkState extends State<_VideoHomeSeriesArtwork> {
  late Future<MetadataMatch> _match = _load();

  Future<MetadataMatch> _load() =>
      widget.knownMatch ??
      widget.repository.identify(widget.channelId, widget.channelName);

  @override
  void didUpdateWidget(_VideoHomeSeriesArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.channelId != widget.channelId ||
        oldWidget.channelName != widget.channelName ||
        oldWidget.repository != widget.repository ||
        oldWidget.knownMatch != widget.knownMatch) {
      _match = _load();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<MetadataMatch>(
    key: ValueKey((widget.channelId, widget.repository)),
    future: _match,
    builder: (context, snapshot) {
      final title = snapshot.data?.selected;
      final banner = title?.banner;
      final cover = widget.preferPoster ? title?.cover ?? banner : title?.cover;
      final poster = cover == null
          ? widget.fallback
          : MetadataArtwork(
              key: ValueKey(cover),
              repository: widget.repository,
              url: cover,
              decodeSize: widget.decodeSize,
              fallback: widget.fallback,
            );
      if (widget.preferPoster || banner == null || banner == cover) {
        return poster;
      }
      return MetadataArtwork(
        key: ValueKey(banner),
        repository: widget.repository,
        url: banner,
        decodeSize: widget.decodeSize,
        fallback: poster,
      );
    },
  );
}

class _VideoSpotlight extends StatelessWidget {
  const _VideoSpotlight({
    super.key,
    required this.featured,
    required this.displayTitle,
    required this.resumeAt,
    required this.runtime,
    required this.connected,
    required this.artwork,
    required this.onPressed,
  });

  final VideoSource? featured;
  final String? displayTitle;
  final Duration? resumeAt;
  final Duration runtime;
  final bool connected;
  final Widget artwork;
  final VoidCallback? onPressed;
  static const _background = Color(0xFF17111E);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final source = featured;
    final position = resumeAt;
    final detail = position != null
        ? _VideoResumeProgress(position: position, runtime: runtime)
        : Text(
            source != null
                ? source.telegram?.source ?? 'On your device'
                : connected
                ? 'Discover videos in your Telegram channels.'
                : 'Connect Telegram to start watching.',
            style: theme.textTheme.bodyMedium?.copyWith(color: Colors.white70),
          );
    final button = FilledButton.icon(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: colors.primaryFixed,
        foregroundColor: colors.onPrimaryFixed,
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      icon: Icon(
        source != null
            ? Icons.play_arrow_rounded
            : connected
            ? Icons.explore_outlined
            : Icons.send_rounded,
        size: 20,
      ),
      label: Text(
        source != null
            ? (position == null ? 'Play video' : 'Resume')
            : connected
            ? 'Browse videos'
            : 'Connect Telegram',
      ),
    );

    return ClipRRect(
      borderRadius: BorderRadius.circular(26),
      child: ColoredBox(
        color: _background,
        child: Stack(
          alignment: AlignmentDirectional.bottomStart,
          children: [
            Positioned.fill(
              child: ExcludeSemantics(
                child: RepaintBoundary(
                  child: source == null
                      ? artwork
                      : ImageFiltered(
                          imageFilter: ImageFilter.blur(
                            sigmaX: 22,
                            sigmaY: 22,
                            tileMode: TileMode.clamp,
                          ),
                          child: artwork,
                        ),
                ),
              ),
            ),
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0x6617111E), Color(0xEB17111E)],
                  ),
                ),
              ),
            ),
            LayoutBuilder(
              builder: (context, box) {
                final wide = box.maxWidth >= 670;
                final inset = wide ? 28.0 : 17.0;
                final contentWidth = box.maxWidth - inset * 2;
                final inlineFooter =
                    source != null &&
                    contentWidth >= 290 &&
                    MediaQuery.textScalerOf(context).scale(14) <= 18;
                final heading = Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (source != null) ...[
                      Text(
                        position == null
                            ? 'Latest from your channel'
                            : 'Continue watching',
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: colors.primaryFixed,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 5),
                    ],
                    Semantics(
                      header: true,
                      child: Text(
                        displayTitle ?? 'Find your next watch',
                        maxLines: source == null ? null : 3,
                        overflow: source == null ? null : TextOverflow.ellipsis,
                        style:
                            (wide
                                    ? theme.textTheme.displaySmall
                                    : theme.textTheme.headlineMedium)
                                ?.copyWith(
                                  color: Colors.white,
                                  height: 1.08,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: wide ? -1.15 : -.65,
                                ),
                      ),
                    ),
                  ],
                );
                return Padding(
                  padding: EdgeInsets.fromLTRB(
                    inset,
                    source == null ? 110 : 22,
                    inset,
                    21,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (source == null)
                        heading
                      else
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          spacing: wide ? 28 : 16,
                          children: [
                            Expanded(child: heading),
                            SizedBox(
                              key: const ValueKey('video-home-poster'),
                              width: math.min(
                                contentWidth * .43,
                                wide ? 208.0 : 166.0,
                              ),
                              child: AspectRatio(
                                aspectRatio: 2 / 3,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(16),
                                    boxShadow: const [
                                      BoxShadow(
                                        color: Colors.black38,
                                        blurRadius: 16,
                                        offset: Offset(0, 7),
                                      ),
                                    ],
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(16),
                                    child: ExcludeSemantics(child: artwork),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      SizedBox(height: source == null ? 10 : 22),
                      if (inlineFooter)
                        Row(
                          spacing: 16,
                          children: [
                            Expanded(child: detail),
                            button,
                          ],
                        )
                      else ...[
                        detail,
                        const SizedBox(height: 10),
                        Align(
                          alignment: source == null
                              ? AlignmentDirectional.centerStart
                              : AlignmentDirectional.centerEnd,
                          child: button,
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _VideoResumeProgress extends StatelessWidget {
  const _VideoResumeProgress({required this.position, required this.runtime});

  final Duration position, runtime;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final style = theme.textTheme.labelMedium?.copyWith(
      color: Colors.white,
      fontWeight: FontWeight.w600,
    );
    if (runtime <= Duration.zero) {
      return Text('Resume at ${clockText(position)}', style: style);
    }
    final fraction = (position.inMicroseconds / runtime.inMicroseconds).clamp(
      0.0,
      1.0,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 8,
          runSpacing: 4,
          children: [
            Text('Resume at ${clockText(position)}', style: style),
            Text(
              '${clockText(runtime)} total',
              style: style?.copyWith(color: Colors.white70),
            ),
          ],
        ),
        const SizedBox(height: 7),
        Semantics(
          label: 'Playback progress',
          value: '${(fraction * 100).round()}%',
          child: ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: ColoredBox(
              key: const ValueKey('video-home-resume-progress'),
              color: Colors.white24,
              child: SizedBox(
                height: 7,
                child: FractionallySizedBox(
                  alignment: AlignmentDirectional.centerStart,
                  widthFactor: fraction,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.primaryFixed,
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _VideoHomeShelf extends StatelessWidget {
  const _VideoHomeShelf({
    required this.title,
    required this.cardWidth,
    required this.children,
    this.action,
    this.vertical = false,
  });

  final String title;
  final double cardWidth;
  final bool vertical;
  final List<Widget> children;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          children: [
            Semantics(
              header: true,
              child: Text(
                title,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                  letterSpacing: -.4,
                ),
              ),
            ),
            ?action,
          ],
        ),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, constraints) {
            const gap = 12.0;
            if (vertical) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: children,
              );
            }
            final wide = constraints.maxWidth >= 680;
            final width = math.min(cardWidth, constraints.maxWidth * .79);
            final items = [
              for (final child in children)
                SizedBox(width: width, child: child),
            ];
            return wide
                ? Wrap(spacing: gap, runSpacing: gap, children: items)
                : SingleChildScrollView(
                    key: PageStorageKey(title),
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      spacing: gap,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: items,
                    ),
                  );
          },
        ),
      ],
    );
  }
}
