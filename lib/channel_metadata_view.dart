import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_popups.dart';
import 'channel_metadata.dart';
import 'video_channel_editions.dart';

class ChannelMetadataHeader extends StatefulWidget {
  const ChannelMetadataHeader({
    super.key,
    required this.channelId,
    required this.channelName,
    required this.repository,
    this.match,
    this.onPlay,
    this.onSelectionChanged,
    this.editions = const [],
    this.edition,
    this.onEditionSelected,
  });
  final int channelId;
  final String channelName;
  final ChannelMetadataRepository repository;
  final Future<MetadataMatch>? match;
  final VoidCallback? onPlay;
  final VoidCallback? onSelectionChanged;
  final List<VideoChannelEdition> editions;
  final VideoChannelEdition? edition;
  final ValueChanged<VideoChannelEdition>? onEditionSelected;
  @override
  State<ChannelMetadataHeader> createState() => _ChannelMetadataHeaderState();
}

class _ChannelMetadataHeaderState extends State<ChannelMetadataHeader> {
  late Future<MetadataMatch> _match;
  bool _expanded = false;
  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _match =
        widget.match ??
        widget.repository.identify(widget.channelId, widget.channelName);
  }

  @override
  void didUpdateWidget(ChannelMetadataHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.edition?.key != widget.edition?.key) _expanded = false;
    if (oldWidget.channelId != widget.channelId ||
        oldWidget.channelName != widget.channelName ||
        oldWidget.repository != widget.repository ||
        !identical(oldWidget.match, widget.match)) {
      _expanded = false;
      _load();
    }
  }

  Future<void> _choose(ChannelTitle? selected) async {
    final repository = widget.repository;
    final id = widget.channelId, name = widget.channelName;
    final result = await showAuralisDialog<ChannelTitle>(
      context: context,
      builder: (_) => _TitleSearch(
        repository: repository,
        initialQuery: name,
        selected: selected,
      ),
    );
    if (result == null) return;
    await repository.select(id, name, result);
    if (!mounted || widget.channelId != id || widget.repository != repository) {
      return;
    }
    setState(() {
      _expanded = false;
      if (widget.match == null) _match = repository.identifySaved(id);
    });
    widget.onSelectionChanged?.call();
  }

  Widget _art(String? url, {bool poster = false}) =>
      MetadataArtwork(repository: widget.repository, url: url, poster: poster);

  Widget _editionMenu(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final selected = widget.editions
        .where((option) => option.key == widget.edition?.key)
        .firstOrNull;
    final movieKeys = [
      for (final option in widget.editions)
        if (option.isMovie) option.key,
    ];
    String label(VideoChannelEdition option) => switch (movieKeys.length) {
      _ when !option.isMovie => option.label,
      1 => 'Movie',
      _ => 'Movie ${movieKeys.indexOf(option.key) + 1}',
    };
    final currentLabel = selected == null ? 'Choose edition' : label(selected);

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
        enabled: widget.onEditionSelected != null,
        onSelected: (option) => widget.onEditionSelected?.call(option),
        itemBuilder: (_) => [
          for (final option in widget.editions)
            PopupMenuItem(
              value: option,
              padding: EdgeInsets.zero,
              child: AuralisMenuRow(
                title: label(option),
                subtitle: option.isMovie && movieKeys.length > 1
                    ? option.title?.title ?? option.label
                    : null,
                selected: option.key == selected?.key,
              ),
            ),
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

  @override
  Widget build(BuildContext context) => FutureBuilder<MetadataMatch>(
    future: _match,
    builder: (context, snapshot) {
      final data = snapshot.data;
      final edition = widget.edition;
      final title = edition == null ? data?.selected : edition.title;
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
                final largeText =
                    MediaQuery.textScalerOf(context).scale(16) > 24;
                final desktop = box.maxWidth >= 780 && !largeText;
                final stacked = box.maxWidth < 328 || largeText;
                final banner = title?.banner;
                final poster = title?.cover == null
                    ? null
                    : SizedBox(
                        width: desktop
                            ? 126
                            : stacked
                            ? 100
                            : 105,
                        height: desktop
                            ? 184
                            : stacked
                            ? 145
                            : 155,
                        child: _art(title!.cover, poster: true),
                      );
                final heading = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title?.title ?? edition?.label ?? widget.channelName,
                      key: const ValueKey('channel-metadata-title'),
                      style:
                          (desktop ? theme.headlineMedium : theme.headlineSmall)
                              ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    if (title?.studio?.isNotEmpty == true) ...[
                      const SizedBox(height: 8),
                      Text(title!.studio!, style: theme.bodyMedium),
                    ],
                    if (title != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        [
                          if (title.year != null) '${title.year}',
                          if (title.format != null)
                            title.format!.replaceAll('_', ' '),
                          if (title.status != null) title.status!,
                          if (title.rating != null)
                            '${title.rating!.toStringAsFixed(1)}${title.provider == 'AniList' ? '/100' : '/10'}',
                        ].join(' · '),
                        style: theme.bodyMedium?.copyWith(
                          color: colors.primary,
                        ),
                      ),
                    ],
                  ],
                );
                final information = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.editions.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _editionMenu(context),
                      ),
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
                            label: const Text('Start'),
                          ),
                        TextButton.icon(
                          key: const ValueKey('channel-metadata-choose'),
                          onPressed: () => _choose(data?.selected),
                          icon: const Icon(Icons.manage_search_rounded),
                          label: Text(
                            data?.selected == null
                                ? 'Identify title'
                                : 'Change title',
                          ),
                        ),
                      ],
                    ),
                    if (snapshot.connectionState != ConnectionState.done)
                      const Padding(
                        padding: EdgeInsets.only(top: 4),
                        child: Text('Finding title information…'),
                      )
                    else if (title == null)
                      Text(
                        edition != null
                            ? 'Catalogue details are unavailable for this edition.'
                            : data?.failed == true
                            ? 'Title information is unavailable. Your videos are ready to play. Search again when online.'
                            : 'No confident match. Search and select a title to add its details.',
                        style: theme.bodySmall,
                      ),
                    if (title != null) ...[
                      if (title.description.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 620),
                          child: Text(
                            title.description,
                            key: const ValueKey('channel-metadata-description'),
                            maxLines: _expanded ? null : (desktop ? 3 : 4),
                            overflow: _expanded
                                ? TextOverflow.visible
                                : TextOverflow.ellipsis,
                            style: theme.bodyMedium?.copyWith(height: 1.45),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () =>
                              setState(() => _expanded = !_expanded),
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
                      if (title.episodes != null || title.minutes != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          [
                            if (title.episodes != null)
                              '${title.episodes} catalogue episodes',
                            if (title.minutes != null)
                              '${title.minutes} min${title.format == 'Film' || title.format == 'MOVIE' ? '' : ' / episode'}',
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
                          key: const ValueKey(
                            'channel-metadata-desktop-banner',
                          ),
                          end: 0,
                          top: 0,
                          bottom: 0,
                          width: box.maxWidth * .43,
                          child: _art(banner),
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
                            maxWidth: banner == null ? 860 : box.maxWidth * .64,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(22),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              spacing: 20,
                              children: [
                                ?poster,
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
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
                    ],
                  );
                }

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (banner != null)
                      SizedBox(
                        height: 150,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            _art(banner),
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
                          ],
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (poster == null)
                            heading
                          else if (stacked) ...[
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
    },
  );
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
  });
  final ChannelMetadataRepository repository;
  final String? url;
  final bool poster;
  final int? decodeSize;
  final BoxFit fit;
  final Widget? fallback;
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
    _file = widget.url == null ? null : widget.repository.image(widget.url!);
  }

  @override
  void didUpdateWidget(MetadataArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url ||
        oldWidget.repository != widget.repository) {
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final decodeSize = widget.decodeSize;
    final fallback =
        widget.fallback ??
        ColoredBox(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          child: const Center(child: Icon(Icons.movie_outlined, size: 32)),
        );
    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.poster ? 12 : 0),
      child: FutureBuilder<File?>(
        future: _file,
        builder: (_, snapshot) => snapshot.data == null
            ? fallback
            : Image(
                image: ResizeImage(
                  FileImage(snapshot.data!),
                  width: decodeSize ?? (widget.poster ? 360 : 1400),
                  height: decodeSize,
                  policy: decodeSize == null
                      ? ResizeImagePolicy.exact
                      : ResizeImagePolicy.fit,
                ),
                fit: widget.fit,
                errorBuilder: (_, _, _) => fallback,
              ),
      ),
    );
  }
}

class _TitleSearch extends StatefulWidget {
  const _TitleSearch({
    required this.repository,
    required this.initialQuery,
    required this.selected,
  });
  final ChannelMetadataRepository repository;
  final String initialQuery;
  final ChannelTitle? selected;
  @override
  State<_TitleSearch> createState() => _TitleSearchState();
}

class _TitleSearchState extends State<_TitleSearch> {
  static const _sources = {
    MetadataKind.any: 'Automatic · AniList first',
    MetadataKind.anime: 'Anime · AniList',
    MetadataKind.series: 'TV series · TVmaze',
    MetadataKind.film: 'Films · Wikipedia',
  };

  late final _query = TextEditingController(
    text: cleanChannelTitle(widget.initialQuery),
  );
  MetadataKind _kind = MetadataKind.any;
  List<ChannelTitle> _rows = [];
  bool _busy = false;
  String? _error;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    _search();
  }

  @override
  void dispose() {
    _generation++;
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final term = _query.text.trim();
    final generation = ++_generation;
    if (term.isEmpty) {
      setState(() {
        _busy = false;
        _rows = [];
        _error = 'Enter a title.';
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _rows = [];
    });
    try {
      final rows = await widget.repository.search(term, kind: _kind);
      if (!mounted || generation != _generation) return;
      setState(() {
        _rows = rows;
        _busy = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = 'Could not search. Check your connection and try again.';
        _busy = false;
      });
    }
  }

  Future<void> _chooseSource() async {
    FocusScope.of(context).unfocus();
    final kind = await showAuralisDialog<MetadataKind>(
      context: context,
      builder: (dialog) => AuralisDialog(
        title: const Text('Search in'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final entry in _sources.entries)
              AuralisChoiceTile(
                title: Text(entry.value),
                selected: entry.key == _kind,
                onTap: () => Navigator.pop(dialog, entry.key),
              ),
          ],
        ),
      ),
    );
    if (!mounted || kind == null || kind == _kind) return;
    _kind = kind;
    await _search();
  }

  void _showSource(ChannelTitle title) {
    FocusScope.of(context).unfocus();
    showAuralisDialog<void>(
      context: context,
      builder: (dialog) => AuralisDialog(
        title: Text('Source: ${title.provider}'),
        content: SelectableText(
          [
            if (title.url != null) title.url!,
            if (title.provider == 'TVmaze')
              'TVmaze · CC BY-SA 4.0 · https://www.tvmaze.com/api',
            if (title.provider == 'Wikipedia') 'Wikipedia contributors · CC BY-SA · Image rights vary; see the source article.',
            if (title.provider == 'AniList')
              'Title information and artwork from AniList.',
          ].join('\n\n'),
        ),
        actions: [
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

  @override
  Widget build(BuildContext context) {
    return AuralisDialog(
      title: const Text('Find the correct title'),
      width: 560,
      maxWidth: 620,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('channel-metadata-query'),
            controller: _query,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _search(),
            onChanged: (_) {
              setState(() {
                _generation++;
                _busy = false;
                _rows = [];
                _error = null;
              });
            },
            decoration: InputDecoration(
              labelText: 'Anime, movie or series',
              suffixIcon: IconButton(
                tooltip: 'Search titles',
                onPressed: _search,
                icon: const Icon(Icons.search_rounded),
              ),
            ),
          ),
          const SizedBox(height: 10),
          AuralisChoiceTile(
            title: const Text('Search in'),
            subtitle: Text(_sources[_kind]!),
            trailing: const Icon(Icons.expand_more_rounded),
            onTap: _chooseSource,
          ),
          const SizedBox(height: 8),
          if (_busy)
            const Text('Searching titles…')
          else if (_error != null)
            Text(_error!)
          else if (_rows.isEmpty)
            const Text('No matching titles. Try another name or catalogue.')
          else
            for (final (index, row) in _rows.indexed) ...[
              if (index > 0) const Divider(height: 1),
              ListTile(
                key: ValueKey(('metadata-candidate', row.key)),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 2,
                  vertical: 6,
                ),
                leading: SizedBox(
                  width: 42,
                  height: 62,
                  child: MetadataArtwork(
                    repository: widget.repository,
                    url: row.cover,
                    poster: true,
                  ),
                ),
                title: Text(row.title),
                subtitle: Text(
                  [
                    row.provider,
                    if (row.year != null) '${row.year}',
                    if (row.format != null) row.format!,
                    if (row.nativeTitle != null) row.nativeTitle!,
                    if (row.description.isNotEmpty) row.description,
                  ].join(' · '),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => Navigator.pop(context, row),
              ),
            ],
        ],
      ),
      actions: [
        if (widget.selected case final title?)
          TextButton(
            onPressed: () => _showSource(title),
            child: const Text('Metadata source'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}
