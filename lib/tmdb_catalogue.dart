part of 'channel_metadata.dart';

const _tmdbHost = 'api.themoviedb.org';
const _tmdbProvider = 'TMDB';
final _tmdbTokenPattern = RegExp(
  r'^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$',
);
final _tmdbIdPattern = RegExp(r'^[1-9]\d{0,9}$');
final _tmdbImagePath = RegExp(r'^/[A-Za-z0-9_-]+\.(?:jpg|png|webp)$');
final _tmdbYear = RegExp(r'\s+((?:18|19|20|21)\d{2})$');
final _tvSeason = RegExp(r'\bseason \d+\b');

enum _TmdbMedia {
  movie('Film', 'primary_release_year'),
  tv('TV series', 'first_air_date_year');

  const _TmdbMedia(this.format, this.yearParameter);
  final String format, yearParameter;
}

class TmdbTokenRequired implements Exception {
  const TmdbTokenRequired();
}

class TmdbTokenRejected implements Exception {
  const TmdbTokenRejected();
}

bool isTmdbToken(String value) =>
    value.length <= 4096 && _tmdbTokenPattern.hasMatch(value);

String? _tmdbQuery(String value) {
  final url = Uri.tryParse(value.trim().toLowerCase());
  if (url == null ||
      !const {'themoviedb.org', 'www.themoviedb.org'}.contains(url.host) ||
      url.pathSegments.length < 2) {
    return null;
  }
  final type = url.pathSegments.first;
  final id = url.pathSegments[1].split('-').first;
  return (type == 'movie' || type == 'tv') && _tmdbIdPattern.hasMatch(id)
      ? 'tmdb:$type:$id'
      : null;
}

String metadataSearchText(String value) =>
    _tmdbQuery(value) != null || _imdbTitleId(value) != null
    ? value.trim()
    : cleanChannelTitle(value);

String _tvTitleQuery(String query) =>
    query.replaceAll(_tvSeason, '').trim().replaceAll(RegExp(r'\s+'), ' ');

extension _TmdbCatalogue on ChannelMetadataRepository {
  Future<({List<ChannelTitle> rows, bool complete})> _tmdbSearch(
    String query,
    MetadataKind kind,
  ) async {
    final types = kind == MetadataKind.movie
        ? const [_TmdbMedia.movie]
        : _TmdbMedia.values;
    if (query.startsWith('tmdb:')) {
      final [_, type, id] = query.split(':');
      final media = _TmdbMedia.values.byName(type);
      if (!types.contains(media)) {
        return (rows: <ChannelTitle>[], complete: true);
      }
      final details = await _tmdbDetails(media, id);
      return (rows: [?details], complete: true);
    }

    if (_imdbTitleIdPattern.hasMatch(query)) {
      final response = await _request(
        Uri.https(_tmdbHost, '/3/find/$query', {'external_source': 'imdb_id'}),
      );
      if (response is! Map) {
        throw const FormatException('Invalid TMDB lookup.');
      }
      return (
        rows: [
          for (final media in types)
            ..._tmdbRows(
              response[media == _TmdbMedia.movie
                      ? 'movie_results'
                      : 'tv_results'] ??
                  const [],
              media,
            ),
        ],
        complete: true,
      );
    }

    final rows = <ChannelTitle>[];
    var successes = 0;
    Object? failure;
    for (final media in types) {
      final term = media == _TmdbMedia.tv ? _tvTitleQuery(query) : query;
      if (term.isEmpty) continue;
      final year = _tmdbYear.firstMatch(term);
      try {
        final matches = await _tmdbNamed(
          media,
          year == null ? term : term.substring(0, year.start),
          year: year?[1],
        );
        // A title can end in a year, for example Blade Runner 2049.
        rows.addAll(
          matches.isEmpty && year != null
              ? await _tmdbNamed(media, term)
              : matches,
        );
        successes++;
      } on TmdbTokenRejected {
        rethrow;
      } catch (error) {
        failure = error;
      }
    }
    if (successes == 0 && failure != null) throw failure;
    return (rows: rows, complete: failure == null);
  }

  Future<List<ChannelTitle>> _tmdbNamed(
    _TmdbMedia media,
    String query, {
    String? year,
  }) async {
    final response = await _request(
      Uri.https(_tmdbHost, '/3/search/${media.name}', {
        'query': query,
        media.yearParameter: ?year,
        'include_adult': 'false',
      }),
    );
    return _tmdbRows(response is Map ? response['results'] : null, media);
  }

  List<ChannelTitle> _tmdbRows(Object? rows, _TmdbMedia media) {
    if (rows is! List) throw const FormatException('Invalid TMDB results.');
    return [for (final row in rows.take(20)) ?_tmdbTitle(row, media)];
  }

  Future<ChannelTitle?> _tmdbDetails(
    _TmdbMedia media,
    String id, {
    ChannelTitle? preview,
  }) async {
    if (!tmdbConfigured || !_tmdbIdPattern.hasMatch(id)) return null;
    final row = await _request(Uri.https(_tmdbHost, '/3/${media.name}/$id'));
    final title = _tmdbTitle(row, media, preview: preview);
    return title?.id == id ? title : null;
  }
}

ChannelTitle? _tmdbTitle(
  Object? row,
  _TmdbMedia media, {
  ChannelTitle? preview,
}) {
  if (row is! Map || row['adult'] == true) return null;
  final movie = media == _TmdbMedia.movie;
  final id = row['id'];
  String? text(String key) {
    final value = row[key];
    return value is String && value.trim().isNotEmpty ? value.trim() : null;
  }

  final name = text(movie ? 'title' : 'name');
  if (id is! int || !_tmdbIdPattern.hasMatch('$id') || name == null) {
    return null;
  }

  String? image(String key, String size) {
    final path = text(key);
    return path != null && _tmdbImagePath.hasMatch(path)
        ? 'https://image.tmdb.org/t/p/$size$path'
        : null;
  }

  final date = DateTime.tryParse(
    text(movie ? 'release_date' : 'first_air_date') ?? '',
  );
  final rating = row['vote_average'];
  final runtimes = row['episode_run_time'];
  final runtime = movie
      ? row['runtime']
      : runtimes is List
      ? runtimes.whereType<int>().where((minutes) => minutes > 0).firstOrNull
      : null;
  final original = text(movie ? 'original_title' : 'original_name');
  final overview = text('overview');
  final episodes = row['number_of_episodes'];
  final genres = row['genres'];
  final ids = row['genre_ids'];
  return ChannelTitle(
    id: '$id',
    provider: _tmdbProvider,
    title: name,
    aliases: {
      if (original != null && original != name) original,
      ...?preview?.aliases,
    }.toList(),
    description: overview == null
        ? preview?.description ?? ''
        : metadataPlainText(overview),
    cover: image('poster_path', 'w500') ?? preview?.cover,
    banner: image('backdrop_path', 'w780') ?? preview?.banner,
    genres: genres is List
        ? [
            for (final genre in genres)
              if (genre case {'name': final String name}) name,
          ]
        : ids is List
        ? [
            if (ids.contains(99)) 'Documentary',
            if (ids.contains(16)) 'Animation',
          ]
        : preview?.genres ?? [],
    year: date?.year ?? preview?.year,
    status: text('status') ?? preview?.status,
    rating:
        rating is num &&
            rating.isFinite &&
            rating > 0 &&
            rating <= 10 &&
            row['vote_count'] != 0
        ? rating.toDouble()
        : preview?.rating,
    episodes: !movie && episodes is int && episodes > 0
        ? episodes
        : preview?.episodes,
    minutes: runtime is int && runtime > 0 ? runtime : preview?.minutes,
    nativeTitle: original ?? preview?.nativeTitle,
    format: media.format,
    url: 'https://www.themoviedb.org/${media.name}/$id',
  );
}
