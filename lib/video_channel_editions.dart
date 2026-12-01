import 'channel_metadata.dart';
import 'models.dart';
import 'video_anime.dart';
import 'video_episode_title.dart';

class VideoChannelEdition {
  const VideoChannelEdition({
    required this.key,
    required this.label,
    this.title,
    this.season,
    this.cour,
  });

  final String key, label;
  final ChannelTitle? title;
  final int? season, cour;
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
final _formatTag = RegExp(
  r'\b(movie|film|ova|oad|ona|specials?|recap)\b(?=\s*(?:$|[0-9)#\]:–—-]))',
  caseSensitive: false,
);
final _trailingFormat = RegExp(
  r'[\s:–—\-\[(]+(?:movie|film|ova|oad|ona|special|recap)[\s\])]*$',
  caseSensitive: false,
);
final _extraNumber = RegExp(
  r'\b(movie|film|ova|oad|ona|specials?)\s*#?\s*0*(\d{1,2})\b',
  caseSensitive: false,
);
final _leadingFormat = RegExp(
  r'^\s*[\[(]?(?:movie|film|ova|oad|ona|special|recap)[\])]?\s*[-:–—]\s*',
  caseSensitive: false,
);

String? _fileFormat(String name) {
  return switch (_formatTag.firstMatch(name)?[1]?.toLowerCase()) {
    'movie' || 'film' => 'Movie',
    'ova' || 'oad' => 'OVA',
    'ona' => 'ONA',
    'special' || 'specials' || 'recap' => 'Special',
    _ => null,
  };
}

String _name(String value) => cleanChannelTitle(animeTitleParts(value).name);

bool _exactName(String name, ChannelTitle title) =>
    name.isNotEmpty &&
    animeCatalogueAliases(title).any((candidate) => _name(candidate) == name);

String _seasonLabel(int season, int? cour) =>
    'Season $season${cour == null ? '' : ' · Part $cour'}';

/// Use directed, unambiguous catalogue links for TV sequels with subtitles.
Map<String, int> _seasonNumbers(
  Map<String, ChannelTitle> titles,
  Map<String, AnimeEditions> relations,
) {
  final numbers = <String, int>{};
  final edges = <String, Set<String>>{};
  for (final item in titles.values.where(_tv)) {
    final parts = animeCatalogueParts(item);
    final links = relations[item.id];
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
  final incoming = <String, int>{};
  for (final next in edges.values.expand((items) => items)) {
    incoming.update(next, (count) => count + 1, ifAbsent: () => 1);
  }
  var changed = true;
  while (changed) {
    changed = false;
    for (final entry in edges.entries) {
      if (entry.value.length != 1) continue;
      final next = entry.value.single;
      if (incoming[next] != 1) continue;
      final previousSeason = numbers[entry.key], nextSeason = numbers[next];
      final isPart = animeCatalogueParts(titles[next]!).cour != null;
      if (previousSeason != null && nextSeason == null) {
        numbers[next] = previousSeason + (isPart ? 0 : 1);
        changed = true;
      } else if (nextSeason != null && previousSeason == null) {
        final season = nextSeason - (isPart ? 0 : 1);
        if (season < 1) continue;
        numbers[entry.key] = season;
        changed = true;
      }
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
  required bool Function() active,
}) async {
  final titles = {base.id: base};
  final results = <String, AnimeEditions>{};
  final pending = [base];
  final visited = <String>{};
  while (pending.isNotEmpty && visited.length < 16 && active()) {
    final title = pending.removeAt(0);
    if (!visited.add(title.id)) continue;
    final related = await repository.animeEditions(title);
    if (related == null) continue;
    results[title.id] = related;
    for (final entry in related.related) {
      titles.putIfAbsent(entry.id, () => entry);
    }
    if (seasons
        .difference(_seasonNumbers(titles, results).values.toSet())
        .isEmpty) {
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

VideoEditionGroups groupVideoChannelEditions(
  MusicChat channel,
  Iterable<Track> videos,
  MetadataMatch? match,
  Map<String, AnimeEditions> relations,
) {
  final base = match?.selected;
  final titles = <String, ChannelTitle>{
    ?base?.id: ?base,
    for (final result in relations.values)
      for (final title in result.related)
        if (title.id != base?.id) title.id: title,
  };
  final seasons = _seasonNumbers(titles, relations);
  final matchingNames = <String>{
    _name(channel.title),
    if (base != null) ...animeCatalogueAliases(base).map(_name),
  }..remove('');
  final editions = <String, VideoChannelEdition>{};
  final byVideo = <String, VideoChannelEdition>{};

  for (final video in videos) {
    final episode = parseAnimeEpisode(video.title);
    final cleaned = formatVideoTitle(video.title);
    final parts = episode?.title ?? animeTitleParts(cleaned);
    final name = _name(parts.name);
    final normalized = _name(
      parts.name
          .replaceFirst(_leadingFormat, '')
          .replaceFirst(_trailingFormat, ''),
    );
    final isKnownSeries =
        name.isEmpty ||
        matchingNames.contains(name) ||
        matchingNames.contains(normalized) ||
        (episode != null &&
            animeEpisodeQuery(episode, channel.title, match)?.selected != null);
    final explicitFormat = _fileFormat(cleaned);
    final season = parts.season;
    final cour = parts.cour;
    final number = episode?.number;
    final extraNumber = _extraNumber.firstMatch(
      explicitFormat == 'Movie' ? cleaned : parts.name,
    )?[2];

    bool numberFits(ChannelTitle title) =>
        number == null || title.episodes == null || number <= title.episodes!;
    bool nameMatches(ChannelTitle title) =>
        _exactName(name, title) || _exactName(normalized, title);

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
          : '$selectedFormat · ${parts.name}';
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
