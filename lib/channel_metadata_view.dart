import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';

import 'app_popups.dart';
import 'app_theme.dart';
import 'channel_metadata.dart';
import 'discovery_widgets.dart';
import 'external_links.dart';
import 'preference_widgets.dart';
import 'video_channel_editions.dart';
import 'video_library.dart' show VideoEpisodePlaceholder;

Future<ChannelTitle?> showChannelTitlePicker(
  BuildContext context, {
  required ChannelMetadataRepository repository,
  required String query,
  ChannelTitle? selected,
  MetadataKind initialKind = MetadataKind.any,
  MetadataSources metadataSources = MetadataSources.all,
}) => showAuralisDialog<ChannelTitle>(
  context: context,
  builder: (_) => _TitleSearch(
    repository: repository,
    initialQuery: query,
    selected: selected,
    initialKind: initialKind,
    metadataSources: metadataSources,
  ),
);

class ChannelMetadataHeader extends StatefulWidget {
  const ChannelMetadataHeader({
    super.key,
    required this.channelId,
    required this.channelName,
    required this.repository,
    this.match,
    this.metadataSources = MetadataSources.all,
    this.onPlay,
    this.onSelectionChanged,
    this.editions = const [],
    this.edition,
    this.videoDetails,
    this.filmActions,
    this.posterFallback,
    this.onEditionSelected,
  });
  final int channelId;
  final String channelName;
  final ChannelMetadataRepository repository;
  final Future<MetadataMatch>? match;
  final MetadataSources metadataSources;
  final VoidCallback? onPlay;
  final VoidCallback? onSelectionChanged;
  final List<VideoChannelEdition> editions;
  final VideoChannelEdition? edition;
  final Widget? videoDetails, filmActions, posterFallback;
  final ValueChanged<VideoChannelEdition>? onEditionSelected;
  @override
  State<ChannelMetadataHeader> createState() => _ChannelMetadataHeaderState();
}

class _ChannelMetadataHeaderState extends State<ChannelMetadataHeader> {
  late Future<MetadataMatch> _match;
  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _match =
        widget.match ??
        widget.repository.identifyFromSources(
          widget.channelId,
          widget.channelName,
          widget.metadataSources,
        );
  }

  @override
  void didUpdateWidget(ChannelMetadataHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.channelId != widget.channelId ||
        oldWidget.channelName != widget.channelName ||
        oldWidget.repository != widget.repository ||
        oldWidget.metadataSources != widget.metadataSources ||
        !identical(oldWidget.match, widget.match)) {
      _load();
    }
  }

  Future<void> _choose(ChannelTitle? selected) async {
    final repository = widget.repository;
    final id = widget.channelId, name = widget.channelName;
    final sources = widget.metadataSources;
    final result = await showChannelTitlePicker(
      context,
      repository: repository,
      query: name,
      selected: selected,
      metadataSources: sources,
    );
    if (result == null ||
        !mounted ||
        widget.channelId != id ||
        widget.repository != repository ||
        widget.metadataSources != sources) {
      return;
    }
    await repository.select(id, name, result);
    if (!mounted ||
        widget.channelId != id ||
        widget.repository != repository ||
        widget.metadataSources != sources) {
      return;
    }
    setState(() {
      if (widget.match == null) {
        _match = repository.identifySavedFromSources(id, sources);
      }
    });
    widget.onSelectionChanged?.call();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<MetadataMatch>(
    future: _match,
    builder: (context, snapshot) {
      final data = snapshot.data;
      final edition = widget.edition;
      final title = edition == null ? data?.selected : edition.title;
      return ChannelTitleHero(
        key: ValueKey((_match, edition?.key, title?.key)),
        name: title?.title ?? edition?.label ?? widget.channelName,
        repository: widget.repository,
        title: title,
        facts: channelTitleFacts(title),
        featuredFilm: widget.videoDetails != null,
        videoDetails: widget.videoDetails,
        navigation: widget.filmActions,
        posterFallback: widget.posterFallback,
        onPlay: widget.onPlay,
        onChoose: () => _choose(data?.selected),
        chooseLabel: data?.selected == null ? 'Identify title' : 'Change title',
        leadingAction: widget.editions.isEmpty
            ? null
            : ChannelEditionMenu(
                editions: widget.editions,
                edition: edition,
                onSelected: widget.onEditionSelected,
              ),
        message: snapshot.connectionState != ConnectionState.done
            ? 'Finding title information…'
            : title != null
            ? null
            : edition != null
            ? 'Catalogue details are unavailable for this edition.'
            : data?.failed == true
            ? 'Title information is unavailable. Your videos are ready to play. Search again when online.'
            : 'No confident match. Search and select a title to add its details.',
      );
    },
  );
}

class ChannelEditionMenu extends StatelessWidget {
  const ChannelEditionMenu({
    super.key,
    required this.editions,
    required this.edition,
    required this.onSelected,
    this.groupByType = false,
  });

  final List<VideoChannelEdition> editions;
  final VideoChannelEdition? edition;
  final ValueChanged<VideoChannelEdition>? onSelected;
  final bool groupByType;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final selected = editions
        .where((option) => option.key == edition?.key)
        .firstOrNull;
    final movieKeys = [
      for (final option in editions)
        if (option.isMovie) option.key,
    ];
    final specialKeys = [
      for (final option in editions)
        if (option.isSpecial) option.key,
    ];
    String label(VideoChannelEdition option) => switch (movieKeys.length) {
      _ when option.isSpecial => 'Special',
      _ when !option.isMovie => option.label,
      1 => 'Movie',
      _ => 'Movie ${movieKeys.indexOf(option.key) + 1}',
    };
    final currentLabel = selected == null ? 'Choose edition' : label(selected);
    final sections = <String, List<VideoChannelEdition>>{};
    if (groupByType) {
      for (final option in editions) {
        final section = switch (option) {
          _ when option.isMovie => 'Movies',
          _ when option.isSpecial => 'Specials',
          _ when option.title?.format == 'ONA' => 'ONAs',
          _ => 'Seasons and episodes',
        };
        sections.putIfAbsent(section, () => []).add(option);
      }
    }
    PopupMenuItem<VideoChannelEdition> menuItem(VideoChannelEdition option) =>
        PopupMenuItem(
          value: option,
          padding: EdgeInsets.zero,
          child: AuralisMenuRow(
            title: option.isSpecial && specialKeys.length > 1
                ? 'Special ${specialKeys.indexOf(option.key) + 1}'
                : label(option),
            subtitle: option.isMovie && movieKeys.length > 1
                ? option.title?.title ?? option.label
                : groupByType && option.isSpecial
                ? option.title?.title
                : null,
            selected: option.key == selected?.key,
          ),
        );

    return Material(
      color: colors.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: AuralisPopupMenu<VideoChannelEdition>(
        key: const ValueKey('channel-edition-select'),
        tooltip: selected == null
            ? currentLabel
            : 'Select edition · $currentLabel',
        enabled: onSelected != null,
        onSelected: (option) => onSelected?.call(option),
        itemBuilder: (_) => sections.length < 2
            ? editions.map(menuItem).toList()
            : [
                for (final section in sections.entries) ...[
                  PopupMenuItem<VideoChannelEdition>(
                    enabled: false,
                    height: 32,
                    child: Semantics(header: true, child: Text(section.key)),
                  ),
                  ...section.value.map(menuItem),
                ],
              ],
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 8,
              children: [
                Flexible(
                  child: Text(
                    currentLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                ),
                Icon(
                  Icons.expand_more_rounded,
                  size: 20,
                  color: colors.primary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

List<String> channelTitleFacts(
  ChannelTitle? title, {
  int? fallbackYear,
  String? fallbackFormat,
}) => [
  if ((title?.year ?? fallbackYear) case final year?) '$year',
  ?(title?.format?.replaceAll('_', ' ') ?? fallbackFormat),
  ?title?.status,
  if (title?.rating case final rating?)
    '${rating.toStringAsFixed(1)}${title?.provider == 'AniList' ? '/100' : '/10'}',
];

class ChannelTitleHero extends StatefulWidget {
  const ChannelTitleHero({
    super.key,
    required this.name,
    required this.repository,
    required this.title,
    required this.facts,
    this.backdrop,
    this.featuredFilm = false,
    this.videoDetails,
    this.posterFallback,
    this.onPlay,
    this.playLabel = 'Start',
    this.onChoose,
    this.chooseLabel = 'Change title',
    this.leadingAction,
    this.navigation,
    this.message,
  });

  final String name;
  final ChannelMetadataRepository? repository;
  final ChannelTitle? title;
  final List<String> facts;
  final VoidCallback? onPlay, onChoose;
  final String playLabel, chooseLabel;
  final bool featuredFilm;
  final Widget? leadingAction, navigation, videoDetails, posterFallback;
  final String? backdrop, message;

  @override
  State<ChannelTitleHero> createState() => _ChannelTitleHeroState();
}

class _ChannelTitleHeroState extends State<ChannelTitleHero> {
  bool _expanded = false;

  @override
  void didUpdateWidget(ChannelTitleHero oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title?.key != widget.title?.key) _expanded = false;
  }

  Widget _art(
    String? url, {
    bool poster = false,
    String? previewTitle,
    Widget? fallback,
  }) => widget.repository == null
      ? fallback ?? const VideoEpisodePlaceholder()
      : MetadataArtwork(
          repository: widget.repository!,
          url: url,
          poster: poster,
          previewTitle: previewTitle,
          fallback: fallback,
          loadingFallback: poster
              ? const VideoEpisodePlaceholder()
              : ColoredBox(
                  color: Theme.of(context).colorScheme.surfaceContainerLow,
                ),
        );

  @override
  Widget build(BuildContext context) {
    final title = widget.title;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: Material(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          child: LayoutBuilder(
            builder: (context, box) {
              final theme = Theme.of(context).textTheme;
              final colors = Theme.of(context).colorScheme;
              final largeText = MediaQuery.textScalerOf(context).scale(16) > 24;
              final desktop = box.maxWidth >= 780 && !largeText;
              final stacked = box.maxWidth < 328 || largeText;
              final banner = widget.backdrop ?? title?.banner;
              final cover = title?.cover;
              final hasCover =
                  cover?.trim().isNotEmpty == true ||
                  widget.posterFallback != null;
              final featured = widget.featuredFilm;
              final backdropFallback = ColoredBox(
                color: featured
                    ? colors.surfaceContainerLow
                    : colors.surfaceContainerHigh,
              );
              final backdrop = _art(
                banner,
                fallback: banner == cover || cover == null
                    ? backdropFallback
                    : _art(cover, fallback: backdropFallback),
              );
              final (posterWidth, posterHeight) = switch ((
                featured,
                hasCover,
                desktop,
                stacked,
              )) {
                (true, true, true, _) => (194.0, 285.0),
                (true, false, true, _) => (145.0, 212.0),
                (true, true, _, _) => (118.0, 172.0),
                (true, false, _, _) => (82.0, 120.0),
                (_, false, true, _) => (76.0, 114.0),
                (_, false, _, _) => (64.0, 96.0),
                (_, true, true, _) => (126.0, 184.0),
                (_, true, _, true) => (100.0, 145.0),
                _ => (105.0, 155.0),
              };
              final poster = SizedBox(
                key: const ValueKey('channel-metadata-poster'),
                width: posterWidth,
                height: posterHeight,
                child: _art(
                  cover,
                  poster: true,
                  previewTitle: title == null ? null : widget.name,
                  fallback: widget.posterFallback,
                ),
              );
              final heading = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.name,
                    key: const ValueKey('channel-metadata-title'),
                    style:
                        (featured
                                ? (desktop
                                      ? theme.displaySmall
                                      : theme.headlineMedium)
                                : (desktop
                                      ? theme.headlineMedium
                                      : theme.headlineSmall))
                            ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  if (title?.studio?.isNotEmpty == true) ...[
                    const SizedBox(height: 8),
                    Text(title!.studio!, style: theme.bodyMedium),
                  ],
                  if (widget.facts.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      widget.facts.join(' · '),
                      style: theme.bodyMedium?.copyWith(color: colors.primary),
                    ),
                  ],
                ],
              );
              final information = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (widget.leadingAction != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: widget.leadingAction,
                    ),
                  if (widget.onPlay != null || widget.onChoose != null)
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (widget.onPlay != null)
                          FilledButton.icon(
                            key: const ValueKey('channel-metadata-play'),
                            onPressed: widget.onPlay,
                            icon: const Icon(Icons.play_arrow_rounded),
                            label: Text(widget.playLabel),
                          ),
                        if (widget.onChoose != null)
                          TextButton.icon(
                            key: const ValueKey('channel-metadata-choose'),
                            onPressed: widget.onChoose,
                            icon: const Icon(Icons.manage_search_rounded),
                            label: Text(widget.chooseLabel),
                          ),
                      ],
                    ),
                  if (widget.videoDetails case final details?)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: details,
                    ),
                  if (widget.message case final message?)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(message, style: theme.bodySmall),
                    ),
                  if (title != null) ...[
                    if (title.description.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 620),
                        child: Text(
                          title.description,
                          key: const ValueKey('channel-metadata-description'),
                          maxLines: _expanded
                              ? null
                              : (featured
                                    ? 5
                                    : desktop
                                    ? 3
                                    : 4),
                          overflow: _expanded
                              ? TextOverflow.visible
                              : TextOverflow.ellipsis,
                          style: theme.bodyMedium?.copyWith(height: 1.45),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () => setState(() => _expanded = !_expanded),
                        icon: Icon(
                          _expanded
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                        ),
                        label: Text(_expanded ? 'Show less' : 'Read more'),
                      ),
                    ],
                    if (title.nativeTitle != null &&
                        title.nativeTitle != title.title) ...[
                      const SizedBox(height: 4),
                      Text(title.nativeTitle!, style: theme.bodySmall),
                    ],
                    if (!featured &&
                        (title.episodes != null || title.minutes != null)) ...[
                      const SizedBox(height: 8),
                      Text(
                        [
                          if (title.episodes != null)
                            '${title.episodes} catalogue episodes',
                          if (title.minutes != null)
                            '${title.minutes} min${title.isMovie ? '' : ' / episode'}',
                        ].join(' · '),
                      ),
                    ],
                    if (title.genres.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final genre in title.genres)
                            Chip(
                              label: Text(genre),
                              visualDensity: VisualDensity.compact,
                            ),
                        ],
                      ),
                    ],
                  ],
                ],
              );

              if (desktop) {
                return Stack(
                  children: [
                    if (banner != null) ...[
                      PositionedDirectional(
                        key: const ValueKey('channel-metadata-desktop-banner'),
                        end: 0,
                        top: 0,
                        bottom: 0,
                        width: box.maxWidth * (featured ? .51 : .43),
                        child: backdrop,
                      ),
                      // Paint across the whole card so the opaque part
                      // covers the artwork edge at fractional scaling.
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: AlignmentDirectional.centerStart,
                              end: AlignmentDirectional.centerEnd,
                              colors: [
                                colors.surfaceContainerLow,
                                colors.surfaceContainerLow.withValues(
                                  alpha: .12,
                                ),
                              ],
                              stops: const [.59, .88],
                            ),
                          ),
                        ),
                      ),
                    ],
                    Align(
                      alignment: AlignmentDirectional.topStart,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: featured ? 450 : 0,
                          maxWidth: banner != null
                              ? box.maxWidth * (featured ? .66 : .64)
                              : widget.navigation != null
                              ? box.maxWidth - 152
                              : 860,
                        ),
                        child: Padding(
                          padding: EdgeInsets.all(featured ? 30 : 22),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: featured ? 26 : 20,
                            children: [
                              poster,
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    heading,
                                    const SizedBox(height: 12),
                                    information,
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (widget.navigation case final navigation?)
                      PositionedDirectional(
                        end: featured ? 12 : 8,
                        top: featured ? 12 : 8,
                        child: navigation,
                      ),
                  ],
                );
              }

              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (banner != null)
                    SizedBox(
                      height: featured ? 194 : 150,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          backdrop,
                          DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.transparent,
                                  colors.surfaceContainerLow,
                                ],
                              ),
                            ),
                          ),
                          if (featured && widget.navigation != null)
                            PositionedDirectional(
                              end: 8,
                              top: 8,
                              child: widget.navigation!,
                            ),
                        ],
                      ),
                    ),
                  if ((!featured || banner == null) &&
                      widget.navigation != null)
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(
                          top: 8,
                          end: 8,
                        ),
                        child: widget.navigation,
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (stacked && hasCover) ...[
                          poster,
                          const SizedBox(height: 12),
                          heading,
                        ] else
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 14,
                            children: [
                              poster,
                              Expanded(child: heading),
                            ],
                          ),
                        const SizedBox(height: 12),
                        information,
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class MetadataArtwork extends StatefulWidget {
  const MetadataArtwork({
    super.key,
    required this.repository,
    required this.url,
    this.poster = false,
    this.decodeSize,
    this.fit = BoxFit.cover,
    this.fallback,
    this.loadingFallback,
    this.previewTitle,
    this.videoCoverKey,
  });
  final ChannelMetadataRepository repository;
  final String? url;
  final bool poster;
  final int? decodeSize;
  final BoxFit fit;
  final Widget? fallback, loadingFallback;
  final String? previewTitle;
  final String? videoCoverKey;
  @override
  State<MetadataArtwork> createState() => _MetadataArtworkState();
}

class _MetadataArtworkState extends State<MetadataArtwork> {
  Future<File?>? _file;
  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    final url = widget.url?.trim();
    final key = widget.videoCoverKey;
    _file = url == null || url.isEmpty
        ? null
        : key == null
        ? widget.repository.image(url)
        : widget.repository.cacheVideoCover(key, url);
  }

  @override
  void didUpdateWidget(MetadataArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url ||
        oldWidget.videoCoverKey != widget.videoCoverKey ||
        oldWidget.repository != widget.repository) {
      _load();
    }
  }

  Future<void> _preview(BuildContext context, File file, String title) =>
      showAuralisDialog<void>(
        context: context,
        builder: (_) => AuralisDialog(
          title: AuralisDialogTitle(
            title,
            actions: const [AuralisDialogClose(tooltip: 'Close poster')],
          ),
          width: 520,
          scrollable: false,
          content: Center(
            heightFactor: 1,
            child: Image(
              key: const ValueKey('channel-poster-preview'),
              image: ResizeImage(
                FileImage(file),
                width: 1040,
                height: 1440,
                policy: ResizeImagePolicy.fit,
              ),
              fit: BoxFit.contain,
              width: double.infinity,
              semanticLabel: '$title poster',
              errorBuilder: (_, _, _) => const Text('Poster unavailable.'),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final decodeSize = widget.decodeSize;
    final previewTitle = widget.previewTitle;
    final fallback = widget.fallback ?? const VideoEpisodePlaceholder();
    final file = _file;
    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.poster ? 12 : 0),
      child: file == null
          ? fallback
          : FutureBuilder<File?>(
              future: file,
              builder: (_, snapshot) {
                // A FutureBuilder can keep the previous result while a new
                // URL loads. Display artwork only for the current request.
                final image = snapshot.data;
                if (snapshot.connectionState != ConnectionState.done) {
                  return widget.loadingFallback ?? fallback;
                }
                if (image == null) return fallback;
                return Image(
                  image: ResizeImage(
                    FileImage(image),
                    width: decodeSize ?? (widget.poster ? 360 : 1400),
                    height: decodeSize,
                    policy: decodeSize == null
                        ? ResizeImagePolicy.exact
                        : ResizeImagePolicy.fit,
                  ),
                  fit: widget.fit,
                  errorBuilder: (_, _, _) => fallback,
                  frameBuilder: previewTitle == null
                      ? null
                      : (context, child, frame, _) => frame == null
                            ? child
                            : Stack(
                                fit: StackFit.passthrough,
                                children: [
                                  child,
                                  Positioned.fill(
                                    child: Material(
                                      type: MaterialType.transparency,
                                      child: Tooltip(
                                        message: 'View poster',
                                        child: InkWell(
                                          onTap: () => _preview(
                                            context,
                                            image,
                                            previewTitle,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                );
              },
            ),
    );
  }
}

class _TitleSearch extends StatefulWidget {
  const _TitleSearch({
    required this.repository,
    required this.initialQuery,
    required this.selected,
    required this.initialKind,
    required this.metadataSources,
  });
  final ChannelMetadataRepository repository;
  final String initialQuery;
  final ChannelTitle? selected;
  final MetadataKind initialKind;
  final MetadataSources metadataSources;
  @override
  State<_TitleSearch> createState() => _TitleSearchState();
}

class _TitleSearchState extends State<_TitleSearch> {
  static const _tmdbTokenHelp =
      'Add a TMDB API Read Access Token in Settings → Library to look up movies and TV.';
  static const _sources = {
    MetadataKind.any: 'Automatic · AniList first',
    MetadataKind.anime: 'Anime · AniList',
    MetadataKind.tvAndFilm: 'TV & films · TMDB',
    MetadataKind.movie: 'Movies · TMDB',
  };

  late final _query = TextEditingController(
    text: metadataSearchText(widget.initialQuery),
  );
  final _scroll = ScrollController();
  // Keep the text field's focus when the keyboard changes how the header scrolls.
  final _controlsKey = GlobalKey();
  late MetadataKind _kind = widget.metadataSources.restrict(widget.initialKind);
  late final _kinds = MetadataKind.values
      .map(widget.metadataSources.restrict)
      .toSet()
      .toList();
  List<ChannelTitle> _rows = [];
  bool _busy = false;
  bool _searched = false;
  String? _error;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    widget.repository.tmdbChanges.addListener(_search);
    _search();
  }

  @override
  void dispose() {
    _generation++;
    widget.repository.tmdbChanges.removeListener(_search);
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final term = _query.text.trim();
    final generation = ++_generation;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _searched = term.isNotEmpty;
      _busy = _searched;
      _error = null;
      _rows = [];
    });
    if (term.isEmpty) return;
    try {
      final rows = await widget.repository.search(term, kind: _kind);
      if (!mounted || generation != _generation) return;
      setState(() {
        _rows = rows.where(widget.metadataSources.allows).toList();
        _busy = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = switch (error) {
          TmdbTokenRequired() => _tmdbTokenHelp,
          TmdbTokenRejected() =>
            'TMDB rejected the token. Update it in Settings → Library.',
          _ => 'Could not search. Check your connection and try again.',
        };
        _busy = false;
      });
    }
  }

  Future<void> _submitSearch() {
    FocusScope.of(context).unfocus();
    return _search();
  }

  void _showSource(ChannelTitle title) {
    FocusScope.of(context).unfocus();
    final sourceSite = switch (title.provider) {
      'TMDB' => 'TMDB',
      _ => null,
    };
    showAuralisDialog<void>(
      context: context,
      builder: (dialog) => AuralisDialog(
        icon: Icons.link_rounded,
        title: Text('Source: ${title.provider}'),
        content: SelectableText(
          [
            if (title.url != null) title.url!,
            if (title.provider == 'TVmaze')
              'TVmaze · CC BY-SA 4.0 · https://www.tvmaze.com/api',
            if (title.provider == 'Wikipedia') 'Wikipedia contributors · CC BY-SA · Image rights vary; see the source article.',
            if (title.provider == 'AniList')
              'Title information and artwork from AniList.',
            if (title.provider == 'TMDB')
              'Title information and artwork from The Movie Database.',
          ].join('\n\n'),
          contextMenuBuilder: auralisTextContextMenu,
        ),
        actions: [
          if (sourceSite != null && title.url != null)
            TextButton(
              onPressed: () async {
                try {
                  await openExternalLink(title.url!);
                } catch (_) {
                  if (dialog.mounted) {
                    showAuralisNotice(dialog, 'Could not open $sourceSite.');
                  }
                }
              },
              child: Text('Open on $sourceSite'),
            ),
          if (title.url case final url?)
            TextButton(
              onPressed: () => Clipboard.setData(ClipboardData(text: url)),
              child: const Text('Copy source link'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _controls(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      key: _controlsKey,
      color: colors.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 6,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 4),
              child: TextField(
                contextMenuBuilder: auralisTextContextMenu,
                key: const ValueKey('channel-metadata-query'),
                controller: _query,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _submitSearch(),
                onChanged: (_) {
                  setState(() {
                    _generation++;
                    _busy = false;
                    _searched = false;
                    _rows = [];
                    _error = null;
                  });
                },
                decoration: InputDecoration(
                  hintText: _kind == MetadataKind.anime
                      ? 'Anime title'
                      : 'Title, IMDb ID, IMDb or TMDB link',
                  filled: true,
                  fillColor: colors.surfaceContainerHighest,
                  contentPadding: const EdgeInsetsDirectional.fromSTEB(
                    14,
                    10,
                    4,
                    10,
                  ),
                  border: auralisFieldBorder(),
                  enabledBorder: auralisFieldBorder(),
                  focusedBorder: auralisFieldBorder(
                    side: BorderSide(color: colors.primary),
                  ),
                  suffixIcon: Padding(
                    padding: const EdgeInsetsDirectional.only(end: 4),
                    child: IconButton(
                      tooltip: 'Search titles',
                      onPressed: _submitSearch,
                      icon: const Icon(Icons.search_rounded),
                    ),
                  ),
                ),
              ),
            ),
            if (_kinds.length > 1)
              ChoiceMenu<MetadataKind>(
                title: 'Search in',
                value: _kind,
                values: _kinds,
                label: (kind) => _sources[kind]!,
                onSelected: (kind) {
                  if (kind == _kind) return;
                  _kind = kind;
                  _submitSearch();
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _emptyResults() {
    final message =
        _error ??
        (_searched
            ? _kind != MetadataKind.anime && !widget.repository.tmdbConfigured
                  ? _tmdbTokenHelp
                  : 'No matching titles. Try another name or source.'
            : _query.text.trim().isEmpty
            ? 'Enter a title to search.'
            : 'Press Search to look up this title.');
    return SliverToBoxAdapter(
      child: Semantics(
        liveRegion: true,
        child: _busy
            ? const Padding(
                padding: EdgeInsets.all(14),
                child: Center(
                  child: SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      semanticsLabel: 'Searching titles…',
                    ),
                  ),
                ),
              )
            : MediaStatusCard(
                icon: _error == null
                    ? Icons.manage_search_rounded
                    : Icons.error_outline_rounded,
                title: message,
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AuralisDialog(
      title: AuralisDialogTitle(
        'Find a title',
        leading: const AuralisDialogIcon(Icons.manage_search_rounded),
        actions: [
          if (widget.selected case final selected?)
            IconButton(
              tooltip: 'Metadata source',
              onPressed: () => _showSource(selected),
              icon: const Icon(Icons.info_outline_rounded, size: 18),
            ),
          const AuralisDialogClose(tooltip: 'Close title picker'),
        ],
      ),
      width: 540,
      maxHeight: 580,
      scrollable: false,
      content: LayoutBuilder(
        builder: (context, box) {
          final canPin =
              box.maxHeight >= 150 + MediaQuery.textScalerOf(context).scale(44);
          final controls = _controls(context);
          return CustomScrollView(
            controller: _scroll,
            primary: false,
            shrinkWrap: true,
            scrollCacheExtent: const ScrollCacheExtent.pixels(80),
            slivers: [
              if (canPin)
                PinnedHeaderSliver(child: controls)
              else
                SliverToBoxAdapter(child: controls),
              if (_rows.isEmpty)
                _emptyResults()
              else
                SliverList.builder(
                  itemCount: _rows.length,
                  itemBuilder: (context, index) {
                    final row = _rows[index];
                    return _TitleResultCard(
                      key: ValueKey(('metadata-candidate', row.key)),
                      title: row,
                      repository: widget.repository,
                      selected: row.key == widget.selected?.key,
                      onTap: () => Navigator.pop(context, row),
                    );
                  },
                ),
            ],
          );
        },
      ),
    );
  }
}

class _TitleResultCard extends StatelessWidget {
  const _TitleResultCard({
    super.key,
    required this.title,
    required this.repository,
    required this.selected,
    required this.onTap,
  });

  final ChannelTitle title;
  final ChannelMetadataRepository repository;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = selected ? colors.onPrimaryContainer : colors.onSurface;
    final detail = selected ? foreground : colors.onSurfaceVariant;
    return Semantics(
      selected: selected,
      child: AuralisOptionCard(
        selected: selected,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              spacing: 10,
              children: [
                SizedBox(
                  width: 46,
                  height: 64,
                  child: MetadataArtwork(
                    repository: repository,
                    url: title.cover,
                    poster: true,
                    decodeSize: (64 * MediaQuery.devicePixelRatioOf(context))
                        .ceil(),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 4,
                    children: [
                      Text(
                        title.title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: foreground,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        [
                          if (title.year case final year?) '$year',
                          if (title.format case final format?)
                            format.replaceAll('_', ' '),
                          title.provider,
                        ].join(' · '),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: detail,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  selected
                      ? Icons.check_circle_rounded
                      : Icons.chevron_right_rounded,
                  size: 18,
                  color: detail,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
