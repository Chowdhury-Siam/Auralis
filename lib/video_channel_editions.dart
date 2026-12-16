import 'dart:isolate';

import 'channel_metadata.dart';
import 'models.dart';
import 'native/core.dart';
import 'video_anime.dart';
import 'video_episode_title.dart';

class VideoChannelEdition {
  const VideoChannelEdition({
    required this.key,
    required this.label,
    this.title,
    this.season,
    this.cour,
    this.isMovie = false,
    this.isSpecial = false,
  });

  final String key, label;
  final ChannelTitle? title;
  final int? season, cour;
  final bool isMovie, isSpecial;
}

typedef VideoEditionGroups = ({
  List<VideoChannelEdition> editions,
  Map<String, VideoChannelEdition> byVideo,
});

bool _tv(ChannelTitle title) => const ['TV', 'TV_SHORT'].contains(title.format);
String? _format(String? format) => switch (format) {
  'MOVIE' || 'Film' => 'Movie',
  'OVA' || 'OAD' => 'OVA',
  'ONA' => 'ONA',
  'SPECIAL' || 'TV_SPECIAL' => 'Special',
  _ => null,
};
const _formatWord = r'movie|film|ova|oad|ona|specials?|sp|recap';
final _formatTag = RegExp(
  '\\b($_formatWord)(?=\\s*(?:\$|[0-9)#\\]:–—-]))',
  caseSensitive: false,
);
final _trailingFormat = RegExp(
  '[\\s:–—\\-\\[(]+(?:the\\s+)?(?:$_formatWord)(?:\\s*#?\\s*\\d{1,3})?[\\s\\])]*\$',
  caseSensitive: false,
);
final _extraNumber = RegExp(
  '\\b(?:$_formatWord)\\s*#?\\s*0*(\\d{1,3})\\b',
  caseSensitive: false,
);
final _leadingFormat = RegExp(
  '^\\s*(?:[\\[(]?(?:the\\s+)?(?:$_formatWord)[\\])]?\\s*[-:–—]|'
  'gekijouban\\b|劇場版)\\s*',
  caseSensitive: false,
);
final _theatricalTitle = RegExp(
  r'^\s*(?:gekijouban\b|劇場版)',
  caseSensitive: false,
);
final _extraTag = RegExp(
  r'\b(?:ncop|nced|op|ed|pv|cm|trailer|preview|creditless|bonus)'
  r'\s*\d{0,3}(?=\s*(?:$|[)\]:–—-]))',
  caseSensitive: false,
);
final _releaseYear = RegExp(
  r'\s+(?:\((?:19|20)\d{2}\)|\[(?:19|20)\d{2}\]|(?:19|20)\d{2})$',
);
final _leadingGroup = RegExp(
  r'^\[[^\[\]]+\]\s*(?=[\p{L}\p{N}])',
  unicode: true,
);

String? _fileFormat(String name) {
  if (_theatricalTitle.hasMatch(name.replaceFirst(_leadingGroup, ''))) {
    return 'Movie';
  }
  return switch (_formatTag.firstMatch(name)?[1]?.toLowerCase()) {
    'movie' || 'film' => 'Movie',
    'ova' || 'oad' => 'OVA',
    'ona' => 'ONA',
    'special' || 'specials' || 'sp' || 'recap' => 'Special',
    _ => _extraTag.hasMatch(name) ? 'Extras' : null,
  };
}

String? _editionFormat(String cleaned, AnimeEpisodeNumber? episode) {
  if (episode != null && (episode.title.season ?? 0) > 0 && !episode.special) {
    return _fileFormat(episode.title.name);
  }
  return _fileFormat(cleaned);
}

String _name(String value) => cleanChannelTitle(animeTitleParts(value).name);

String _editionName(String value) => value
    .replaceFirst(_leadingFormat, '')
    .replaceFirst(_releaseYear, '')
    .replaceFirst(_trailingFormat, '')
    .replaceFirst(_releaseYear, '');

Set<String> _editionNames(String value) {
  final untagged = value.replaceFirst(_leadingGroup, '');
  return {
    _name(value),
    _name(_editionName(value)),
    _name(_editionName(untagged)),
  }..remove('');
}

/// Plausible named editions can be attached to a different season in AniList.
bool needsNamedVideoEdition(
  Track video,
  MusicChat channel,
  ChannelTitle? base,
) {
  final cleaned = formatVideoTitle(video.title);
  final episode = parseAnimeEpisode(video.title);
  final format = _editionFormat(cleaned, episode);
  if (format == 'Extras') return false;
  if (format != null) return true;
  if (episode != null || animeTitleParts(cleaned).season != null) {
    return false;
  }
  if (video.duration >= const Duration(minutes: 40)) return true;
  final name = _name(cleaned);
  return [channel.title, if (base != null) ...animeCatalogueAliases(base)]
      .map(_name)
      .any((prefix) => prefix.length >= 5 && name.startsWith('$prefix '));
}

String _seasonLabel(int season, int? cour) =>
    'Season $season${cour == null ? '' : ' · Part $cour'}';

/// Use directed, unambiguous catalogue links for TV sequels with subtitles.
Map<String, int> animeEditionSeasonNumbers(
  Map<String, ChannelTitle> titles,
  Map<String, AnimeEditions> relations,
) {
  final numbers = <String, int>{};
  final edges = <String, Set<String>>{};
  final splitCours = <String>{};
  for (final item in titles.values.where(_tv)) {
    final parts = animeCatalogueParts(item);
    final links = relations[item.id];
    if (parts.cour != null) splitCours.add(item.id);
    if (parts.season case final season?) {
      numbers[item.id] = season;
    } else if (links?.hasPrequel == false &&
        links!.prequels.isEmpty &&
        parts.cour == null) {
      numbers[item.id] = 1;
    }
    for (final next in links?.sequels ?? const <String>[]) {
      if (titles[next] case final sequel? when _tv(sequel)) {
        edges.putIfAbsent(item.id, () => {}).add(next);
      }
    }
    for (final previous in links?.prequels ?? const <String>[]) {
      if (titles[previous] case final prequel? when _tv(prequel)) {
        edges.putIfAbsent(previous, () => {}).add(item.id);
      }
    }
  }
  if (NativeCore.instance case final core?) {
    final keys = {
      ...titles.keys,
      ...numbers.keys,
      ...splitCours,
      ...edges.keys,
      for (final next in edges.values) ...next,
    }.toList();
    final slots = {for (final (slot, key) in keys.indexed) key: slot};
    final result = core.franchise(
      nodes: keys.length,
      sequence: [
        for (final entry in edges.entries)
          for (final next in entry.value) (slots[entry.key]!, slots[next]!),
      ],
      seeds: [for (final entry in numbers.entries) (slots[entry.key]!, entry.value)],
      splitCours: [for (final key in splitCours) slots[key]!],
    );
    if (result != null) {
      return {
        for (final (slot, value) in result.seasons.indexed)
          keys[slot]: ?value,
      };
    }
  }
  final incoming = <String, int>{};
  for (final next in edges.values.expand((items) => items)) {
    incoming.update(next, (count) => count + 1, ifAbsent: () => 1);
  }
  final neighbors = <String, List<(String, int)>>{};
  for (final entry in edges.entries) {
    if (entry.value.length != 1) continue;
    final next = entry.value.single;
    if (incoming[next] != 1) continue;
    final delta = splitCours.contains(next) ? 0 : 1;
    neighbors.putIfAbsent(entry.key, () => []).add((next, delta));
    neighbors.putIfAbsent(next, () => []).add((entry.key, -delta));
  }
  final ready = numbers.keys.toList();
  for (var offset = 0; offset < ready.length; offset++) {
    final current = ready[offset];
    for (final (id, delta) in neighbors[current] ?? const <(String, int)>[]) {
      if (numbers.containsKey(id)) continue;
      final season = numbers[current]! + delta;
      if (season < 1) continue;
      numbers[id] = season;
      ready.add(id);
    }
  }
  return numbers;
}

/// Load adjacent editions without searching once for every file. A branch is
/// followed only as far as needed for the numbered seasons in this channel.
Future<Map<String, AnimeEditions>> loadVideoChannelEditions(
  ChannelMetadataRepository repository,
  ChannelTitle base,
  Set<int> seasons, {
  required MusicChat channel,
  Iterable<Track> namedEditions = const [],
  required bool Function() active,
  void Function()? onUnavailable,
}) async {
  final titles = {base.id: base};
  final results = <String, AnimeEditions>{};
  final pending = [base];
  final visited = <String>{};
  while (pending.isNotEmpty && visited.length < 16 && active()) {
    final title = pending.removeAt(0);
    if (!visited.add(title.id)) continue;
    final related = await repository.animeEditions(title);
    if (!active()) break;
    if (related == null || related.stale) onUnavailable?.call();
    if (related == null) continue;
    results[title.id] = related;
    for (final entry in related.related) {
      titles.putIfAbsent(entry.id, () => entry);
    }
    final haveSeasons = animeEditionSeasonNumbers(
      titles,
      results,
    ).values.toSet();
    if (haveSeasons.containsAll(seasons) &&
        (namedEditions.isEmpty ||
            groupVideoChannelEditions(
                      channel,
                      namedEditions,
                      MetadataMatch(selected: base),
                      results,
                    ).byVideo.values
                    .where((edition) => edition.title != null)
                    .length ==
                namedEditions.length)) {
      break;
    }
    for (final id in [...related.prequels, ...related.sequels]) {
      if (titles[id] case final candidate? when _tv(candidate)) {
        if (!visited.contains(id)) pending.add(candidate);
      }
    }
  }
  return results;
}

/// Exact title matching also works for films and specials outside the channel's
/// known catalogue relations. Search each cleaned name once, within a budget.
Future<List<ChannelTitle>> searchNamedVideoEditions(
  ChannelMetadataRepository repository,
  Iterable<Track> videos, {
  required bool Function() active,
  void Function()? onUnavailable,
}) async {
  final titles = <String, ChannelTitle>{};
  final searched = <String>{};
  for (final video in videos) {
    if (!active() || searched.length >= 6) break;
    final cleaned = formatVideoTitle(video.title);
    final name = _editionName(cleaned.replaceFirst(_leadingGroup, ''));
    final query = _name(name);
    final format = _fileFormat(cleaned);
    if (query.length < 4 ||
        _fileFormat(query) != null && !query.contains(' ')) {
      continue;
    }
    if (!searched.add(query)) continue;
    List<ChannelTitle> found;
    try {
      found = await repository.search(name, kind: MetadataKind.anime);
    } catch (_) {
      onUnavailable?.call();
      continue;
    }
    final matches = {
      for (final title in found)
        if (_format(title.format) != null &&
            (format == null || _format(title.format) == format) &&
            animeCatalogueAliases(title).expand(_editionNames).contains(query))
          title.key: title,
    };
    if (matches.length == 1) titles.addAll(matches);
  }
  return titles.values.toList();
}

({List<ChannelTitle> providers, Map<String, Object?> policy})
publishedVideoSeriesPolicy(
  MusicChat channel,
  MetadataMatch? match,
  Map<String, AnimeEditions> relations,
  Iterable<ChannelTitle> additionalTitles,
) {
  final base = match?.selected;
  final titles = {
    for (final title in additionalTitles) title.id: title,
    ?base?.id: ?base,
    for (final result in relations.values)
      for (final title in result.related)
        if (title.id != base?.id) title.id: title,
  };
  final seasons = animeEditionSeasonNumbers(titles, relations);
  final providers = titles.values.where(
    (title) => title.provider == 'AniList' && (_tv(title) || _format(title.format) != null),
  ).toList();
  final baseSlot = providers.indexWhere((title) => title.id == base?.id);
  return (
    providers: providers,
    policy: {
      'names': {
        _name(channel.title),
        if (base != null) ...animeCatalogueAliases(base).map(_name),
      }.where((name) => name.isNotEmpty).toList(),
      'providers': [
        for (final title in providers)
          {
            'id': title.id,
            'title': title.title,
            'format': ?_format(title.format),
            'names': animeCatalogueAliases(title)
                .expand(_editionNames).toSet().toList(),
            'display': animeCatalogueParts(title).name,
            'season': ?seasons[title.id],
            'cour': ?animeCatalogueParts(title).cour,
            'episodes': ?title.episodes,
            'cover': ?title.cover,
          },
      ],
      if (baseSlot >= 0) 'base': baseSlot,
    },
  );
}

VideoEditionGroups groupVideoChannelEditions(
  MusicChat channel,
  Iterable<Track> videos,
  MetadataMatch? match,
  Map<String, AnimeEditions> relations, {
  Iterable<ChannelTitle> additionalTitles = const [],
  VideoEditionGroups? previous,
  Map<String, int> pins = const {},
}) {
  final base = match?.selected;
  final titles = <String, ChannelTitle>{
    for (final title in additionalTitles) title.id: title,
    ?base?.id: ?base,
    for (final result in relations.values)
      for (final title in result.related)
        if (title.id != base?.id) title.id: title,
  };
  final seasons = animeEditionSeasonNumbers(titles, relations);
  final catalogueNames = {
    for (final title in titles.values)
      title.id: animeCatalogueAliases(title).expand(_editionNames).toSet(),
  };
  final matchingNames = <String>{
    _name(channel.title),
    if (base != null) ...animeCatalogueAliases(base).map(_name),
  }..remove('');
  final editions = <String, VideoChannelEdition>{
    if (previous != null)
      for (final edition in previous.editions) edition.key: edition,
  };
  final byVideo = <String, VideoChannelEdition>{...?previous?.byVideo};

  for (final video in videos) {
    if (pins[video.id] case final int season) {
      final key = 'manual-season:$season';
      byVideo[video.id] = editions.putIfAbsent(key, () => VideoChannelEdition(
        key: key, label: _seasonLabel(season, null), season: season,
      ));
      continue;
    }
    final episode = parseAnimeEpisode(video.title);
    final cleaned = formatVideoTitle(video.title);
    final parts =
        episode?.title ??
        animeEpisodeRangeTitle(cleaned) ??
        animeTitleParts(cleaned);
    final names = _editionNames(parts.name);
    final name = _name(parts.name);
    final normalized = _name(_editionName(parts.name));
    final isKnownSeries =
        name.isEmpty ||
        names.any(matchingNames.contains) ||
        (episode != null &&
            animeEpisodeQuery(episode, channel.title, match)?.selected != null);
    final explicitFormat = _editionFormat(cleaned, episode);
    final season = parts.season;
    final cour = parts.cour;
    final number = episode?.number;
    final extraNumber = _extraNumber.firstMatch(cleaned)?[1];

    bool numberFits(ChannelTitle title) =>
        number == null || title.episodes == null || number <= title.episodes!;
    bool nameMatches(ChannelTitle title) =>
        names.any(catalogueNames[title.id]!.contains);

    ChannelTitle? selected;
    final exact = titles.values.where((title) {
      if (!nameMatches(title) || !numberFits(title)) return false;
      final format = _format(title.format);
      if (explicitFormat != null && format != explicitFormat) return false;
      if (format != null) {
        return season == null || season == 0 || format == 'ONA';
      }
      if (episode?.special == true) return false;
      return season == null ||
          (seasons[title.id] == season &&
              animeCatalogueParts(title).cour == cour);
    }).toList();
    if (exact.length == 1) selected = exact.single;

    final format =
        explicitFormat ?? (episode?.special == true ? 'Special' : null);
    if (selected == null &&
        explicitFormat != null &&
        extraNumber == null &&
        (isKnownSeries || _name(explicitFormat) == normalized)) {
      final candidates = titles.values
          .where(
            (title) =>
                _format(title.format) == explicitFormat && numberFits(title),
          )
          .toList();
      if (candidates.length == 1) selected = candidates.single;
    }
    if (selected == null &&
        season != null &&
        season > 0 &&
        format == null &&
        isKnownSeries) {
      final seasonTitles = titles.values
          .where(
            (title) =>
                _tv(title) &&
                seasons[title.id] == season &&
                animeCatalogueParts(title).cour == cour,
          )
          .toList();
      final candidates = seasonTitles.where(numberFits).toList();
      if (seasonTitles.isNotEmpty && candidates.isEmpty) continue;
      if (candidates.length == 1) selected = candidates.single;
    }
    if (selected == null &&
        episode != null &&
        season == null &&
        format == null &&
        isKnownSeries &&
        base != null &&
        numberFits(base)) {
      selected = base;
    }

    final selectedFormat = _format(selected?.format) ?? format;
    final selectedSeason = selectedFormat == null
        ? season ?? (selected == null ? null : seasons[selected.id])
        : null;
    final selectedCour =
        cour ?? (selected == null ? null : animeCatalogueParts(selected).cour);
    final String key, label;
    if (selectedSeason != null && selectedSeason > 0) {
      final series = selected != null || isKnownSeries ? '' : parts.name;
      key = 'season:$selectedSeason:$selectedCour:${_name(series)}';
      final seasonLabel = _seasonLabel(selectedSeason, selectedCour);
      label = series.isEmpty ? seasonLabel : '$seasonLabel · $series';
    } else if (selected != null) {
      key = 'catalogue:${selected.key}';
      label = selectedFormat == null
          ? selected.title
          : '$selectedFormat · ${selected.title}';
    } else if (selectedFormat != null) {
      key = 'format:$selectedFormat:$extraNumber:$normalized';
      final formatLabel = extraNumber == null
          ? selectedFormat
          : '$selectedFormat $extraNumber';
      label =
          isKnownSeries ||
              _name(formatLabel) == normalized ||
              _name(selectedFormat) == normalized
          ? formatLabel
          : '$formatLabel · ${parts.name}';
    } else if (episode != null && isKnownSeries) {
      key = 'episodes';
      label = 'Episodes';
    } else {
      continue;
    }
    final previous = editions[key];
    final edition = previous?.title != null
        ? previous!
        : VideoChannelEdition(
            key: key,
            label: label,
            title: selected,
            season: selectedSeason,
            cour: selectedCour,
            isMovie: selectedFormat == 'Movie',
            isSpecial: selectedFormat == 'Special',
          );
    editions[key] = edition;
    byVideo[video.id] = edition;
  }
  // A title may be established by a later file in the same edition.
  return (
    editions: editions.values.toList()
      ..sort((a, b) {
        final season = (a.season ?? 1000).compareTo(b.season ?? 1000);
        if (season != 0) return season;
        final part = (a.cour ?? 0).compareTo(b.cour ?? 0);
        return part != 0 ? part : a.label.compareTo(b.label);
      }),
    byVideo: byVideo.map((id, edition) => MapEntry(id, editions[edition.key]!)),
  );
}

Future<VideoEditionGroups> prepareVideoChannelEditions(
  MusicChat channel,
  List<Track> tracks,
  MetadataMatch match,
  Map<String, AnimeEditions> relations, {
  List<ChannelTitle> additionalTitles = const [],
}) {
  VideoEditionGroups build() => groupVideoChannelEditions(
    channel,
    tracks,
    match,
    relations,
    additionalTitles: additionalTitles,
  );
  return tracks.length < 128
      ? Future.sync(build)
      : Isolate.run(build, debugName: 'Video edition grouping');
}
