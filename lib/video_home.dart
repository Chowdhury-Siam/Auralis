part of 'telegram_video_view.dart';

extension _VideoHome on _TelegramVideoViewState {
  (VideoHistoryEntry?, Iterable<VideoSource>) _homeHistory(
    VideoPlaybackData data,
  ) {
    final recent =
        data.history.values.where((entry) => _available(entry.source)).toList()
          ..sort((a, b) => b.playedAt.compareTo(a.playedAt));
    final resume = recent.where((entry) {
      final position = data.positions[entry.source.id];
      if (position == null) return false;
      final runtime = data.durationOf(entry.source);
      return runtime == Duration.zero ||
          runtime - position > const Duration(seconds: 1);
    }).firstOrNull;
    final recentSources = recent
        .where((entry) => entry.source.id != resume?.source.id)
        .take(5)
        .map((entry) => entry.source);
    return (resume, recentSources);
  }

  void _cacheLibraryHomeArtwork(_VideoResults results) {
    final repository = widget.channelMetadata;
    if (repository == null ||
        _tab != 2 ||
        results.loading ||
        !identical(results, _library)) {
      return;
    }
    final (resume, recent) = _homeHistory(widget.music.settings.videoPlayback);
    for (final source in [?resume?.source, ...recent]) {
      final track = results.videos[source.telegram?.id];
      if (track == null) continue;
      final current = VideoSource.telegram(track);
      final cover = _episodePresentation(current, lookup: false).cover?.trim();
      if (cover != null && cover.isNotEmpty) {
        final key = _videoCoverKey(current);
        if (key != null) unawaited(repository.cacheVideoCover(key, cover));
      } else if (track.coverFileId != null || track.coverPreview != null) {
        unawaited(
          _loadTelegramVideoThumbnail(
            _telegram,
            repository,
            track,
            persistOnly: true,
          ),
        );
      }
    }
  }

  Widget _home(BuildContext context) {
    final data = widget.music.settings.videoPlayback;
    final (resume, recentSources) = _homeHistory(data);
    final latest = _library?.latest;
    final featured =
        resume?.source ??
        (latest == null ? null : VideoSource.telegram(latest));
    final resumeAt = resume == null ? null : data.positions[resume.source.id];
    final channels = _matchingChannels('').channels;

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
    return LayoutBuilder(
      builder: (context, box) {
        final desktop =
            box.maxWidth >= 980 &&
            channels.isNotEmpty &&
            MediaQuery.textScalerOf(context).scale(16) <= 24;
        final channelShelf = _VideoHomeShelf(
          title: 'Your channels',
          action: TextButton(
            onPressed: () => _showChannelSearch(resetFilters: true),
            child: const Text('All channels'),
          ),
          child: _homeChannelList(
            context,
            channels,
            vertical: desktop,
            cardWidth: math.min(208, box.maxWidth * .79),
          ),
        );
        return ListView(
          key: const PageStorageKey('video-home-scroll'),
          padding: EdgeInsets.only(bottom: _bottomPadding(context)),
          children: [
            const HomeWordmark(),
            const SizedBox(height: 14),
            if (desktop)
              Stack(
                children: [
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 320),
                    child: spotlight,
                  ),
                  PositionedDirectional(
                    key: const ValueKey('video-home-channel-rail'),
                    top: 0,
                    bottom: 0,
                    end: 0,
                    width: 300,
                    child: channelShelf,
                  ),
                ],
              )
            else
              spotlight,
            TelegramDownloads(
              downloads: _telegram.offline,
              video: true,
              onPlay: (tracks, index) => _launchPlayer(
                VideoTrackQueue(tracks),
                index,
              ),
            ),
            DeviceLibraryCard(
              library: _telegram.deviceLibrary,
              video: true,
              onPlay: (queue) => _launchPlayer(
                VideoTrackQueue(queue, onDevice: true), queue.selected,
              ),
            ),
            if (recentSources.isNotEmpty) ...[
              const SizedBox(height: 26),
              _VideoHomeShelf(
                title: 'Recently opened',
                child: _VideoHomeRecentCards(
                  children: [
                    for (final source in recentSources)
                      _homeRecentCard(source, data),
                  ],
                ),
              ),
            ],
            if (!desktop && channels.isNotEmpty) ...[
              const SizedBox(height: 26),
              channelShelf,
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
    return source == null ? cinema : _historyArtwork(source, 640, home: true);
  }

  Future<void> _playHomeSource(VideoSource source) async {
    if (source.telegram case final Track video) await _play(video);
  }

  Widget _homeChannelList(
    BuildContext context,
    List<MusicChat> channels, {
    required bool vertical,
    required double cardWidth,
  }) {
    final list = ListView.separated(
      key: PageStorageKey(('video-home-channel-list', vertical)),
      primary: false,
      scrollDirection: vertical ? Axis.vertical : Axis.horizontal,
      padding: EdgeInsets.zero,
      itemCount: channels.length,
      separatorBuilder: (_, _) =>
          SizedBox(height: vertical ? 8 : null, width: vertical ? null : 12),
      itemBuilder: (_, index) {
        final channel = channels[index];
        final card = _homeChannel(
          channel,
          selected: channel.id == _library?.channel.id,
        );
        return vertical ? card : SizedBox(width: cardWidth, child: card);
      },
    );
    if (vertical) return Expanded(child: list);
    final title = Theme.of(context).textTheme.titleSmall;
    final fontSize = MediaQuery.textScalerOf(context)
        .scale(title?.fontSize ?? 14);
    return SizedBox(
      height: 22 + math.max(40, fontSize * (title?.height ?? 1.5) * 2),
      child: list,
    );
  }

  Widget _homeChannel(MusicChat channel, {required bool selected}) {
    _savedVideoMetadata(channel.id, channel.title);
    final repository = widget.channelMetadata;
    final match = _videoMetadata[channel.id]?.match?.selected;
    final cover = match?.provider == 'AniList' ? match?.cover : null;
    final fallback = _VideoChannelArtwork(
      telegram: _telegram,
      fileId: channel.photoFileId,
      preview: channel.photoPreview,
    );
    final artwork = repository != null && cover != null
        ? MetadataArtwork(
            repository: repository,
            url: cover,
            decodeSize: 160,
            fallback: fallback,
          )
        : fallback;
    return Builder(
      key: ValueKey(('home-channel', channel.id)),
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
                        child: SizedBox.square(dimension: 40, child: artwork),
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
    final artwork = _historyArtwork(source, 480, home: true);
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
    required this.child,
    this.action,
  });

  final String title;
  final Widget child;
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
        child,
      ],
    );
  }
}

class _VideoHomeRecentCards extends StatelessWidget {
  const _VideoHomeRecentCards({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      const gap = 12.0;
      final width = math.min(225.0, constraints.maxWidth * .79);
      final items = [
        for (final child in children) SizedBox(width: width, child: child),
      ];
      return constraints.maxWidth >= 680
          ? Wrap(spacing: gap, runSpacing: gap, children: items)
          : SingleChildScrollView(
              key: const PageStorageKey('Recently opened'),
              scrollDirection: Axis.horizontal,
              child: Row(
                spacing: gap,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: items,
              ),
            );
    },
  );
}
