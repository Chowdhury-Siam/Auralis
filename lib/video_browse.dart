part of 'telegram_video_view.dart';

typedef _ChannelSetup = ({MetadataSources sources, VideoChannelMode mode});

const _videoPosterGridGap = 10.0;
const _threeVideoPosterMinWidth = 3 * 80.0 + 2 * _videoPosterGridGap;

extension _VideoBrowse on _TelegramVideoViewState {
  Future<void> _chooseChannel(
    MusicChat channel, {
    bool openLibrary = false,
    bool configureOnly = false,
  }) async {
    if (!_ready || _channelSetupOpen) return;
    final settings = widget.music.settings;
    final transport = _telegram.transport;
    final edits = VideoCatalogueEdits(PortableContent(settings), channel.id);
    FocusManager.instance.primaryFocus?.unfocus();
    _channelSetupOpen = true;
    final _ChannelSetup? choice;
    try {
      choice = await showAuralisDialog<_ChannelSetup>(
        context: context,
        builder: (_) => _VideoChannelSetupDialog(
          channel: channel.title,
          initial: (sources: edits.metadataSources, mode: edits.mode),
          tmdbConfigured: widget.channelMetadata?.tmdbConfigured == true,
          configureOnly: configureOnly,
        ),
      );
    } finally {
      _channelSetupOpen = false;
    }
    if (choice == null ||
        !mounted ||
        !_ready ||
        !identical(transport, _telegram.transport) ||
        settings.hiddenVideoChannelIds.contains(channel.id)) {
      return;
    }
    final previousSources = _metadataSourcesFor(channel.id);
    final sameChannel = _library?.channel.id == channel.id;
    final currentEdits = VideoCatalogueEdits(
      PortableContent(settings),
      channel.id,
    );
    final sourcesChanged = choice.sources != currentEdits.metadataSources;
    final modeChanged = choice.mode != currentEdits.mode;
    if (sourcesChanged) currentEdits.setMetadataSources(choice.sources);
    if (modeChanged) currentEdits.setMode(choice.mode);
    final selectionChanged = settings.videoChannelId != channel.id;
    settings.videoChannelId = channel.id;
    if (previousSources != choice.sources) _videoMetadata.remove(channel.id);
    if (!configureOnly) {
      _updateBrowse(() {
        _showSearchChannel = !openLibrary && _search.text.trim().isNotEmpty;
        if (openLibrary) _libraryCollection = 0;
      });
    }
    if (!sameChannel || previousSources != choice.sources) {
      unawaited(_browseChannel(channel));
    } else if (modeChanged) {
      _updateBrowse(_catalogueSettingsChanged);
    }
    if (openLibrary) _selectTab(2);
    if (!selectionChanged && !sourcesChanged && !modeChanged) return;
    try {
      await settings.save();
    } catch (_) {
      if (mounted) _notice('Could not save the video channel settings.');
    }
  }

  ({List<MusicChat> channels, bool checking}) _matchingChannels(
    String query, {
    int? folderId,
  }) {
    if (!_ready) return (channels: const [], checking: false);
    return matchingBrowseChannels(
      _channels.where(
        (channel) =>
            folderId == null ||
            _telegram.isChannelInFolder(channel.id, folderId),
      ),
      query,
      (channel) =>
          _telegram.browseChannelMatches(channel, mode: AppInterface.video),
    );
  }

  Widget _channelSearch(BuildContext context) {
    final query = _search.text.trim().toLowerCase();
    final (:channels, :checking) = _matchingChannels(
      query,
      folderId: _browseFolderId,
    );
    final padding = EdgeInsets.only(bottom: _bottomPadding(context));
    final showHeader = MediaQuery.viewInsetsOf(this.context).bottom == 0;
    final folders = _telegram.chatFolders;
    final collectionKey = ValueKey((query, _browseFolderId));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_ready && showHeader && !_browseSearchOpen) ...[
          BrowseChannelsHeader(
            mode: AppInterface.video,
            channelCount: checking || channels.isEmpty ? null : channels.length,
            onSearch: _openBrowseSearch,
          ),
          SizedBox(height: folders.isEmpty ? 4 : 8),
        ],
        if (_browseSearchOpen)
          InlineSearchField(
            key: const ValueKey('video-browse-search'),
            controller: _search,
            focusNode: _browseSearchFocus,
            onClose: _closeBrowseSearch,
            onChanged: (_) => _updateBrowse(() {}),
            onCleared: () => _updateBrowse(() {}),
            onSubmitted: (text) {
              final (:channels, :checking) = _matchingChannels(
                text.trim().toLowerCase(),
                folderId: _browseFolderId,
              );
              if (!checking && channels.length == 1) {
                unawaited(_chooseChannel(channels.single));
              }
            },
          ),
        if (_ready && showHeader && query.isNotEmpty && channels.isNotEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(4, 4, 4, 2),
            child: Semantics(
              header: true,
              child: Text(
                'Matching channels',
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ),
          ),
        if (_ready && showHeader && folders.isNotEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(top: 2, bottom: 8),
            child: Row(
              children: [
                for (final folder in folders)
                  Padding(
                    key: ValueKey(folder.id),
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 240),
                      child: AuralisChoiceChip(
                        label: folder.name,
                        selected: _browseFolderId == folder.id,
                        showCheckmark: false,
                        onSelected: () => _selectBrowseFolder(
                          _browseFolderId == folder.id ? null : folder.id,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          )
        else
          const SizedBox(height: 8),
        Expanded(
          child: LibraryRefresh(
            onRefresh: () => _refresh(browseFolders: true),
            child: channels.isEmpty
                ? ListView(
                    key: collectionKey,
                    padding: padding,
                    children: [_emptyBrowse(query, checking: checking)],
                  )
                : LayoutBuilder(
                    builder: (context, constraints) {
                      const gap = _videoPosterGridGap;
                      final width = constraints.maxWidth;
                      final minimumColumns = width >= _threeVideoPosterMinWidth
                          ? 3
                          : 2;
                      final columns = width < 210
                          ? 1
                          : math.max(
                              minimumColumns,
                              ((width + gap) / 178).floor(),
                            );
                      final tileWidth = (width - gap * (columns - 1)) / columns;
                      final visibleHeight =
                          constraints.maxHeight - padding.bottom;
                      return GridView.builder(
                        key: collectionKey,
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: padding,
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          mainAxisSpacing: gap,
                          crossAxisSpacing: gap,
                          mainAxisExtent: math.min(
                            tileWidth * 1.5,
                            math.max(128.0, visibleHeight),
                          ),
                        ),
                        itemCount: channels.length,
                        itemBuilder: (_, index) =>
                            _browseChannelTile(channels[index]),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  Widget _emptyBrowse(String query, {required bool checking}) {
    if (!_ready) return _connectState();
    if (checking) {
      return _emptyState(icon: Icons.sync_rounded, title: 'Checking channels…');
    }
    if (_browseFolderLoad case final loading?) {
      return FutureBuilder<bool>(
        future: loading,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          if (snapshot.data == false) {
            return _emptyState(
              icon: Icons.wifi_off_rounded,
              title: 'Could not load this folder',
              action: TextButton(
                onPressed: () => _selectBrowseFolder(_browseFolderId),
                child: const Text('Retry'),
              ),
            );
          }
          return _emptyState(
            icon: Icons.search_off_rounded,
            title: query.isEmpty
                ? 'No channels in this folder'
                : 'No matching channels in this folder',
          );
        },
      );
    }
    return _emptyState(
      icon: Icons.search_off_rounded,
      title: query.isEmpty
          ? 'No Telegram channels available'
          : 'No matching channels',
    );
  }

  Widget _browseChannelTile(MusicChat channel) {
    final selected = channel.id == _library?.channel.id;
    final artwork = _BrowseChannelArtwork(
      channel: channel,
      telegram: _telegram,
      repository: widget.channelMetadata,
      selected: selected,
      sources: _metadataSourcesFor(channel.id),
    );
    return ChannelMediaCount(
      key: ValueKey(channel.id),
      count: _videoCounts[channel.id],
      estimate: () => _telegram.channelMediaCount(channel.id, video: true),
      unit: 'video',
      selected: selected,
      builder: (subtitle) => _BrowsePoster(
        title: channel.title,
        subtitle: subtitle,
        selected: selected,
        artwork: artwork,
        onTap: () => unawaited(_chooseChannel(channel)),
        onLongPress: () => _deleteBrowseChannel(channel),
      ),
    );
  }

  Future<void> _deleteBrowseChannel(MusicChat channel) async {
    if (_deletingBrowseChannel) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final confirmed = await confirmAuralisAction(
      context,
      title: 'Delete channel?',
      message: 'Remove “${channel.title}” from Auralis Video on this device?',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!mounted || !_ready || confirmed != true || _deletingBrowseChannel) {
      return;
    }

    final settings = widget.music.settings;
    if (!settings.hiddenVideoChannelIds.add(channel.id)) return;
    final wasSelected = settings.videoChannelId == channel.id;
    if (wasSelected) settings.videoChannelId = null;
    _deletingBrowseChannel = true;
    try {
      await settings.save();
    } catch (_) {
      settings.hiddenVideoChannelIds.remove(channel.id);
      if (wasSelected) settings.videoChannelId ??= channel.id;
      if (mounted) {
        _updateBrowse(() {});
        _notice('Could not delete the channel. Please try again.');
      }
      return;
    } finally {
      _deletingBrowseChannel = false;
    }
    if (!mounted) return;
    _updateBrowse(() {
      _videoCounts.remove(channel.id);
      if (_library?.channel.id == channel.id) {
        _library = null;
        _showSearchChannel = false;
      }
    });
  }
}

class _VideoChannelSetupDialog extends StatefulWidget {
  const _VideoChannelSetupDialog({
    required this.channel,
    required this.initial,
    required this.tmdbConfigured,
    required this.configureOnly,
  });

  final String channel;
  final _ChannelSetup initial;
  final bool tmdbConfigured, configureOnly;

  @override
  State<_VideoChannelSetupDialog> createState() =>
      _VideoChannelSetupDialogState();
}

class _VideoChannelSetupDialogState extends State<_VideoChannelSetupDialog> {
  late MetadataSources _sources = widget.initial.sources;
  late VideoChannelMode _mode = widget.initial.mode;

  @override
  Widget build(BuildContext context) => AuralisDialog(
    title: Text(
      widget.configureOnly ? 'Channel preferences' : 'Set up video channel',
    ),
    description: Text(widget.channel),
    icon: Icons.video_library_outlined,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        const Text('Metadata sources'),
        ChoiceMenu<MetadataSources>(
          title: 'Metadata sources',
          value: _sources,
          values: MetadataSources.values,
          label: (source) => source.label,
          onSelected: (source) => setState(() => _sources = source),
        ),
        if (!widget.tmdbConfigured && _sources != MetadataSources.aniList)
          Text(
            'TMDB requires an API Read Access Token in Settings → Library.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        const SizedBox(height: 4),
        const Text('Channel organization'),
        ChoiceMenu<VideoChannelMode>(
          title: 'Channel organization',
          value: _mode,
          values: VideoChannelMode.values,
          label: (mode) => mode.label,
          onSelected: (mode) => setState(() => _mode = mode),
        ),
        Text(switch (_mode) {
          VideoChannelMode.automatic =>
            'Detect the best layout for this channel.',
          VideoChannelMode.singleSeries =>
            'Organize videos into seasons and editions.',
          VideoChannelMode.mixedMedia =>
            'Group videos into separate title collections.',
        }, style: Theme.of(context).textTheme.bodySmall),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () =>
            Navigator.pop(context, (sources: _sources, mode: _mode)),
        child: Text(widget.configureOnly ? 'Save' : 'Select channel'),
      ),
    ],
  );
}

class _BrowsePoster extends StatelessWidget {
  const _BrowsePoster({
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.artwork,
    required this.onTap,
    required this.onLongPress,
  });

  final String title;
  final String? subtitle;
  final bool selected;
  final Widget artwork;
  final VoidCallback onTap, onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      child: AuralisPressFeedback(
        builder: (context, states) => Material(
          color: colors.surfaceContainerLow,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: selected
                ? BorderSide(color: colors.primary, width: 2)
                : BorderSide.none,
          ),
          child: InkWell(
            statesController: states,
            onTap: onTap,
            onLongPress: onLongPress,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ExcludeSemantics(child: artwork),
                Align(
                  alignment: Alignment.bottomCenter,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          Colors.black.withValues(alpha: .88),
                        ],
                        stops: const [0, .56],
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(10, 44, 10, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w700,
                                height: 1.2,
                              ),
                            ),
                          ),
                          if (subtitle case final detail?) ...[
                            const SizedBox(height: 4),
                            Text(
                              detail,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: Colors.white70,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                if (selected)
                  PositionedDirectional(
                    top: 8,
                    end: 8,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.primaryContainer,
                        shape: BoxShape.circle,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          Icons.check_circle_rounded,
                          size: 18,
                          color: colors.onPrimaryContainer,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BrowseChannelArtwork extends StatefulWidget {
  const _BrowseChannelArtwork({
    required this.channel,
    required this.telegram,
    required this.repository,
    required this.selected,
    required this.sources,
  });

  final MusicChat channel;
  final TelegramService telegram;
  final ChannelMetadataRepository? repository;
  final bool selected;
  final MetadataSources sources;

  @override
  State<_BrowseChannelArtwork> createState() => _BrowseChannelArtworkState();
}

class _BrowseChannelArtworkState extends State<_BrowseChannelArtwork> {
  Future<MetadataMatch>? _match;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _BrowseChannelArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.channel.id != oldWidget.channel.id ||
        widget.channel.title != oldWidget.channel.title ||
        widget.repository != oldWidget.repository ||
        widget.selected != oldWidget.selected ||
        widget.sources != oldWidget.sources) {
      _load();
    }
  }

  void _load() {
    final repository = widget.repository;
    final channel = widget.channel;
    _match = widget.selected
        ? repository?.identifyFromSources(
            channel.id,
            channel.title,
            widget.sources,
          )
        : repository?.identifySavedFromSources(channel.id, widget.sources);
  }

  @override
  Widget build(BuildContext context) {
    final channel = widget.channel;
    final colors = Theme.of(context).colorScheme;
    final (background, foreground) = discoveryColors(channel.id.abs(), colors);
    final fallback = channel.photoFileId != null || channel.photoPreview != null
        ? _VideoChannelArtwork(
            telegram: widget.telegram,
            fileId: channel.photoFileId,
            preview: channel.photoPreview,
          )
        : ColoredBox(
            color: background,
            child: Center(
              child: Text(
                channel.title.trim().characters.firstOrNull?.toUpperCase() ??
                    '?',
                maxLines: 1,
                style: TextStyle(
                  color: foreground,
                  fontSize: 34,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          );
    final repository = widget.repository;
    if (repository == null) return fallback;
    return FutureBuilder<MetadataMatch>(
      future: _match,
      builder: (context, snapshot) {
        final cover = snapshot.data?.selected?.cover;
        if (cover == null) return fallback;
        return MetadataArtwork(
          key: ValueKey(cover),
          repository: repository,
          url: cover,
          poster: true,
          fallback: fallback,
        );
      },
    );
  }
}
