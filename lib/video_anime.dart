import 'channel_metadata.dart';
import 'video_episode_title.dart';

typedef AnimeEpisodeQuery = ({
  String name,
  int? season,
  int? cour,
  bool special,
  ChannelTitle? selected,
  bool manualEdition,
});
typedef AnimeEpisodeEdition = ({String name, int? season, String? cover});

String _family(String name) => cleanChannelTitle(animeTitleParts(name).name);

Iterable<String> _names(ChannelTitle title) sync* {
  yield title.title;
  yield* title.aliases;
  final verified = _verifiedFirstTvSeasons[title.id];
  if (title.provider == 'AniList' && verified != null) {
    yield verified.romaji;
  }
}

bool _sameFamily(
  String query,
  ChannelTitle title, {
  bool allowShortName = false,
}) {
  final family = _family(query);
  if (family.isEmpty) return false;
  return _names(title).any((name) {
    final candidate = _family(name);
    return family == candidate ||
        allowShortName &&
            family.length >= 7 &&
            family.contains(' ') &&
            candidate.startsWith('$family ');
  });
}

bool _regular(ChannelTitle title) =>
    const ['TV', 'TV_SHORT', 'ONA'].contains(title.format);

bool _special(ChannelTitle title) =>
    const ['OVA', 'OAD', 'SPECIAL', 'TV_SPECIAL'].contains(title.format);

// Older AniList matches can be missing the romaji alias. A one-word filename
// alias needs a verified edition, an explicit season, and an episode in range.
const _verifiedFirstTvSeasons = {
  '20966': (
    romaji: 'Yamada-kun to 7-nin no Majo',
    shortName: null,
    episodes: 12,
  ),
  '20458': (
    romaji: 'Mahouka Koukou no Rettousei',
    shortName: 'mahouka',
    episodes: 26,
  ),
};

AnimeTitleParts _edition(ChannelTitle title) {
  final canonical = animeTitleParts(title.title);
  final aliases = title.aliases.map(animeTitleParts);
  final seasons = aliases.map((part) => part.season).whereType<int>().toSet();
  final cours = aliases.map((part) => part.cour).whereType<int>().toSet();
  return (
    name: canonical.name,
    season: canonical.season ?? (seasons.length == 1 ? seasons.single : null),
    cour: canonical.cour ?? (cours.length == 1 ? cours.single : null),
  );
}

AnimeTitleParts animeCatalogueParts(ChannelTitle title) {
  final parts = _edition(title);
  final knownFirst =
      title.provider == 'AniList' &&
      _regular(title) &&
      _verifiedFirstTvSeasons.containsKey(title.id);
  return (
    name: parts.name,
    season: parts.season ?? (knownFirst ? 1 : null),
    cour: parts.cour,
  );
}

Iterable<String> animeCatalogueAliases(ChannelTitle title) sync* {
  yield* _names(title);
  if (title.nativeTitle case final native?) yield native;
  final shortName = _verifiedFirstTvSeasons[title.id]?.shortName;
  if (shortName case final alias? when title.provider == 'AniList') {
    yield alias;
  }
}

String _matchingName(ChannelTitle title, String name) {
  final family = _family(name);
  if (family.isNotEmpty) {
    for (final alias in _names(title)) {
      if (_family(alias) == family) return animeTitleParts(alias).name;
    }
  }
  return _edition(title).name;
}

/// Channel assignments can supply context for an abbreviated filename. A
/// filename that names a different series must be resolved independently.
AnimeEpisodeQuery? animeEpisodeQuery(
  AnimeEpisodeNumber episode,
  String? channel,
  MetadataMatch? match,
) {
  final selected = match?.selected;
  final filename = episode.title;
  final channelName = animeChannelName(channel);
  final channelEdition = channelName == null
      ? null
      : animeTitleParts(channelName);
  final verified = selected?.provider == 'AniList'
      ? _verifiedFirstTvSeasons[selected!.id]
      : null;
  final hasVerifiedShortName = _family(filename.name) == verified?.shortName;
  final sameChannel =
      selected?.provider == 'AniList' &&
      (filename.name.isEmpty ||
          (hasVerifiedShortName
              ? _regular(selected!) &&
                    filename.season == 1 &&
                    filename.cour == null &&
                    !episode.special &&
                    episode.number > 0 &&
                    episode.number <= verified!.episodes &&
                    episode.number <= (selected.episodes ?? verified.episodes)
              : _sameFamily(filename.name, selected!, allowShortName: true)));
  final query = sameChannel
      ? _matchingName(
          selected!,
          hasVerifiedShortName
              ? selected.title
              : _sameFamily(filename.name, selected)
              ? filename.name
              : channelEdition?.name ?? filename.name,
        )
      : filename.name.isNotEmpty
      ? filename.name
      : channelEdition?.name;
  if (query == null || query.isEmpty) return null;
  final channelAgrees =
      sameChannel ||
      filename.name.isEmpty ||
      channelEdition != null &&
          _family(channelEdition.name) == _family(filename.name);
  final channelSeason = channelAgrees ? channelEdition?.season : null;
  final season = filename.season ?? channelSeason;
  final cour =
      filename.cour ??
      (channelAgrees && (channelSeason == null || season == channelSeason)
          ? channelEdition?.cour
          : null);
  return (
    name: query,
    season: season,
    cour: cour,
    special:
        episode.special || season == 0 || (sameChannel && _special(selected!)),
    selected: sameChannel ? selected : null,
    manualEdition:
        sameChannel &&
        match!.manual &&
        (filename.season == null || filename.season == channelSeason) &&
        (filename.cour == null || filename.cour == channelEdition?.cour),
  );
}

/// Reuse the exact AniList entry already identified for this channel.
/// A different requested season or cour still needs a separate match.
AnimeEpisodeEdition? identifiedChannelEdition(AnimeEpisodeQuery query) {
  final selected = query.selected;
  if (selected == null ||
      !_regular(selected) ||
      query.special ||
      query.cour != null) {
    return null;
  }
  final season =
      _edition(selected).season ??
      (_verifiedFirstTvSeasons.containsKey(selected.id) ? 1 : null);
  if (query.season != null && query.season != season) return null;
  if (query.season != null &&
      !_verifiedFirstTvSeasons.containsKey(selected.id)) {
    return null;
  }
  return (
    name: _matchingName(selected, query.name),
    season: season,
    cover: selected.cover,
  );
}

bool confirmsTaggedAnimeEpisode(
  AnimeEpisodeNumber episode,
  AnimeEpisodeQuery? query,
) {
  final count = query?.selected?.episodes;
  return count != null &&
      episode.title.name.isNotEmpty &&
      episode.number > 0 &&
      episode.number <= count &&
      identifiedChannelEdition(query!)?.season != null;
}

Future<AnimeEpisodeEdition?> resolveAnimeEpisodeEdition(
  ChannelMetadataRepository repository,
  AnimeEpisodeQuery query,
) async {
  final preferred = query.selected;
  final channelEdition = identifiedChannelEdition(query);
  if (preferred != null &&
      channelEdition?.season == 1 &&
      _verifiedFirstTvSeasons.containsKey(preferred.id)) {
    return channelEdition;
  }
  // Using a manually chosen entry with an explicit channel label is safe
  // even when the catalogue calls that season by a subtitle.
  if (query.manualEdition && preferred != null) {
    final edition = _edition(preferred);
    if ((edition.season == null ||
            query.season == null ||
            edition.season == query.season) &&
        (edition.cour == null ||
            query.cour == null ||
            edition.cour == query.cour) &&
        query.season != null &&
        (query.special ? _special(preferred) : _regular(preferred))) {
      return (
        name: _matchingName(preferred, query.name),
        season: query.season,
        cover: preferred.cover,
      );
    }
  }

  bool eligible(ChannelTitle title) =>
      title.provider == 'AniList' &&
      (query.special ? _special(title) : _regular(title));
  final related = preferred == null
      ? null
      : await repository.animeEditions(preferred);
  final candidates = <String, ChannelTitle>{
    if (preferred != null && eligible(preferred)) preferred.id: preferred,
    for (final item in related?.related ?? const <ChannelTitle>[])
      if (eligible(item) && _sameFamily(query.name, item)) item.id: item,
  };

  Future<int?> seasonFor(ChannelTitle title) async {
    final edition = _edition(title);
    if (edition.season != null) return edition.season;
    if (!_regular(title) ||
        edition.cour != null && edition.cour != 1 ||
        query.season != null && query.season != 1) {
      return null;
    }
    // AniList's release season and the ordinal of a sequel are unrelated to
    // conventional season numbering. Only a confirmed initial entry gets S01.
    final editions = title.id == preferred?.id
        ? related
        : await repository.animeEditions(title);
    return editions?.hasPrequel == false ? 1 : null;
  }

  Future<AnimeEpisodeEdition?> choose() async {
    final matches = <AnimeEpisodeEdition>[];
    for (final title in candidates.values) {
      final edition = _edition(title);
      if (query.cour != null && (edition.cour ?? 1) != query.cour) continue;
      final exactName = _names(
        title,
      ).any((name) => cleanChannelTitle(name) == cleanChannelTitle(query.name));
      final displayName = _matchingName(title, query.name);
      if (query.special) {
        if ((query.season == null ||
                query.season == 0 ||
                edition.season == query.season) &&
            (title.id == preferred?.id || exactName)) {
          matches.add((
            name: displayName,
            season: query.season,
            cover: title.cover,
          ));
        }
        continue;
      }
      if (query.season == null &&
          query.cour == null &&
          (preferred == null ? !exactName : title.id != preferred.id)) {
        continue;
      }
      final season = await seasonFor(title);
      if (query.season != null && season != query.season) continue;
      if (season == null) {
        // A confirmed catalogue edition can have its own art even when no
        // conventional season number is available (for example, a split cour).
        final catalogue = title.id == preferred?.id
            ? related
            : await repository.animeEditions(title);
        if (catalogue == null ||
            !catalogue.hasPrequel && edition.cour == null) {
          continue;
        }
      }
      matches.add((name: displayName, season: season, cover: title.cover));
    }
    return matches.length == 1 ? matches.single : null;
  }

  final known = await choose();
  if (known != null || channelEdition != null) return known ?? channelEdition;
  // Without a season, a confirmed sequel can still identify the canonical
  // anime name, while its conventional numbering and poster stay unresolved.
  if (query.season == null && query.cour == null && preferred != null) {
    return (
      name: _matchingName(preferred, query.name),
      season: null,
      cover: null,
    );
  }
  final term = [
    query.name,
    if (query.season case final season? when season > 1) 'Season $season',
    if (query.cour case final cour?) 'Part $cour',
  ].join(' ');
  try {
    final matches = await repository.search(term, kind: MetadataKind.anime);
    for (final item in matches) {
      if (eligible(item) && _sameFamily(query.name, item)) {
        candidates[item.id] = item;
      }
    }
  } on Exception {
    // A catalogue outage can leave a filename label or an already known name.
  }
  return await choose() ??
      (preferred == null
          ? null
          : (
              name: _matchingName(preferred, query.name),
              season: null,
              cover: null,
            ));
}
