part of 'telegram_video_view.dart';

enum _CatalogueSort {
  title('Title (A–Z)'),
  newest('Recently added'),
  year('Release year');

  const _CatalogueSort(this.label);
  final String label;
}

enum _CollectionAction { metadata, rename, merge, split, resetMetadata }

extension _MixedVideoLibrary on _TelegramVideoViewState {
  VideoChannelMode _catalogueModeFor(String channel) {
    final results = _library;
    if (results?.channel.id.toString() == channel) {
      return results!.catalogue.mode;
    }
    final id = int.tryParse(channel);
    return id == null
        ? VideoChannelMode.automatic
        : VideoCatalogueEdits(PortableContent(widget.music.settings), id).mode;
  }

  void _catalogueSettingsChanged() {
    final results = _library;
    if (mounted && results != null && results.catalogue.refreshEdits()) {
      results.catalogueDetails.clear();
      results.catalogueEditions.clear();
      _reloadActiveCatalogue(results);
      _episodeChanges.value++;
    }
  }

  void _reloadActiveCatalogue(_VideoResults results) {
    final page = results.cataloguePage;
    if (_tab != 2 ||
        _libraryCollection != 0 ||
        _showingPlayer ||
        !results.mixed ||
        page == null ||
        page == uncategorizedVideos) {
      return;
    }
    if (results.catalogue.group(page) case final group?) {
      unawaited(_loadCatalogueDetails(results, group));
    }
  }

  Future<void> _saveCatalogue(_VideoResults results, VoidCallback edit) async {
    if (!mounted || !identical(results, _library)) return;
    try {
      _updateBrowse(() {
        edit();
        results.catalogue.refreshEdits();
        results.catalogueEditions.clear();
        results.catalogueDetails.clear();
      });
      _episodeChanges.value++;
      _reloadActiveCatalogue(results);
      await widget.music.settings.save();
    } catch (_) {
      if (mounted) _notice('Could not save the collection changes.');
    }
  }

  Widget _channelOrganization(_VideoResults results) => IconButton(
    key: const ValueKey('video-channel-organization'),
    tooltip: 'Channel organization',
    icon: const Icon(Icons.view_cozy_outlined),
    onPressed: () async {
      final mode = await showAuralisDialog<VideoChannelMode>(
        context: context,
        builder: (dialog) => AuralisDialog(
          title: const Text('Channel organization'),
          description: Text(results.channel.title),
          icon: Icons.view_cozy_outlined,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final mode in VideoChannelMode.values)
                ListTile(
                  title: Text(mode.label),
                  subtitle: Text(switch (mode) {
                    VideoChannelMode.automatic =>
                      'Detect collections from the videos in this channel',
                    VideoChannelMode.singleSeries =>
                      'Use the series, season and edition layout',
                    VideoChannelMode.mixedMedia =>
                      'Show a poster catalogue of individual titles',
                  }),
                  selected: mode == results.catalogue.mode,
                  leading: Icon(switch (mode) {
                    VideoChannelMode.automatic => Icons.auto_awesome_rounded,
                    VideoChannelMode.singleSeries =>
                      Icons.video_library_outlined,
                    VideoChannelMode.mixedMedia => Icons.grid_view_rounded,
                  }),
                  onTap: () => Navigator.pop(dialog, mode),
                ),
            ],
          ),
        ),
      );
      if (mode != null && mode != results.catalogue.mode) {
        await _saveCatalogue(
          results,
          () => results.catalogue.edits.setMode(mode),
        );
      }
    },
  );

  void _openCataloguePage(_VideoResults results, String? id) {
    if (!identical(results, _library)) return;
    FocusManager.instance.primaryFocus?.unfocus();
    _updateBrowse(() {
      results.cataloguePage = id;
      results.catalogueQuery = '';
    });
    final group = id == null ? null : results.catalogue.group(id);
    if (group != null && id != uncategorizedVideos) {
      unawaited(_loadCatalogueDetails(results, group));
    }
  }

  ChannelTitle? _catalogueTitle(
    _VideoResults results,
    VideoCatalogueGroup group,
  ) => group.pinned ?? results.catalogueTitles[group.id];

  Future<ChannelTitle?> _cataloguePreview(
    _VideoResults results,
    VideoCatalogueGroup group,
  ) {
    if (group.pinned != null) return Future.value(group.pinned);
    final repository = widget.channelMetadata;
    if (repository == null || group.name == 'Collection') {
      return Future.value(null);
    }
    return results.cataloguePreviews.putIfAbsent(group.id, () async {
      try {
        final kind = group.type == CatalogueType.anime
            ? MetadataKind.anime
            : group.type == CatalogueType.documentary
            ? MetadataKind.tvAndFilm
            : MetadataKind.any;
        final rows = await repository.search(group.name, kind: kind);
        final ranked = ChannelTitleMatcher.ranked(group.query, rows);
        var title = ChannelTitleMatcher.confident(group.query, ranked);
        if (title == null &&
            group.year != null &&
            identical(results, _library)) {
          final dated = await repository.search(group.query, kind: kind);
          title = ChannelTitleMatcher.confident(group.query, dated);
        }
        if (mounted &&
            identical(results, _library) &&
            widget.channelMetadata == repository &&
            results.catalogueTitles[group.id] == null) {
          _updateBrowse(() => results.catalogueTitles[group.id] = title);
          if (title != null) _episodeChanges.value++;
        }
        return title;
      } catch (_) {
        return null;
      }
    });
  }

  void _queueCataloguePreview(
    _VideoResults results,
    VideoCatalogueGroup group,
  ) {
    if (!mounted ||
        !identical(results, _library) ||
        _tab != 2 ||
        _libraryCollection != 0 ||
        results.cataloguePage != null ||
        _showingPlayer ||
        widget.channelMetadata == null ||
        group.pinned != null ||
        results.cataloguePreviews.containsKey(group.id)) {
      return;
    }
    if (results.cataloguePending.length >= 12) {
      results.cataloguePending.remove(results.cataloguePending.keys.first);
    }
    results.cataloguePending[group.id] = group;
    if (results.catalogueWorking) return;
    results.catalogueWorking = true;
    unawaited(() async {
      try {
        while (mounted &&
            identical(results, _library) &&
            _tab == 2 &&
            _libraryCollection == 0 &&
            !_showingPlayer &&
            results.cataloguePage == null &&
            results.cataloguePending.isNotEmpty) {
          final group = results.cataloguePending.remove(
            results.cataloguePending.keys.first,
          )!;
          await _cataloguePreview(results, group);
        }
      } finally {
        results.cataloguePending.clear();
        results.catalogueWorking = false;
      }
    }());
  }

  Future<void> _loadCatalogueDetails(
    _VideoResults results,
    VideoCatalogueGroup group,
  ) async {
    final repository = widget.channelMetadata;
    if (repository == null) return;
    bool active() =>
        mounted &&
        identical(results, _library) &&
        results.cataloguePage == group.id &&
        widget.channelMetadata == repository;
    final preview = await _cataloguePreview(results, group);
    if (!active() || preview == null) return;
    final signature = (preview.key, group.entries.length);
    if (results.catalogueDetails[group.id] == signature) return;
    results.catalogueDetails[group.id] = signature;
    try {
      if (preview.provider != 'AniList') {
        if (group.pinned != null) return;
        final title = await repository.titleDetails(preview);
        if (active()) {
          _updateBrowse(() => results.catalogueTitles[group.id] = title);
        }
        return;
      }
      final channel = MusicChat(results.channel.id, group.name);
      final match = MetadataMatch(
        selected: preview,
        manual: group.pinned != null,
      );
      final seasons = group.entries
          .map((entry) => entry.season)
          .whereType<int>()
          .toSet();
      final tracks = group.entries.map((entry) => entry.track).toList();
      final named = tracks
          .where((track) => needsNamedVideoEdition(track, channel, preview))
          .toList();
      final relations = await loadVideoChannelEditions(
        repository,
        preview,
        seasons,
        channel: channel,
        namedEditions: named,
        active: active,
      );
      if (!active()) return;
      final grouped = groupVideoChannelEditions(
        channel,
        tracks,
        match,
        relations,
      );
      _updateBrowse(() => results.catalogueEditions[group.id] = grouped);
      _episodeChanges.value++;
      final additional = await searchNamedVideoEditions(
        repository,
        named.where((track) => grouped.byVideo[track.id]?.title == null),
        active: active,
      );
      if (active() && additional.isNotEmpty) {
        _updateBrowse(() {
          results.catalogueEditions[group.id] = groupVideoChannelEditions(
            channel,
            tracks,
            match,
            relations,
            additionalTitles: additional,
          );
        });
        _episodeChanges.value++;
      }
    } catch (_) {
      // A failed edition lookup leaves the collection and its local rows usable.
      results.catalogueDetails.remove(group.id);
    } finally {
      if (!active() && results.catalogueDetails[group.id] == signature) {
        results.catalogueDetails.remove(group.id);
      }
    }
  }

  ({String title, String? cover}) _cataloguePresentation(
    _VideoResults results,
    VideoCatalogueEntry entry, {
    bool lookup = true,
  }) {
    final id = results.catalogue.groupId(entry.track.id);
    final group = id == null || id == uncategorizedVideos
        ? null
        : results.catalogue.group(id);
    final metadata = group == null ? null : _catalogueTitle(results, group);
    final edition = results.catalogueEditions[id]?.byVideo[entry.track.id];
    final season = edition?.season ?? entry.season;
    if (metadata?.provider == 'AniList' && entry.episode != null) {
      final name = animeCatalogueParts(edition?.title ?? metadata!).name;
      final query = (
        name: name,
        season: season,
        cour: edition?.cour ?? entry.part,
        special: entry.section == 'Specials',
        selected: metadata,
        manualEdition: false,
      );
      final repository = widget.channelMetadata;
      final identified = identifiedChannelEdition(query);
      final needsArtwork =
          edition?.title == null &&
          (identified?.cover == null || identified?.season == null);
      if (needsArtwork &&
          lookup &&
          repository != null &&
          !_animeEpisodeEditions.containsKey(query) &&
          _pendingAnimeEditions.add(query)) {
        unawaited(_loadEpisodeEdition(repository, query));
      }
      final resolved = _animeEpisodeEditions[query];
      final number = season ?? resolved?.season ?? identified?.season;
      return (
        title: number == null
            ? entry.displayTitle
            : animeEpisodeLabel(name, number, entry.episode!),
        cover: edition?.title?.cover ?? resolved?.cover ?? identified?.cover,
      );
    }
    return (
      title: entry.displayTitle,
      cover:
          edition?.title?.cover ??
          (metadata?.provider == 'AniList' && entry.edition != null
              ? null
              : metadata?.cover),
    );
  }

  List<Track> _catalogueQueue(VideoCatalogueIndex index, Track chosen) {
    final id = index.groupId(chosen.id);
    final group = id == null || id == uncategorizedVideos
        ? null
        : index.group(id);
    final current = index.entry(chosen.id);
    if (group == null || current == null) return [chosen];
    final eligible =
        group.entries
            .where(
              (entry) => current.edition != null
                  ? entry.section == current.section
                  : entry.edition == null,
            )
            .toList()
          ..sort(compareCatalogueEpisodes);
    return [for (final entry in eligible) entry.track];
  }

  Widget _mixedLibrary(BuildContext context, _VideoResults results) {
    final index = results.catalogue;
    final page = results.cataloguePage;
    final group = page == null ? null : index.group(page);
    final catalogue = page == null;
    final tracks = switch (page) {
      null => const <VideoCatalogueEntry>[],
      allCatalogueVideos => index.entries,
      _ => group?.entries ?? const <VideoCatalogueEntry>[],
    };
    final query = results.catalogueQuery.trim().toLowerCase();
    final rows = tracks
        .where((entry) => query.isEmpty || entry.searchable.contains(query))
        .toList();
    final groups = catalogue
        ? _filteredCatalogue(results, query)
        : const <VideoCatalogueGroup>[];
    final metadata = group == null ? null : _catalogueTitle(results, group);
    final title = switch (page) {
      null => results.channel.title,
      allCatalogueVideos => 'All Videos',
      uncategorizedVideos => 'Uncategorized',
      _ =>
        index.edits.label(page) ??
            metadata?.title ??
            group?.name ??
            'Collection',
    };
    final search = TextFormField(
      key: ValueKey(('video-catalogue-search', results.channel.id, page)),
      initialValue: results.catalogueQuery,
      onChanged: (value) => _updateBrowse(() => results.catalogueQuery = value),
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: catalogue ? 'Search titles or videos' : 'Search videos',
        prefixIcon: const Icon(Icons.search_rounded),
        border: auralisFieldBorder(),
        enabledBorder: auralisFieldBorder(),
        focusedBorder: auralisFieldBorder(),
        isDense: true,
      ),
    );
    return LibraryContentPanel(
      panelKey: const ValueKey(('video-library-panel', 0)),
      loading: results.loading,
      details: [
        Row(
          children: [
            if (!catalogue)
              IconButton(
                tooltip: 'Back to catalogue',
                onPressed: () => _openCataloguePage(results, null),
                icon: const Icon(Icons.arrow_back_rounded),
              ),
            Expanded(
              child: Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            if (group != null && page != uncategorizedVideos)
              _collectionMenu(results, group),
          ],
        ),
        search,
      ],
      body: LibraryRefresh(
        onRefresh: _refresh,
        child: CustomScrollView(
          key: PageStorageKey(('mixed-video-scroll', results.channel.id, page)),
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            if (catalogue) ...[
              SliverToBoxAdapter(child: _catalogueFilters(results)),
              if (groups.isNotEmpty) _catalogueGrid(results, groups),
            ] else ...[
              if (group != null && page != uncategorizedVideos)
                SliverToBoxAdapter(
                  child: _catalogueHeader(results, group, metadata),
                ),
              ..._catalogueRows(
                results,
                rows,
                flat: group == null || page == uncategorizedVideos,
                context: context,
              ),
            ],
            if ((catalogue ? groups.isEmpty : rows.isEmpty) && !results.loading)
              SliverToBoxAdapter(
                child: _emptyState(
                  icon: query.isNotEmpty
                      ? Icons.search_off_rounded
                      : Icons.video_library_outlined,
                  title: query.isNotEmpty
                      ? 'No matching titles or videos'
                      : results.failed
                      ? 'Could not load videos'
                      : catalogue
                      ? 'No matching collections'
                      : 'No videos in this collection',
                  description: results.failed
                      ? 'Pull down to refresh this channel.'
                      : null,
                ),
              ),
            SliverToBoxAdapter(
              child: SizedBox(height: _bottomPadding(context)),
            ),
          ],
        ),
      ),
    );
  }

  List<VideoCatalogueGroup> _filteredCatalogue(
    _VideoResults results,
    String query,
  ) {
    final groups = results.catalogue.groups.where((group) {
      final title = _catalogueTitle(results, group);
      final type = title == null
          ? group.type
          : CatalogueType.fromTitle(title, group.type);
      if (results.catalogueFilter != null && results.catalogueFilter != type) {
        return false;
      }
      return query.isEmpty ||
          '${group.query} ${title?.title ?? ''} ${title?.year ?? ''}'
              .toLowerCase()
              .contains(query) ||
          group.entries.any((entry) => entry.searchable.contains(query));
    }).toList();
    final dates = results.catalogueSort == _CatalogueSort.newest
        ? {
            for (final group in groups)
              group.id: group.entries.fold(
                0,
                (value, entry) => math.max(value, entry.track.date),
              ),
          }
        : const <String, int>{};
    String name(VideoCatalogueGroup group) =>
        results.catalogue.edits.label(group.id) ??
        _catalogueTitle(results, group)?.title ??
        group.name;
    return groups..sort((a, b) {
      final primary = switch (results.catalogueSort) {
        _CatalogueSort.title => 0,
        _CatalogueSort.newest => dates[b.id]!.compareTo(dates[a.id]!),
        _CatalogueSort.year =>
          (_catalogueTitle(results, b)?.year ?? b.year ?? 0).compareTo(
            _catalogueTitle(results, a)?.year ?? a.year ?? 0,
          ),
      };
      if (primary != 0) return primary;
      final byName = name(a).toLowerCase().compareTo(name(b).toLowerCase());
      return byName == 0 ? a.id.compareTo(b.id) : byName;
    });
  }

  Widget _catalogueFilters(_VideoResults results) => Padding(
    padding: const EdgeInsets.only(top: 8, bottom: 10),
    child: Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        ActionChip(
          avatar: const Icon(Icons.video_library_outlined, size: 17),
          label: const Text('All Videos'),
          onPressed: () => _openCataloguePage(results, allCatalogueVideos),
        ),
        ActionChip(
          avatar: const Icon(Icons.folder_open_rounded, size: 17),
          label: const Text('Uncategorized'),
          onPressed: () => _openCataloguePage(results, uncategorizedVideos),
        ),
        ChoiceMenu<int>(
          title: 'Media type',
          value: results.catalogueFilter?.index ?? -1,
          values: [-1, ...CatalogueType.values.map((type) => type.index)],
          label: (value) =>
              value < 0 ? 'All types' : CatalogueType.values[value].label,
          onSelected: (value) => _updateBrowse(() {
            results.catalogueFilter = value < 0
                ? null
                : CatalogueType.values[value];
          }),
        ),
        ChoiceMenu<_CatalogueSort>(
          title: 'Sort collections',
          value: results.catalogueSort,
          values: _CatalogueSort.values,
          label: (value) => value.label,
          onSelected: (value) =>
              _updateBrowse(() => results.catalogueSort = value),
        ),
      ],
    ),
  );

  Widget _catalogueGrid(
    _VideoResults results,
    List<VideoCatalogueGroup> groups,
  ) => SliverLayoutBuilder(
    builder: (context, constraints) {
      final columns = (constraints.crossAxisExtent / 184).round().clamp(2, 7);
      final width =
          (constraints.crossAxisExtent - (columns - 1) * 10) / columns;
      final textHeight = MediaQuery.textScalerOf(context).scale(14) * 4.9;
      return SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisExtent: width * 1.4 + textHeight + 18,
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
        ),
        itemCount: groups.length,
        itemBuilder: (context, index) {
          final group = groups[index];
          final title = _catalogueTitle(results, group);
          final name =
              results.catalogue.edits.label(group.id) ??
              title?.title ??
              group.name;
          final progress = _catalogueProgress(group);
          final total = group.entries.length;
          final year = title?.year ?? group.year;
          final type = title == null
              ? group.type
              : CatalogueType.fromTitle(title, group.type);
          return _CataloguePoster(
            key: ValueKey(group.id),
            onVisible: () => _queueCataloguePreview(results, group),
            onOpen: () => _openCataloguePage(results, group.id),
            artwork: _episodeCover(title?.cover, decodeSize: 384),
            title: name,
            facts: [if (year != null) '$year', type.label].join(' · '),
            watched: progress.watched,
            progress: progress.fraction,
            total: total,
            episodes: group.entries
                .where((entry) => entry.episode != null)
                .length,
          );
        },
      );
    },
  );

  ({int watched, double fraction}) _catalogueProgress(
    VideoCatalogueGroup group,
  ) {
    final data = widget.music.settings.videoPlayback;
    var watched = 0;
    var completion = 0.0;
    for (final entry in group.entries) {
      final source = VideoSource.telegram(entry.track);
      if (data.isWatched(source)) {
        watched++;
        completion++;
      } else if (data.positions[source.id] case final position?) {
        final duration = data.durationOf(source).inMilliseconds;
        if (duration > 0) {
          completion += (position.inMilliseconds / duration).clamp(0.0, 1.0);
        }
      }
    }
    return (watched: watched, fraction: completion / group.entries.length);
  }

  Widget _catalogueHeader(
    _VideoResults results,
    VideoCatalogueGroup group,
    ChannelTitle? title,
  ) {
    final total = group.entries.length;
    final watched = group.entries
        .where((entry) => _isWatched(entry.track))
        .length;
    final colors = Theme.of(context).colorScheme;
    final ordered = group.entries.toList()..sort(compareCatalogueEpisodes);
    final unfinished = ordered.where((entry) => !_isWatched(entry.track));
    final next =
        unfinished.where((entry) => entry.edition == null).firstOrNull ??
        unfinished.firstOrNull ??
        ordered.first;
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 12),
      child: AuralisOptionCard(
        selected: false,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: [
              SizedBox(
                width: 78,
                height: 108,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: _episodeCover(title?.cover, decodeSize: 256),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    Text(
                      [
                        if ((title?.year ?? group.year) case final year?)
                          '$year',
                        (title == null
                                ? group.type
                                : CatalogueType.fromTitle(title, group.type))
                            .label,
                        '$watched/$total watched',
                      ].join(' · '),
                      style: TextStyle(color: colors.onSurfaceVariant),
                    ),
                    if (title?.description.isNotEmpty == true)
                      Text(
                        title!.description,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    FilledButton.tonalIcon(
                      onPressed: () => unawaited(_play(next.track)),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: Text(watched == 0 ? 'Play' : 'Continue'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _catalogueRows(
    _VideoResults results,
    List<VideoCatalogueEntry> entries, {
    required bool flat,
    required BuildContext context,
  }) {
    final sections = <String, List<VideoCatalogueEntry>>{};
    if (flat) {
      entries.sort((a, b) => LibrarySort.newest.compare(a.track, b.track));
    } else {
      entries.sort(compareCatalogueEpisodes);
    }
    for (final entry in entries) {
      final edition = results
          .catalogueEditions[results.cataloguePage]
          ?.byVideo[entry.track.id];
      final section =
          edition == null ||
              (edition.season == null && !edition.isMovie && !edition.isSpecial)
          ? entry.section
          : edition.label;
      sections.putIfAbsent(flat ? '' : section, () => []).add(entry);
    }
    return [
      for (final item in sections.entries) ...[
        if (item.key.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(2, 8, 2, 6),
              child: Semantics(
                header: true,
                child: Text(
                  item.key,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ),
          ),
        SliverList.separated(
          itemCount: item.value.length,
          separatorBuilder: (_, _) => const SizedBox(height: 6),
          itemBuilder: (context, index) {
            final entry = item.value[index];
            final video = entry.track;
            final source = VideoSource.telegram(video);
            final (:title, :cover) = _cataloguePresentation(results, entry);
            final watched = _isWatched(video);
            return VideoLibraryRow(
              key: ValueKey(video.id),
              title: title,
              watched: watched,
              artwork: _episodeCover(
                cover,
                decodeSize: videoRowDecodeSize(context),
              ),
              offline: (media: _telegram.offline, id: video.id),
              subtitle: VideoRuntimeLabel(
                duration: widget.music.settings.videoPlayback.durationOf(
                  source,
                ),
                lookup: _lookupVideoDuration(source),
                status: _episodeStatus(video, watched),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _watchButton(video, watched),
                  _videoActions(
                    video,
                    title,
                    onMove: () => _moveCatalogueVideo(results, entry),
                  ),
                ],
              ),
              onTap: () => unawaited(_play(video)),
            );
          },
        ),
      ],
    ];
  }

  Widget _collectionMenu(_VideoResults results, VideoCatalogueGroup group) =>
      AuralisPopupMenu<_CollectionAction>(
        tooltip: 'Collection actions',
        itemBuilder: (_) => [
          if (widget.channelMetadata != null)
            const PopupMenuItem(
              value: _CollectionAction.metadata,
              child: AuralisMenuRow(title: 'Change metadata'),
            ),
          const PopupMenuItem(
            value: _CollectionAction.rename,
            child: AuralisMenuRow(title: 'Rename collection'),
          ),
          const PopupMenuItem(
            value: _CollectionAction.merge,
            child: AuralisMenuRow(title: 'Merge into another collection'),
          ),
          if (group.entries.length > 1)
            const PopupMenuItem(
              value: _CollectionAction.split,
              child: AuralisMenuRow(title: 'Split collection'),
            ),
          if (group.pinned != null)
            const PopupMenuItem(
              value: _CollectionAction.resetMetadata,
              child: AuralisMenuRow(title: 'Use automatic metadata'),
            ),
        ],
        onSelected: (action) =>
            unawaited(_editCollection(results, group, action)),
        child: const Padding(
          padding: EdgeInsets.all(12),
          child: Icon(Icons.more_vert_rounded),
        ),
      );

  Future<void> _editCollection(
    _VideoResults results,
    VideoCatalogueGroup group,
    _CollectionAction action,
  ) async {
    final edits = results.catalogue.edits;
    switch (action) {
      case _CollectionAction.metadata:
        final repository = widget.channelMetadata;
        if (repository == null) return;
        final choice = await showChannelTitlePicker(
          context,
          repository: repository,
          query: group.name,
          selected: _catalogueTitle(results, group),
        );
        if (choice == null || !mounted || !identical(results, _library)) return;
        final title = await repository.titleDetails(choice);
        await _saveCatalogue(results, () => edits.setTitle(group.id, title));
        if (results.catalogue.group(group.id) case final updated?) {
          unawaited(_loadCatalogueDetails(results, updated));
        }
      case _CollectionAction.rename:
        final name = await _collectionNameDialog(
          'Rename collection',
          initial: group.name,
        );
        if (name != null) {
          await _saveCatalogue(results, () => edits.rename(group.id, name));
        }
      case _CollectionAction.merge:
        final target = await _collectionDestination(
          results,
          exclude: group.id,
          moving: false,
        );
        if (target != null) {
          await _saveCatalogue(results, () {
            edits.merge(group.id, target);
            results.cataloguePage = target;
          });
        }
      case _CollectionAction.split:
        final selection = await showAuralisDialog<(String, Set<String>)>(
          context: context,
          builder: (_) => _SplitVideoCollection(group),
        );
        if (selection != null) {
          await _saveCatalogue(results, () {
            final id = VideoCatalogueEdits.newCollectionId();
            edits.rename(id, selection.$1);
            for (final video in selection.$2) {
              edits.assign(video, id);
            }
            results.cataloguePage = id;
          });
        }
      case _CollectionAction.resetMetadata:
        await _saveCatalogue(results, () => edits.setTitle(group.id, null));
        if (results.catalogue.group(group.id) case final updated?) {
          unawaited(_loadCatalogueDetails(results, updated));
        }
    }
  }

  Future<void> _moveCatalogueVideo(
    _VideoResults results,
    VideoCatalogueEntry entry,
  ) async {
    final destination = await _collectionDestination(
      results,
      exclude: results.catalogue.groupId(entry.track.id),
      moving: true,
    );
    if (destination == null || !mounted || !identical(results, _library)) {
      return;
    }
    final name = destination == 'new'
        ? await _collectionNameDialog('New collection')
        : null;
    if (destination == 'new' && name == null) return;
    await _saveCatalogue(results, () {
      final edits = results.catalogue.edits;
      if (name != null) {
        final id = VideoCatalogueEdits.newCollectionId();
        edits.rename(id, name);
        edits.assign(entry.track.id, id);
      } else {
        edits.assign(
          entry.track.id,
          destination == 'automatic' ? null : destination,
        );
      }
    });
  }

  Future<String?> _collectionDestination(
    _VideoResults results, {
    required String? exclude,
    required bool moving,
  }) {
    final groups =
        results.catalogue.groups.where((group) => group.id != exclude).toList()
          ..sort(
            (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
          );
    return showAuralisDialog<String>(
      context: context,
      builder: (dialog) => _CatalogueDestination(
        moving: moving,
        groups: groups,
        exclude: exclude,
      ),
    );
  }

  Future<String?> _collectionNameDialog(String title, {String initial = ''}) =>
      showAuralisDialog<String>(
        context: context,
        builder: (_) => _CatalogueNameDialog(title, initial),
      );
}

class _CataloguePoster extends StatefulWidget {
  const _CataloguePoster({
    super.key,
    required this.onVisible,
    required this.onOpen,
    required this.artwork,
    required this.title,
    required this.facts,
    required this.watched,
    required this.total,
    required this.episodes,
    required this.progress,
  });

  final VoidCallback onVisible, onOpen;
  final Widget artwork;
  final String title, facts;
  final int watched, total, episodes;
  final double progress;

  @override
  State<_CataloguePoster> createState() => _CataloguePosterState();
}

class _CataloguePosterState extends State<_CataloguePoster> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onVisible();
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final total = widget.total;
    final watched = widget.watched;
    final count = widget.episodes == 0 ? total : widget.episodes;
    final unit = widget.episodes == 0 ? 'video' : 'episode';
    return Material(
      color: colors.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.onOpen,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  widget.artwork,
                  if (widget.progress > 0)
                    Positioned(
                      bottom: 0,
                      left: 0,
                      right: 0,
                      child: LinearProgressIndicator(
                        value: widget.progress,
                        minHeight: 4,
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 9),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    widget.facts,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                  Text(
                    watched > 0
                        ? '$watched/$total watched'
                        : '${widget.progress > 0 ? 'In progress · ' : ''}$count $unit${count == 1 ? '' : 's'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CatalogueNameDialog extends StatefulWidget {
  const _CatalogueNameDialog(this.title, this.initial);
  final String title, initial;

  @override
  State<_CatalogueNameDialog> createState() => _CatalogueNameDialogState();
}

class _CatalogueNameDialogState extends State<_CatalogueNameDialog> {
  late String _name = widget.initial.trim();

  @override
  Widget build(BuildContext context) => AuralisDialog(
    title: Text(widget.title),
    icon: Icons.edit_outlined,
    content: TextFormField(
      initialValue: widget.initial,
      autofocus: true,
      maxLength: 80,
      onChanged: (value) => setState(() => _name = value.trim()),
      decoration: const InputDecoration(labelText: 'Collection title'),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _name.isEmpty ? null : () => Navigator.pop(context, _name),
        child: const Text('Save'),
      ),
    ],
  );
}

class _CatalogueDestination extends StatefulWidget {
  const _CatalogueDestination({
    required this.moving,
    required this.groups,
    required this.exclude,
  });
  final bool moving;
  final List<VideoCatalogueGroup> groups;
  final String? exclude;

  @override
  State<_CatalogueDestination> createState() => _CatalogueDestinationState();
}

class _CatalogueDestinationState extends State<_CatalogueDestination> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final groups = widget.groups
        .where((group) => group.name.toLowerCase().contains(_query))
        .toList();
    return AuralisDialog(
      title: Text(widget.moving ? 'Move video' : 'Merge into collection'),
      icon: widget.moving
          ? Icons.drive_file_move_outline
          : Icons.merge_type_rounded,
      scrollable: false,
      content: LayoutBuilder(
        builder: (context, box) => SizedBox(
          height: math.min(360, box.maxHeight),
          child: Column(
            children: [
              TextField(
                onChanged: (query) =>
                    setState(() => _query = query.toLowerCase().trim()),
                decoration: const InputDecoration(
                  labelText: 'Find a collection',
                ),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount:
                      groups.length + (widget.moving && _query.isEmpty ? 3 : 0),
                  itemBuilder: (context, index) {
                    final (
                      id,
                      label,
                    ) = widget.moving && _query.isEmpty && index < 3
                        ? switch (index) {
                            0 => ('new', 'New collection'),
                            1 => ('automatic', 'Automatic classification'),
                            _ => (uncategorizedVideos, 'Uncategorized'),
                          }
                        : (
                            groups[index -
                                    (widget.moving && _query.isEmpty ? 3 : 0)]
                                .id,
                            groups[index -
                                    (widget.moving && _query.isEmpty ? 3 : 0)]
                                .name,
                          );
                    return ListTile(
                      title: Text(label),
                      enabled: id != widget.exclude,
                      onTap: () => Navigator.pop(context, id),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

class _SplitVideoCollection extends StatefulWidget {
  const _SplitVideoCollection(this.group);
  final VideoCatalogueGroup group;

  @override
  State<_SplitVideoCollection> createState() => _SplitVideoCollectionState();
}

class _SplitVideoCollectionState extends State<_SplitVideoCollection> {
  final _selected = <String>{};
  String _name = '';
  late final _rows = widget.group.entries.toList()
    ..sort(compareCatalogueEpisodes);

  @override
  Widget build(BuildContext context) => AuralisDialog(
    title: const Text('Split collection'),
    icon: Icons.call_split_rounded,
    scrollable: false,
    content: LayoutBuilder(
      builder: (context, box) => SizedBox(
        height: math.min(360, box.maxHeight),
        child: Column(
          children: [
            TextField(
              maxLength: 80,
              onChanged: (value) => setState(() => _name = value.trim()),
              decoration: const InputDecoration(
                labelText: 'New collection title',
              ),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: _rows.length,
                itemBuilder: (context, index) {
                  final track = _rows[index].track;
                  return CheckboxListTile(
                    title: Text(
                      track.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    value: _selected.contains(track.id),
                    onChanged: (selected) => setState(() {
                      if (selected == true) {
                        _selected.add(track.id);
                      } else {
                        _selected.remove(track.id);
                      }
                    }),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed:
            _name.isEmpty ||
                _selected.isEmpty ||
                _selected.length == _rows.length
            ? null
            : () => Navigator.pop(context, (_name, _selected)),
        child: const Text('Split'),
      ),
    ],
  );
}
