part of 'telegram_video_view.dart';

enum _CatalogueSort {
  title('Title (A–Z)'),
  reverseTitle('Title (Z–A)'),
  newest('Recently added'),
  oldest('Oldest added'),
  year('Release year (newest)'),
  earliestYear('Release year (oldest)'),
  rating('Highest rated'),
  largest('Most videos'),
  progress('Most watched'),
  unwatched('Unwatched first');

  const _CatalogueSort(this.label);
  final String label;
}

enum _CollectionAction { metadata, rename, merge, split, resetMetadata, video }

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
      _resetCatalogueArtwork(results);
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
        _resetCatalogueArtwork(results);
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
      results.catalogueSearchOpen = false;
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

  String _catalogueName(
    _VideoResults results,
    VideoCatalogueGroup group,
    ChannelTitle? title,
  ) => stripVideoListNumber(
    results.catalogue.edits.label(group.id) ?? title?.title ?? group.name,
  );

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
      final kind = switch (group.type) {
        CatalogueType.anime => MetadataKind.anime,
        CatalogueType.film => MetadataKind.movie,
        CatalogueType.documentary => MetadataKind.tvAndFilm,
        CatalogueType.other
            when group.entries.length == 1 &&
                group.entries.first.track.duration >=
                    const Duration(minutes: 50) =>
          MetadataKind.movie,
        _ => MetadataKind.any,
      };
      bool active() =>
          mounted &&
          identical(results, _library) &&
          widget.channelMetadata == repository;
      var failed = false;
      Future<ChannelTitle?> match(
        String query,
        MetadataKind source, {
        bool moviesOnly = false,
      }) async {
        try {
          final rows = await repository.catalogueSearch(query, kind: source);
          final eligible = moviesOnly ? rows.where((row) => row.isMovie) : rows;
          return ChannelTitleMatcher.confident(
            group.query,
            ChannelTitleMatcher.ranked(group.query, eligible),
          );
        } catch (_) {
          failed = true;
          return null;
        }
      }

      final search = kind == MetadataKind.movie ? group.query : group.name;
      var title = await match(search, kind);
      if (title == null &&
          search != group.query &&
          group.year != null &&
          active()) {
        title = await match(group.query, kind);
      }
      final lacksCover = title?.cover?.trim().isNotEmpty != true;
      final animeFilm =
          title?.provider == 'TMDB' &&
          title!.genres.contains('Animation') &&
          RegExp(r'[\u3040-\u30ff\u3400-\u9fff]')
              .hasMatch(title.nativeTitle ?? '');
      if (active() &&
          (animeFilm || (kind == MetadataKind.movie && lacksCover))) {
        final alternative = await match(
          group.name,
          MetadataKind.anime,
          moviesOnly: true,
        );
        if (alternative != null &&
            (lacksCover || alternative.cover?.trim().isNotEmpty == true)) {
          title = alternative;
        }
      } else if (active() &&
          lacksCover &&
          (kind == MetadataKind.anime || title?.provider == 'AniList')) {
        final alternative = await match(
          group.query,
          title?.isMovie == true ? MetadataKind.movie : MetadataKind.tvAndFilm,
        );
        if (alternative != null &&
            (title == null || alternative.cover?.trim().isNotEmpty == true)) {
          title = alternative;
        }
      }

      final selected = title;
      if (active() &&
          selected != null &&
          results.catalogueTitles[group.id] == null) {
        _updateBrowse(() => results.catalogueTitles[group.id] = selected);
        _episodeChanges.value++;
      } else if (selected == null &&
          failed &&
          mounted &&
          widget.channelMetadata == repository) {
        results.cataloguePreviews.remove(group.id);
      }
      return selected;
    });
  }

  void _resetCatalogueArtwork(_VideoResults results) {
    results.cataloguePending.clear();
    results.catalogueArtworkPending.clear();
    results.catalogueArtworkAttempted.clear();
    results.catalogueArtworkCount = null;
  }

  void _queueCataloguePreview(
    _VideoResults results,
    VideoCatalogueGroup group,
  ) {
    if (!mounted ||
        !identical(results, _library) ||
        results.catalogueArtworkAttempted.contains(group.id)) {
      return;
    }
    results.cataloguePending.add(group.id);
    _startCatalogueArtwork(results);
  }

  void _queueCatalogueArtwork(_VideoResults results) {
    if (!results.loading &&
        results.catalogueArtworkCount != results.videos.length) {
      results.catalogueArtworkCount = results.videos.length;
      results.catalogueArtworkPending.addAll(
        results.catalogue.groups
            .map((group) => group.id)
            .where((id) => !results.catalogueArtworkAttempted.contains(id)),
      );
    }
    _startCatalogueArtwork(results);
  }

  void _startCatalogueArtwork(_VideoResults results) {
    final repository = widget.channelMetadata;
    if (repository == null || results.catalogueWorking) return;
    bool active() =>
        mounted &&
        identical(results, _library) &&
        widget.channelMetadata == repository &&
        _tab == 2 &&
        _libraryCollection == 0 &&
        !_showingPlayer &&
        results.mixed;
    if (!active()) return;
    results.catalogueWorking = true;
    unawaited(() async {
      try {
        while (active()) {
          final id =
              results.cataloguePending.firstOrNull ??
              results.catalogueArtworkPending.firstOrNull;
          if (id == null) break;
          results.cataloguePending.remove(id);
          results.catalogueArtworkPending.remove(id);
          final group = results.catalogue.group(id);
          if (group == null || !results.catalogueArtworkAttempted.add(id)) {
            continue;
          }
          final title = await _cataloguePreview(results, group);
          if (title != null &&
              mounted &&
              widget.channelMetadata == repository) {
            await repository.cacheTitleArtwork(title);
          }
        }
      } finally {
        results.catalogueWorking = false;
        if (mounted &&
            identical(results, _library) &&
            widget.channelMetadata != repository) {
          _queueCatalogueArtwork(results);
        }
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
          unawaited(repository.cacheTitleArtwork(title));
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
    if (widget.channelMetadata != null &&
        !results.catalogueWorking &&
        (results.catalogueArtworkCount != results.videos.length ||
            results.catalogueArtworkPending.isNotEmpty ||
            results.cataloguePending.isNotEmpty)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(results, _library)) {
          _queueCatalogueArtwork(results);
        }
      });
    }
    final collection = group != null && page != uncategorizedVideos;
    final tracks = switch (page) {
      null => const <VideoCatalogueEntry>[],
      allCatalogueVideos => index.entries,
      _ => group?.entries ?? const <VideoCatalogueEntry>[],
    };
    final query = stripVideoListNumber(results.catalogueQuery).toLowerCase();
    final rows = tracks
        .where((entry) => query.isEmpty || entry.searchable.contains(query))
        .toList();
    final groups = catalogue
        ? _filteredCatalogue(results, query)
        : const <VideoCatalogueGroup>[];
    final metadata = group == null ? null : _catalogueTitle(results, group);
    final singleFilm =
        collection &&
        group.entries.length == 1 &&
        (metadata?.format == null
            ? group.type == CatalogueType.film
            : metadata!.isMovie);
    final showSearch =
        !collection || (!singleFilm && results.catalogueSearchOpen);
    final title = switch (page) {
      null => results.channel.title,
      allCatalogueVideos => 'All Videos',
      uncategorizedVideos => 'Uncategorized',
      _ =>
        group == null ? 'Collection' : _catalogueName(results, group, metadata),
    };
    final search = TextFormField(
      key: ValueKey(('video-catalogue-search', results.channel.id, page)),
      initialValue: results.catalogueQuery,
      autofocus: collection,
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
        if (!collection)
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
            ],
          ),
        if (showSearch) search,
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
              if (collection)
                SliverToBoxAdapter(
                  child: _catalogueHeader(
                    results,
                    group,
                    title,
                    metadata,
                    featuredFilm: singleFilm,
                  ),
                ),
              if (!singleFilm)
                ..._catalogueRows(results, rows, flat: !collection),
            ],
            if (!singleFilm &&
                (catalogue ? groups.isEmpty : rows.isEmpty) &&
                !results.loading)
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
    final sort = results.catalogueSort;
    final captions = <String, String>{};
    final scores = <String, num?>{};
    for (final group in groups) {
      final title = _catalogueTitle(results, group);
      captions[group.id] = _catalogueName(results, group, title).toLowerCase();
      scores[group.id] = switch (sort) {
        _CatalogueSort.title || _CatalogueSort.reverseTitle => null,
        _CatalogueSort.newest => group.entries.fold<int>(
          0,
          (value, entry) => math.max(value, entry.track.date),
        ),
        _CatalogueSort.oldest => group.entries.fold<int?>(
          null,
          (value, entry) =>
              math.min(value ?? entry.track.date, entry.track.date),
        ),
        _CatalogueSort.year ||
        _CatalogueSort.earliestYear => title?.year ?? group.year,
        _CatalogueSort.rating => title?.rating,
        _CatalogueSort.largest => group.entries.length,
        _CatalogueSort.progress ||
        _CatalogueSort.unwatched => _catalogueProgress(group).fraction,
      };
    }
    final ascending = const {
      _CatalogueSort.oldest,
      _CatalogueSort.earliestYear,
      _CatalogueSort.unwatched,
    }.contains(sort);
    return groups..sort((a, b) {
      final left = scores[a.id], right = scores[b.id];
      final byScore = left == null || right == null
          ? (left == null ? 1 : 0).compareTo(right == null ? 1 : 0)
          : ascending
          ? left.compareTo(right)
          : right.compareTo(left);
      if (byScore != 0) return byScore;
      final byName = captions[a.id]!.compareTo(captions[b.id]!);
      if (byName == 0) return a.id.compareTo(b.id);
      return sort == _CatalogueSort.reverseTitle ? -byName : byName;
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
          final name = _catalogueName(results, group, title);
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
            artwork: _episodeCover(
              title?.cover,
              track: group.entries
                  .map((entry) => entry.track)
                  .firstWhere(
                    (track) =>
                        track.coverFileId != null || track.coverPreview != null,
                    orElse: () => group.entries.first.track,
                  ),
              decodeSize: 384,
            ),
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
    String name,
    ChannelTitle? title, {
    required bool featuredFilm,
  }) {
    final ordered = group.entries.toList()..sort(compareCatalogueEpisodes);
    final unfinished = ordered.where((entry) => !_isWatched(entry.track));
    final next =
        unfinished.where((entry) => entry.edition == null).firstOrNull ??
        unfinished.firstOrNull ??
        ordered.first;
    final playback = widget.music.settings.videoPlayback;
    final resume =
        playback.positions.containsKey(VideoSource.telegram(next.track).id) &&
        !_isWatched(next.track);
    final colors = Theme.of(context).colorScheme;
    return ChannelTitleHero(
      key: ValueKey(('catalogue-hero', group.id)),
      repository: widget.channelMetadata,
      title: title,
      name: name,
      backdrop: title?.banner ?? title?.cover,
      featuredFilm: featuredFilm,
      posterFallback: _videoThumbnailFallback(next.track),
      videoDetails: featuredFilm ? _singleFilmDetails(next.track) : null,
      facts: channelTitleFacts(
        title,
        fallbackYear: group.year,
        fallbackFormat: group.type.label,
      ),
      onPlay: () => unawaited(_play(next.track)),
      playLabel: resume ? 'Resume' : 'Start',
      onChoose: widget.channelMetadata == null
          ? null
          : () => unawaited(
              _editCollection(results, group, _CollectionAction.metadata),
            ),
      chooseLabel: title == null ? 'Identify title' : 'Change title',
      navigation: Material(
        color: colors.surfaceContainerLowest.withValues(alpha: .9),
        borderRadius: BorderRadius.circular(24),
        clipBehavior: Clip.antiAlias,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: 'Back to catalogue',
              onPressed: () => _openCataloguePage(results, null),
              icon: const Icon(Icons.arrow_back_rounded),
            ),
            if (!featuredFilm)
              IconButton(
                tooltip: results.catalogueSearchOpen
                    ? 'Close video search'
                    : 'Search videos',
                onPressed: () {
                  FocusManager.instance.primaryFocus?.unfocus();
                  _updateBrowse(() {
                    results.catalogueSearchOpen = !results.catalogueSearchOpen;
                    if (!results.catalogueSearchOpen) {
                      results.catalogueQuery = '';
                    }
                  });
                },
                icon: Icon(
                  results.catalogueSearchOpen
                      ? Icons.close_rounded
                      : Icons.search_rounded,
                ),
              ),
            _collectionMenu(results, group, film: featuredFilm ? next : null),
          ],
        ),
      ),
    );
  }

  List<Widget> _catalogueRows(
    _VideoResults results,
    List<VideoCatalogueEntry> entries, {
    required bool flat,
  }) {
    final canIdentify =
        results.cataloguePage == uncategorizedVideos &&
        widget.channelMetadata != null;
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
        SliverLayoutBuilder(
          builder: (context, constraints) {
            final count = item.value.length;
            final columns = flat
                ? 1
                : libraryRowColumns(
                    context,
                    constraints.crossAxisExtent,
                    count,
                  );
            return SliverList.separated(
              itemCount: (count + columns - 1) ~/ columns,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, row) => libraryRowGroup(
                row: row,
                columns: columns,
                itemCount: count,
                itemBuilder: (index) {
                  final entry = item.value[index];
                  final video = entry.track;
                  final source = VideoSource.telegram(video);
                  final (:title, :cover) = _cataloguePresentation(
                    results,
                    entry,
                  );
                  final watched = _isWatched(video);
                  final artwork = _episodeCover(
                    cover,
                    track: video,
                    decodeSize: videoRowDecodeSize(context),
                  );
                  return VideoLibraryRow(
                    key: ValueKey(video.id),
                    title: title,
                    watched: watched,
                    artwork: watched
                        ? ColorFiltered(
                            colorFilter: const ColorFilter.mode(
                              Colors.grey,
                              BlendMode.saturation,
                            ),
                            child: artwork,
                          )
                        : artwork,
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
                    onLongPress: canIdentify
                        ? () =>
                              unawaited(_identifyCatalogueVideo(results, entry))
                        : null,
                  );
                },
              ),
            );
          },
        ),
      ],
    ];
  }

  Widget _collectionMenu(
    _VideoResults results,
    VideoCatalogueGroup group, {
    VideoCatalogueEntry? film,
  }) => AuralisPopupMenu<_CollectionAction>(
    tooltip: 'Collection actions',
    itemBuilder: (_) => [
      if (film != null)
        const PopupMenuItem(
          value: _CollectionAction.video,
          child: AuralisMenuRow(title: 'Video actions'),
        ),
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
    onSelected: (action) {
      if (action == _CollectionAction.video && film != null) {
        unawaited(
          _showVideoActions(
            film.track,
            onMove: () => _moveCatalogueVideo(results, film),
          ),
        );
      } else {
        unawaited(_editCollection(results, group, action));
      }
    },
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
      case _CollectionAction.video:
        return;
      case _CollectionAction.metadata:
        final repository = widget.channelMetadata;
        if (repository == null) return;
        final choice = await showChannelTitlePicker(
          context,
          repository: repository,
          query: group.name,
          selected: _catalogueTitle(results, group),
          initialKind: group.type == CatalogueType.film
              ? MetadataKind.movie
              : MetadataKind.any,
        );
        if (choice == null || !mounted || !identical(results, _library)) return;
        final title = await repository.titleDetails(choice);
        unawaited(repository.cacheTitleArtwork(title));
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

  Future<void> _identifyCatalogueVideo(
    _VideoResults results,
    VideoCatalogueEntry entry,
  ) async {
    final repository = widget.channelMetadata;
    if (repository == null) return;
    final choice = await showChannelTitlePicker(
      context,
      repository: repository,
      query: entry.displayTitle,
      initialKind: entry.type == CatalogueType.film
          ? MetadataKind.movie
          : MetadataKind.any,
    );
    if (choice == null || !mounted || !identical(results, _library)) return;
    final title = await repository.titleDetails(choice);
    if (!mounted ||
        !identical(results, _library) ||
        widget.channelMetadata != repository ||
        results.catalogue.groupId(entry.track.id) != uncategorizedVideos) {
      return;
    }

    final matches = results.catalogue.groups
        .where((group) => _catalogueTitle(results, group)?.key == title.key)
        .take(2)
        .toList();
    final existing = matches.length == 1 ? matches.single : null;
    final id = existing?.id ?? VideoCatalogueEdits.newCollectionId();
    await _saveCatalogue(results, () {
      final edits = results.catalogue.edits;
      if (existing?.pinned == null) edits.setTitle(id, title);
      edits.assign(entry.track.id, id);
    });
    unawaited(repository.cacheTitleArtwork(title));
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
                  final entry = _rows[index];
                  final id = entry.track.id;
                  return CheckboxListTile(
                    title: Text(
                      entry.displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    value: _selected.contains(id),
                    onChanged: (selected) => setState(() {
                      if (selected == true) {
                        _selected.add(id);
                      } else {
                        _selected.remove(id);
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
