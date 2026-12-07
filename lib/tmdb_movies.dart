part of 'channel_metadata.dart';

const _tmdbHost = 'api.themoviedb.org';
const _tmdbProvider = 'TMDB';
final _tmdbTokenPattern = RegExp(
  r'^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$',
);
final _tmdbIdPattern = RegExp(r'^[1-9]\d{0,9}$');
final _tmdbImagePath = RegExp(r'^/[A-Za-z0-9_-]+\.(?:jpg|png|webp)$');
final _movieYear = RegExp(r'\s+((?:18|19|20|21)\d{2})$');

bool isTmdbToken(String value) =>
    value.length <= 4096 && _tmdbTokenPattern.hasMatch(value);

String? _tmdbMovieQuery(String value) {
  final query = value.trim().toLowerCase();
  final url = Uri.tryParse(query);
  if (url == null ||
      !const {'themoviedb.org', 'www.themoviedb.org'}.contains(url.host) ||
      url.pathSegments.length < 2 ||
      url.pathSegments.first != 'movie') {
    return null;
  }
  final id = url.pathSegments[1].split('-').first;
  return _tmdbIdPattern.hasMatch(id) ? 'tmdb:$id' : null;
}

extension _TmdbMovies on ChannelMetadataRepository {
  Future<List<ChannelTitle>> _tmdbMovies(String query) async {
    if (query.startsWith('tmdb:')) {
      final id = query.substring(5);
      final movie = _tmdbTitle(
        await _request(Uri.https(_tmdbHost, '/3/movie/$id')),
      );
      return movie?.id == id ? [movie!] : [];
    }

    final imdb = _imdbTitleIdPattern.hasMatch(query);
    final year = _movieYear.firstMatch(query);
    final uri = imdb
        ? Uri.https(_tmdbHost, '/3/find/$query', {'external_source': 'imdb_id'})
        : Uri.https(_tmdbHost, '/3/search/movie', {
            'query': year == null ? query : query.substring(0, year.start),
            'primary_release_year': ?year?[1],
            'include_adult': 'false',
          });
    final response = await _request(uri);
    final rows = response is Map
        ? response[imdb ? 'movie_results' : 'results']
        : null;
    if (rows is! List) throw const FormatException('Invalid TMDB results.');
    return [for (final row in rows.take(20)) ?_tmdbTitle(row)];
  }

  Future<ChannelTitle?> _tmdbMovieDetails(ChannelTitle preview) async {
    if (!tmdbConfigured || !_tmdbIdPattern.hasMatch(preview.id)) return null;
    final row = await _request(Uri.https(_tmdbHost, '/3/movie/${preview.id}'));
    final movie = _tmdbTitle(row, preview: preview);
    return movie?.id == preview.id ? movie : null;
  }
}

ChannelTitle? _tmdbTitle(Object? row, {ChannelTitle? preview}) {
  if (row is! Map || row['adult'] == true) return null;
  final id = row['id'];
  final name = row['title'];
  if (id is! int || id <= 0 || name is! String || name.trim().isEmpty) {
    return null;
  }
  String? text(String key) {
    final value = row[key];
    return value is String && value.trim().isNotEmpty ? value : null;
  }

  String? image(String key, String size) {
    final path = text(key);
    return path != null && _tmdbImagePath.hasMatch(path)
        ? 'https://image.tmdb.org/t/p/$size$path'
        : null;
  }

  final date = DateTime.tryParse(text('release_date') ?? '');
  final rating = row['vote_average'];
  final runtime = row['runtime'];
  final original = text('original_title');
  final genres = row['genres'];
  final ids = row['genre_ids'];
  return ChannelTitle(
    id: '$id',
    provider: _tmdbProvider,
    title: name.trim(),
    aliases: [if (original != null && original != name) original],
    description: text('overview') ?? preview?.description ?? '',
    cover: image('poster_path', 'w500') ?? preview?.cover,
    banner: image('backdrop_path', 'w780') ?? preview?.banner,
    genres: genres is List
        ? [
            for (final genre in genres)
              if (genre is Map && genre['name'] is String)
                genre['name'] as String,
          ]
        : ids is List
        ? [
            if (ids.contains(99)) 'Documentary',
            if (ids.contains(16)) 'Animation',
          ]
        : preview?.genres ?? [],
    year: date?.year ?? preview?.year,
    status: text('status'),
    rating:
        rating is num &&
            rating.isFinite &&
            rating > 0 &&
            rating <= 10 &&
            row['vote_count'] != 0
        ? rating.toDouble()
        : preview?.rating,
    minutes: runtime is int && runtime > 0 ? runtime : null,
    nativeTitle: original,
    format: 'Film',
    url: 'https://www.themoviedb.org/movie/$id',
  );
}
