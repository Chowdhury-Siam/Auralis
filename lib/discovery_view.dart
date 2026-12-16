part of 'app.dart';

extension _DiscoveryPages on _PlayerShellState {
  Widget _sectionHeading(String title, {Widget? action}) {
    final heading = Semantics(
      header: true,
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleLarge
            ?.copyWith(fontWeight: FontWeight.w700),
      ),
    );
    if (action == null) return heading;
    return LayoutBuilder(
      builder: (context, box) {
        final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
        return box.maxWidth < 280 * scale
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [heading, action],
              )
            : Row(
                spacing: 8,
                children: [
                  Expanded(child: heading),
                  action,
                ],
              );
      },
    );
  }

  Widget _home() {
    final settings = player.settings;
    final now = DateTime.now();
    final day = now.year * 10000 + now.month * 100 + now.day;
    final revision = library.trackRevision;
    if (library.queryBacked) {
      final key = (
        library,
        revision,
        day,
        Object.hashAll(settings.recentIds),
        Object.hashAll(settings.favoriteIds),
      );
      if (_homeMusicKey != key) {
        _homeMusicKey = key;
        _homeMusicQuery = _queryHomeMusic(
          day,
          settings.recentIds,
          settings.favoriteIds,
        );
      }
      return FutureBuilder<(List<Track>, List<Track>, bool)>(
        key: ValueKey(key),
        future: _homeMusicQuery,
        builder: (_, snapshot) {
          final (recent, daily, familiar) =
              snapshot.data ?? (const <Track>[], const <Track>[], false);
          return _homeWithMusic(recent, daily, familiar);
        },
      );
    }
    final recent = _tracksForIds(settings.recentIds).take(12).toList();
    final cached = _dailyShuffle;
    final List<Track> mix;
    if (cached != null && cached.day == day && cached.revision == revision) {
      mix = cached.tracks;
    } else {
      mix = List<Track>.of(library.tracks)..shuffle(math.Random(day));
      _dailyShuffle = (day: day, revision: revision, tracks: mix);
    }
    final familiar = {
      for (final track in recent) track.artist,
      for (final id in settings.favoriteIds)
        if (library.trackById(id) case final Track track) track.artist,
    }..remove('');
    final picks = mix
        .where((track) => familiar.contains(track.artist))
        .take(8)
        .toSet();
    final daily = [
      ...picks,
      ...mix.where((track) => !picks.contains(track)).take(24 - picks.length),
    ];

    return _homeWithMusic(recent, daily, familiar.isNotEmpty);
  }

  Future<(List<Track>, List<Track>, bool)> _queryHomeMusic(
    int day,
    List<String> recentIds,
    Set<String> favoriteIds,
  ) async {
    final recent = await library.query<Track>({
      'view': 'ordered',
      'sort': 'title',
      'search': '',
      'ids': recentIds,
      'offset': 0,
      'limit': 12,
    });
    final mix = await library.query<Track>({
      'view': 'mix',
      'sort': 'title',
      'search': '',
      'ids': {...recentIds.take(12), ...favoriteIds}.toList(),
      'offset': 0,
      'limit': 24,
      'mix_seed': day,
      'revision': recent?.revision,
    });
    return (recent?.rows ?? [], mix?.rows ?? [], mix?.familiar ?? false);
  }

  Widget _homeWithMusic(List<Track> recent, List<Track> daily, bool familiar) {
    return LayoutBuilder(
      builder: (context, box) {
        final desktop =
            box.maxWidth >= 900 &&
            MediaQuery.textScalerOf(context).scale(16) <= 24;
        final mixCard = _homeMix(daily, familiar: familiar, desktop: desktop);
        final side = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            _homeRecent(recent, desktop: desktop),
            _homeStats(desktop: desktop),
          ],
        );
        return ListView(
          key: const PageStorageKey('home-scroll'),
          padding: EdgeInsets.only(bottom: _dockPadding),
          children: [
            if (!desktop) ...[const HomeWordmark(), const SizedBox(height: 10)],
            _homeHero(daily, desktop: desktop),
            _homePlaybackActions(),
            TelegramDownloads(
              downloads: telegram.offline,
              video: false,
              onPlay: (tracks, index) =>
                  player.playDownloads(telegram.offline, tracks, index),
            ),
            DeviceLibraryCard(
              library: telegram.deviceLibrary,
              video: false,
              onPlay: (queue) => player.playDeviceQueue(telegram.deviceLibrary, queue),
            ),
            SizedBox(height: desktop ? 20 : 16),
            if (desktop)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 20,
                children: [
                  Expanded(flex: 6, child: mixCard),
                  Expanded(flex: 4, child: side),
                ],
              )
            else ...[
              mixCard,
              const SizedBox(height: 18),
              side,
            ],
          ],
        );
      },
    );
  }

  Widget _homePlaybackActions() {
    final track = player.queuedResumeTrack;
    final actions = [
      if (track != null &&
          (telegram.ready || telegram.offline.contains(track.id, video: false)))
        _homePlaybackCard(
          icon: Icons.play_circle_outline_rounded,
          title: 'Resume',
          detail: track.title,
          tooltip: 'Resume ${track.title}',
          onTap: () => unawaited(player.setPlayback(true)),
        ),
      if (widget.rooms case final rooms?)
        ListenableBuilder(
          listenable: rooms,
          builder: (context, _) => _homePlaybackCard(
            icon: rooms.active
                ? Icons.spatial_audio_rounded
                : Icons.groups_rounded,
            title: 'Listen Together',
            detail: rooms.active ? 'Room active' : 'Host or join a room',
            tooltip: rooms.active
                ? 'Open your Listen Together room'
                : 'Listen Together',
            onTap: _listenTogether,
          ),
        ),
    ];
    if (actions.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: LayoutBuilder(
            builder: (context, box) {
              final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
              if (actions.length == 2 && box.maxWidth >= 336 * scale) {
                return IntrinsicHeight(
                  child: Row(
                    spacing: 8,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final action in actions) Expanded(child: action),
                    ],
                  ),
                );
              }
              return Column(
                spacing: 8,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: actions,
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _homePlaybackCard({
    required IconData icon,
    required String title,
    required String detail,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    final text = Theme.of(context).textTheme;
    return Tooltip(
      message: tooltip,
      excludeFromSemantics: true,
      child: DiscoveryCard(
        padding: EdgeInsets.zero,
        child: Semantics(
          button: true,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 60),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  spacing: 8,
                  children: [
                    Icon(icon, color: _colors.primary),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            title,
                            style: text.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            detail,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.bodySmall?.copyWith(
                              color: _colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _homeHero(List<Track> daily, {required bool desktop}) {
    final settings = player.settings;
    final hasMusic = daily.isNotEmpty;
    final prompt = telegram.reconnecting
        ? 'Reconnecting Telegram…'
        : !telegram.ready
        ? 'Connect Telegram to bring your music into Auralis.'
        : settings.musicChannels.isEmpty
        ? 'Choose the Telegram channels you want in your music library.'
        : library.loading
        ? 'Your mix will be ready when your tracks load.'
        : 'Refresh your library or choose a channel that has music.';

    void shuffle() {
      final shuffled = List<Track>.of(daily)..shuffle();
      unawaited(player.play(shuffled.first, from: shuffled));
    }

    final action = hasMusic
        ? desktop
              ? FilledButton.icon(
                  onPressed: shuffle,
                  icon: const Icon(Icons.shuffle_rounded),
                  label: const Text('Shuffle Daily Mix'),
                )
              : IconButton.filled(
                  tooltip: 'Shuffle Daily Mix',
                  onPressed: shuffle,
                  style: IconButton.styleFrom(minimumSize: const Size(60, 60)),
                  icon: const Icon(Icons.shuffle_rounded, size: 26),
                )
        : telegram.reconnecting
        ? const SizedBox.square(
            dimension: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : FilledButton.tonalIcon(
            onPressed: !telegram.ready ? _openTelegram : _openMusicChannels,
            icon: Icon(
              !telegram.ready
                  ? Icons.send_rounded
                  : Icons.library_music_rounded,
            ),
            label: Text(
              !telegram.ready
                  ? 'Connect Telegram'
                  : settings.musicChannels.isEmpty
                  ? 'Choose channels'
                  : 'Open Browse',
            ),
          );
    return DiscoveryHero(
      desktop: desktop,
      tracks: daily.take(4).toList(),
      artwork: (track, decodeWidth) => Artwork(
        seed: track.title,
        telegram: telegram,
        track: track,
        decodeWidth: decodeWidth,
      ),
      description: hasMusic ? 'A daily mix from your music library.' : prompt,
      action: action,
    );
  }

  Widget _homeMix(
    List<Track> daily, {
    required bool familiar,
    required bool desktop,
  }) {
    final previewCount = desktop && MediaQuery.sizeOf(context).height >= 850
        ? 6
        : 4;
    void playMix() => unawaited(player.play(daily.first, from: daily));
    return DiscoveryCard(
      key: const ValueKey('home-daily-mix'),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: desktop
                ? _colors.surfaceContainer
                : _colors.secondaryContainer,
            padding: EdgeInsets.symmetric(
              horizontal: desktop ? 20 : 16,
              vertical: 12,
            ),
            child: Row(
              spacing: 8,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Daily Mix',
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          color: desktop ? null : _colors.onSecondaryContainer,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      if (!desktop)
                        Text(
                          familiar
                              ? 'Familiar artists and fresh picks'
                              : 'From your library',
                          style: TextStyle(color: _colors.onSecondaryContainer),
                        ),
                    ],
                  ),
                ),
                if (daily.isNotEmpty)
                  desktop
                      ? FilledButton.tonalIcon(
                          onPressed: playMix,
                          icon: const Icon(Icons.play_arrow_rounded),
                          label: const Text('Play Daily Mix'),
                        )
                      : IconButton.filledTonal(
                          tooltip: 'Play Daily Mix',
                          onPressed: playMix,
                          icon: const Icon(Icons.play_arrow_rounded),
                        ),
              ],
            ),
          ),
          if (daily.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('Tracks from your library will appear here.'),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
              child: Column(
                children: [
                  for (final track
                      in _mixExpanded ? daily : daily.take(previewCount))
                    _trackTile(
                      track,
                      onPlay: () => player.play(track, from: daily),
                    ),
                ],
              ),
            ),
            if (daily.length > previewCount)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                child: TextButton.icon(
                  onPressed: _toggleMixExpanded,
                  icon: Icon(
                    _mixExpanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                  ),
                  label: Text(
                    _mixExpanded
                        ? 'Show fewer tracks'
                        : 'Show full mix (${daily.length})',
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _homeRecent(List<Track> recent, {required bool desktop}) {
    final section = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeading(
          'Recently played',
          action: IconButton.filledTonal(
            onPressed: _openRecent,
            tooltip: 'Open listening history',
            icon: const Icon(Icons.arrow_forward_rounded, size: 20),
          ),
        ),
        const SizedBox(height: 10),
        if (recent.isEmpty)
          Text(
            'Your recent tracks will appear here.',
            style: TextStyle(color: _colors.onSurfaceVariant),
          )
        else
          LayoutBuilder(
            builder: (context, box) {
              final compactText =
                  MediaQuery.textScalerOf(context).scale(16) <= 24;
              final twoColumnsAt = desktop ? 460 : (compactText ? 300 : 560);
              final columns = box.maxWidth >= twoColumnsAt ? 2 : 1;
              final short = MediaQuery.sizeOf(context).height < 850;
              final previewCount = desktop && columns == 1
                  ? (short ? 3 : 4)
                  : 6;
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (
                    var i = 0;
                    i < math.min(previewCount, recent.length);
                    i++
                  )
                    SizedBox(
                      width: (box.maxWidth - (columns - 1) * 8) / columns,
                      child: _recentPill(
                        recent[i],
                        recent,
                        i,
                        desktop: desktop,
                      ),
                    ),
                ],
              );
            },
          ),
      ],
    );
    return desktop
        ? DiscoveryCard(
            key: const ValueKey('home-recent-tracks'),
            child: section,
          )
        : section;
  }

  Widget _homeStats({required bool desktop}) => ListenableBuilder(
    key: const ValueKey('home-live-listening-stats'),
    listenable: player.statsChanges,
    builder: (context, _) {
      final stats = player.settings.listening;
      final top = stats.topTrack?.value;
      final summary = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('All time', style: TextStyle(color: _colors.onSurfaceVariant)),
          const SizedBox(height: 4),
          Text(
            listeningTime(stats.milliseconds),
            style: Theme.of(context).textTheme.headlineLarge
                ?.copyWith(fontWeight: FontWeight.w800),
          ),
          Text('${stats.plays} plays · ${stats.tracks.length} tracks'),
        ],
      );
      final topTrack = top == null
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Top track',
                  style: TextStyle(color: _colors.onSurfaceVariant),
                ),
                const SizedBox(height: 4),
                Tooltip(
                  message: top.title,
                  child: Text(
                    top.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            );
      return RepaintBoundary(
        child: DiscoveryCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _sectionHeading(
                'Listening stats',
                action: IconButton.filledTonal(
                  tooltip: 'Open listening stats',
                  onPressed: _stats,
                  icon: const Icon(Icons.arrow_forward_rounded, size: 20),
                ),
              ),
              const SizedBox(height: 8),
              if (desktop && topTrack != null)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 12,
                  children: [
                    Expanded(flex: 5, child: summary),
                    Expanded(flex: 4, child: topTrack),
                  ],
                )
              else ...[
                summary,
                if (topTrack != null) ...[const SizedBox(height: 10), topTrack],
              ],
              const SizedBox(height: 16),
              const Text(
                'Last 7 days',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              ListeningBars(
                points: listeningDays(stats, DateTime.now(), 7),
                height: 48,
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _recentPill(
    Track track,
    List<Track> queue,
    int index, {
    required bool desktop,
  }) {
    final active = player.current?.id == track.id;
    final (background, foreground) = desktop
        ? active
              ? (_colors.primaryContainer, _colors.onPrimaryContainer)
              : (_colors.surfaceContainer, _colors.onSurface)
        : discoveryColors(index, _colors);
    final labels = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          track.title,
          maxLines: desktop ? 2 : 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: foreground,
            fontWeight: FontWeight.w700,
            fontSize: desktop ? 13 : 12,
            height: desktop ? 1.2 : null,
          ),
        ),
        Text(
          track.artist,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: desktop && !active ? _colors.onSurfaceVariant : foreground,
            fontSize: desktop ? 12 : 11,
            height: desktop ? 1.2 : null,
          ),
        ),
      ],
    );
    return Material(
      color: background,
      borderRadius: BorderRadius.circular(desktop ? 14 : 24),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => player.play(track, from: queue),
        child: Container(
          constraints: desktop ? const BoxConstraints(minHeight: 64) : null,
          padding: desktop
              ? const EdgeInsets.fromLTRB(8, 8, 6, 8)
              : const EdgeInsets.fromLTRB(5, 5, 10, 5),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(desktop ? 8 : 18),
                child: SizedBox.square(
                  dimension: desktop ? 40 : 35,
                  child: Artwork(
                    seed: track.title,
                    telegram: telegram,
                    track: track,
                    small: true,
                  ),
                ),
              ),
              SizedBox(width: desktop ? 10 : 7),
              Expanded(
                child: desktop
                    ? Tooltip(message: track.title, child: labels)
                    : labels,
              ),
              _trackActions(
                track,
                onPlay: () => player.play(track, from: queue),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _refreshMusicBrowse() async {
    if (!telegram.ready || telegram.busy) {
      return;
    }
    telegram.clearChannelMediaCounts(video: false);
    await Future.wait([
      telegram.action(telegram.refreshChats),
      if (!library.saving && !library.loading && !_cachingLibrary) _refreshLibrary(),
    ]);
  }

  Widget _discover() {
    final query = _browseSearchOpen ? search.text.trim().toLowerCase() : '';
    final (:channels, :checking) = _matchingMusicChannels(query);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!_keyboardOpen && !_browseSearchOpen) ...[
          BrowseChannelsHeader(
            mode: AppInterface.music,
            channelCount: checking || channels.isEmpty ? null : channels.length,
            onSearch: _focusDiscovery,
          ),
          const SizedBox(height: 12),
        ],
        if (_browseSearchOpen) ...[
          InlineSearchField(
            key: const ValueKey('music-browse-search'),
            controller: search,
            focusNode: _discoveryFocus,
            onClose: _closeDiscoverySearch,
          ),
          const SizedBox(height: 8),
        ],
        if (telegram.ready && telegram.error != null) _banner(telegram.error!),
        if (library.error != null) _banner(library.error!),
        if (!_keyboardOpen &&
            (_cachingLibrary || _cacheReport?.scope == _libraryCacheScope))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: _libraryCacheStatus(),
            ),
          ),
        Expanded(
          child: LibraryRefresh(
            onRefresh: _refreshMusicBrowse,
            child: channels.isEmpty
                ? ListView(
                    padding: EdgeInsets.only(bottom: _dockPadding),
                    children: [_musicBrowseEmpty(query, checking: checking)],
                  )
                : _discoveryGrid(
                    key: const PageStorageKey('music-browse-grid'),
                    count: channels.length,
                    itemBuilder: (_, index) =>
                        _musicChannelTile(channels[index], index),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _discoveryGrid({
    required Key key,
    required int count,
    required IndexedWidgetBuilder itemBuilder,
  }) => GridView.builder(
    key: key,
    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
    padding: EdgeInsets.only(bottom: _dockPadding),
    gridDelegate: discoveryGridDelegate(context),
    itemCount: count,
    itemBuilder: itemBuilder,
  );

  ({List<MusicChat> channels, bool checking}) _matchingMusicChannels(
    String query,
  ) {
    if (!telegram.ready) return (channels: const [], checking: false);
    final settings = player.settings;
    final channels = {
      for (final channel in settings.selectedChannels) channel.id: channel,
      for (final channel in telegram.channels) channel.id: channel,
    };
    return matchingBrowseChannels(
      channels.values.where(
        (channel) => !settings.hiddenMusicChannelIds.contains(channel.id),
      ),
      query,
      (channel) =>
          telegram.browseChannelMatches(channel, mode: AppInterface.music),
    );
  }

  Widget _musicBrowseEmpty(String query, {required bool checking}) {
    if (telegram.reconnecting) {
      return const MediaStatusCard(
        icon: Icons.sync_rounded,
        title: 'Reconnecting Telegram…',
      );
    }
    if (!telegram.ready) {
      return MediaStatusCard(
        icon: Icons.send_rounded,
        title: 'Connect Telegram for your music',
        actions: [
          FilledButton.tonal(
            onPressed: _openTelegram,
            child: const Text('Connect Telegram'),
          ),
        ],
      );
    }
    return MediaStatusCard(
      icon: checking ? Icons.sync_rounded : Icons.search_off_rounded,
      title: checking
          ? 'Checking channels…'
          : query.isNotEmpty
          ? 'No matching channels'
          : 'No Telegram channels available',
      description: !checking && query.isEmpty
          ? 'Join a channel in Telegram, then pull down to refresh.'
          : null,
    );
  }

  Widget _musicChannelTile(MusicChat channel, int index) {
    final selected = library.selected(channel.id);
    return ChannelMediaCount(
      key: ValueKey(channel.id),
      count: library.trackCount(channel.id),
      estimate: () => telegram.channelMediaCount(channel.id, video: false),
      unit: 'track',
      selected: selected,
      builder: (subtitle) => DiscoveryTile(
        title: channel.title,
        subtitle: subtitle,
        icon: Icons.campaign_rounded,
        index: index,
        selected: selected,
        onTap: library.saving
            ? null
            : () => unawaited(library.select(channel, !selected)),
        onLongPress: library.saving ? null : () => _deleteMusicChannel(channel),
      ),
    );
  }

  Future<void> _deleteMusicChannel(MusicChat channel) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final confirmed = await confirmAuralisAction(
      context,
      title: 'Delete channel?',
      message: 'Remove “${channel.title}” from Auralis Music on this device?',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!mounted || !telegram.ready || confirmed != true) return;
    await library.hide(channel);
  }

  ArtistMerges get _artistMerges => ArtistMerges(
    player.settings.portableMedia[ArtistMerges.domain] ?? const {},
  );

  String _artistName(Track track, Map<String, String> aliases) {
    final name = ArtistMerges.rawName(track.artist);
    return aliases[ArtistMerges.key(name)] ?? name;
  }

  Future<void> _mergeArtists() async {
    final aliases = _artistMerges.resolve();
    final available = <String, String>{};
    for (final track in library.tracks.where((track) => track.artist.trim().isNotEmpty)) {
      final name = _artistName(track, aliases);
      available.putIfAbsent(ArtistMerges.key(name), () => name);
    }
    final names = available.values.toList()
      ..sort((a, b) => ArtistMerges.key(a).compareTo(ArtistMerges.key(b)));
    if (!library.queryBacked && names.length < 2) {
      _notice('Add music from at least two artists first.');
      return;
    }
    final selected = <String>{};
    String filter = '';
    String? target;
    final merge = await showAuralisDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, update) {
          final matches = names.where((name) => ArtistMerges.key(name).contains(filter)).toList();
          Widget option(String name) {
            final checked = selected.contains(name);
            return AuralisOptionCard(
              selected: checked,
              child: CheckboxListTile(
                title: Text(name),
                value: checked,
                onChanged: (value) => update(() {
                  if (value == true && selected.length < 41) {
                    selected.add(name);
                    target ??= name;
                  } else if (value == false) {
                    selected.remove(name);
                    if (target == name) target = selected.firstOrNull;
                  }
                }),
              ),
            );
          }

          return AuralisDialog(
            icon: Icons.merge_type_rounded,
            title: const Text('Merge artists'),
            scrollable: false,
            content: SizedBox(
              width: 440,
              height: MediaQuery.sizeOf(context).height * .50,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  TextField(
                    contextMenuBuilder: auralisTextContextMenu,
                    decoration: const InputDecoration(labelText: 'Find artists'),
                    onChanged: (value) => update(() => filter = ArtistMerges.key(value)),
                  ),
                  Flexible(
                    child: library.queryBacked
                        ? MusicQueryView<MusicBrowseArtist>(
                            queryKey: (library.trackRevision, filter),
                            read: (offset, limit, revision) => library.query({
                              'view': 'artists',
                              'sort': 'title',
                              'search': filter,
                              'aliases': aliases,
                              'offset': offset,
                              'limit': limit,
                              'revision': revision,
                            }),
                            empty: (_) => const Center(
                              child: Text('No matching artists'),
                            ),
                            fallback: (_) => const Center(
                              child: Text('Could not load artists'),
                            ),
                            builder: (count, rowAt, _) => ListView.builder(
                              itemCount: count,
                              itemBuilder: (_, index) {
                                final row = rowAt(index);
                                return row == null
                                    ? const SizedBox(height: 56)
                                    : option(row.name);
                              },
                            ),
                          )
                        : ListView.builder(
                            shrinkWrap: true,
                            itemCount: matches.length,
                            itemBuilder: (_, index) => option(matches[index]),
                          ),
                  ),
                  if (selected.length >= 2)
                    AuralisPopupMenu<String>(
                      tooltip: 'Keep artist name',
                      onSelected: (value) => update(() => target = value),
                      itemBuilder: (_) => [
                        for (final name in selected)
                          PopupMenuItem(
                            value: name,
                            padding: EdgeInsets.zero,
                            child: AuralisMenuRow(title: name, selected: target == name),
                          ),
                      ],
                      child: InputDecorator(
                        decoration: const InputDecoration(
                          labelText: 'Keep artist name',
                          suffixIcon: Icon(Icons.expand_more_rounded),
                        ),
                        child: Text(target ?? '', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
              FilledButton(
                onPressed: selected.length >= 2 && target != null
                    ? () => Navigator.pop(dialog, {
                          'target': target,
                          'aliases': selected.where((name) => name != target).toList(),
                        })
                    : null,
                child: const Text('Merge'),
              ),
            ],
          );
        },
      ),
    );
    if (!mounted || !ArtistMerges.valid(merge)) return;
    final random = math.Random.secure();
    final suffix = List.generate(
      8,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final timestamp = DateTime.now().microsecondsSinceEpoch.toString();
    final id = '${timestamp.padLeft(16, '0')}-$suffix';
    await _saveArtistMerge(id, merge);
  }

  Future<void> _undoArtistMerge() async {
    // A cloud pull can remove an operation while the dialog is open.
    final operations = Map.of(_artistMerges.operations);
    final ids = operations.keys.where((id) => ArtistMerges.valid(operations[id])).toList()
      ..sort((a, b) => b.compareTo(a));
    final id = await showAuralisDialog<String>(
      context: context,
      builder: (dialog) => AuralisDialog(
        title: const Text('Undo artist merge'),
        icon: Icons.undo_rounded,
        scrollable: false,
        content: SizedBox(
          width: 440,
          height: MediaQuery.sizeOf(dialog).height * .45,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: ids.length,
            itemBuilder: (_, index) {
              final item = operations[ids[index]] as Map;
              return AuralisChoiceTile(
                leading: const Icon(Icons.undo_rounded),
                title: Text(item['target'] as String),
                subtitle: Text((item['aliases'] as List).join(', ')),
                onTap: () => Navigator.pop(dialog, ids[index]),
              );
            },
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel'))],
      ),
    );
    if (mounted && id != null) await _saveArtistMerge(id, null);
  }

  Future<void> _saveArtistMerge(String id, Map<String, dynamic>? operation) async {
    final settings = player.settings;
    final operations = settings.portableMedia.putIfAbsent(ArtistMerges.domain, () => {});
    final previous = operations[id];
    if (operation == null) {
      operations.remove(id);
    } else {
      operations[id] = operation;
    }
    try {
      await settings.save();
      if (mounted) _selectArtist(null);
    } catch (_) {
      if (previous == null) {
        operations.remove(id);
      } else {
        operations[id] = previous;
      }
      if (mounted) _notice('Could not save the artist change.');
    }
  }

  Widget _musicArtists(List<Track> tracks) {
    final query = _musicQuery;
    final sort = player.settings.librarySort;
    final playCount = player.settings.listening.playCount;
    final artists = <String, ({String name, int? rank, int songCount})>{};
    final aliases = _artistMerges.resolve();
    final matching = <String>{};
    final stats = player.settings.listening;
    final indexKey = (library, library.trackRevision, stats, player.playCountRevision);
    final useNative = MusicArtistIndex.supports(tracks);
    final current = _artistIndexKey == indexKey && mapEquals(_artistIndexAliases, aliases);
    if (useNative && !current) {
      _prepareArtistIndex(tracks, aliases, indexKey);
      return const Center(child: CircularProgressIndicator());
    }
    if (_artistIndex case final index? when useNative) {
      for (final group in index) {
        if (!group.key.contains(query) && !group.aliases.any((alias) => alias.contains(query))) continue;
        matching.add(group.key);
        artists[group.key] = (
          name: group.name, songCount: group.count,
          rank: switch (sort) {
            LibrarySort.newest => group.latest == null ? null : -group.latest!,
            LibrarySort.oldest => group.first,
            LibrarySort.duration => group.duration,
            LibrarySort.mostPlayed => -group.plays,
            LibrarySort.title || LibrarySort.artist => 0,
          },
        );
      }
    } else {
    for (final track in tracks) {
      final name = _artistName(track, aliases);
      final key = name.toLowerCase();
      if (key.contains(query) || ArtistMerges.key(track.artist).contains(query)) {
        matching.add(key);
      }
      final previous = artists[key];
      final previousRank = previous?.rank;
      final rank = switch (sort) {
        LibrarySort.newest =>
          track.date == 0
              ? previousRank
              : math.min(previousRank ?? -track.date, -track.date),
        LibrarySort.oldest =>
          track.date == 0
              ? previousRank
              : math.min(previousRank ?? track.date, track.date),
        LibrarySort.duration =>
          track.duration == Duration.zero
              ? previousRank
              : (previousRank ?? 0) + track.duration.inMilliseconds,
        LibrarySort.mostPlayed => (previousRank ?? 0) - playCount(track.id),
        LibrarySort.title || LibrarySort.artist => 0,
      };
      artists[key] = (
        name: previous?.name ?? name,
        rank: rank,
        songCount: (previous?.songCount ?? 0) + 1,
      );
    }
    }
    if (matching.isEmpty) {
      return _empty(
        Icons.person_search_rounded,
        'No matching artists',
        'Try another artist name.',
      );
    }
    final keys = matching.toList()
      ..sort((a, b) {
        final order = switch ((artists[a]!.rank, artists[b]!.rank)) {
          (final int left, final int right) => left.compareTo(right),
          (null, int()) => 1,
          (int(), null) => -1,
          (null, null) => 0,
        };
        return order == 0 ? a.compareTo(b) : order;
      });
    Widget tile(BuildContext context, int index) {
        final (:name, :songCount, rank: _) = artists[keys[index]]!;
        return DiscoveryTile(
          key: ValueKey(keys[index]),
          title: name,
          subtitle: '$songCount ${songCount == 1 ? 'song' : 'songs'}',
          icon: Icons.person_rounded,
          index: index,
          onTap: () => _selectArtist(name),
        );
    }
    return _musicArtistGrid(keys.length, tile);
  }

  Widget _musicArtistGrid(int count, IndexedWidgetBuilder tile) {
    if (player.settings.libraryScrollDirection == LibraryScrollDirection.horizontal) {
      return LayoutBuilder(builder: (context, box) => Padding(
        padding: EdgeInsets.only(bottom: _dockPadding),
        child: CustomScrollView(
          key: const PageStorageKey('horizontal-music-artists'),
          scrollDirection: Axis.horizontal,
          slivers: [libraryHorizontalRows(
            itemCount: count,
            width: box.maxWidth - 22,
            estimatedRowHeight: 132,
            itemBuilder: (context, index) => SizedBox(height: 116, child: tile(context, index)),
          )],
        ),
      ));
    }
    return _discoveryGrid(
      key: const PageStorageKey('music-artists-grid'),
      count: count,
      itemBuilder: tile,
    );
  }
}
