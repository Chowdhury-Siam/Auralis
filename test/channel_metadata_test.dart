import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:auralis/channel_metadata.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

const first = ChannelTitle(
  id: '1',
  provider: 'AniList',
  title: 'Attack on Titan',
  aliases: ['Shingeki no Kyojin'],
  year: 2013,
);
const third = ChannelTitle(
  id: '3',
  provider: 'AniList',
  title: 'Attack on Titan Season 3',
  aliases: ['Shingeki no Kyojin 3'],
  year: 2018,
);

Map<String, Object?> anime(String title, {int id = 1}) => {
  'id': id,
  'title': {'english': title, 'romaji': title, 'native': null},
  'description': 'A <b>story</b> &amp; a journey.',
  'genres': ['Drama'],
  'seasonYear': 2020,
  'averageScore': 85,
  'episodes': 12,
  'duration': 24,
  'status': 'FINISHED',
  'format': 'TV',
  'studios': {
    'nodes': [
      {'name': 'Studio'},
    ],
  },
};
Object animeResponse(List<Object?> rows) => {
  'data': {
    'Page': {'media': rows},
  },
};

const show = {
  'id': 'tt0903747',
  'type': 'series',
  'name': 'Breaking Bad',
  'releaseInfo': '2008–2013',
  'poster': 'https://example.test/poster.jpg',
};
const film = {
  'imdb_id': 'tt0816692',
  'type': 'movie',
  'name': 'Interstellar',
  'releaseInfo': '2014',
};

void main() {
  test(
    'release tags, abbreviations, seasons and non-Latin names stay meaningful',
    () {
      expect(
        cleanChannelTitle('[1080p] AOT S03 Dual Audio @some_channel'),
        'attack on titan season 3',
      );
      expect(
        cleanChannelTitle('JJK 2nd Season x265'),
        'jujutsu kaisen season 2',
      );
      expect(cleanChannelTitle('炎炎ノ消防隊 S03'), '炎炎ノ消防隊 season 3');
      expect(cleanChannelTitle('Overlord III'), 'overlord 3');
      expect(
        ChannelTitleMatcher.confident(
          'AOT S03 1080p',
          ChannelTitleMatcher.ranked('AOT S03 1080p', [first, third]),
        ),
        third,
      );
      expect(
        ChannelTitleMatcher.confident('Shingeki no Kyojin', [first]),
        first,
      );
      expect(
        ChannelTitleMatcher.confident('Attack on Titan S02', [first, third]),
        isNull,
      );
      expect(ChannelTitleMatcher.confident('Attack on Titan', [third]), isNull);
      expect(ChannelTitleMatcher.confident('AOT S01', [first]), first);
    },
  );

  test('catalogue rank retains equal-score order and last duplicate provider entry', () {
    const replacement = ChannelTitle(
      id: '1',
      provider: 'AniList',
      title: 'Shingeki no Kyojin',
    );
    const sameScore = ChannelTitle(
      id: '5',
      provider: 'AniList',
      title: 'Shingeki no Kyojin',
    );
    final rows = ChannelTitleMatcher.ranked('Shingeki no Kyojin', [
      first,
      third,
      sameScore,
      replacement,
    ]);
    expect(rows, [replacement, sameScore, third]);
    expect(ChannelTitleMatcher.confident('Shingeki no Kyojin', rows), isNull);
  });

  test(
    'ambiguity and conflicting years never select the first result blindly',
    () {
      const original = ChannelTitle(
        id: '1',
        provider: 'Cinemeta',
        title: 'Dune',
        year: 1984,
      );
      const remake = ChannelTitle(
        id: '2',
        provider: 'Cinemeta',
        title: 'Dune',
        year: 2021,
      );
      expect(
        ChannelTitleMatcher.confident(
          'Dune',
          ChannelTitleMatcher.ranked('Dune', [original, remake]),
        ),
        isNull,
      );
      expect(
        ChannelTitleMatcher.confident(
          'Dune 2021',
          ChannelTitleMatcher.ranked('Dune 2021', [original, remake]),
        ),
        remake,
      );
      expect(ChannelTitleMatcher.confident('random channel', [first]), isNull);
      expect(
        metadataPlainText('<p>A &amp; B<br>Hi &#39;there&#39;</p>'),
        "A & B\nHi 'there'",
      );
    },
  );

  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('auralis-metadata-');
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });

  test('AniList is first, in-flight requests coalesce, and restart uses saved metadata', () async {
    var calls = 0;
    final repository = ChannelMetadataRepository(
      root,
      fetch: (uri, body) async {
        calls++;
        expect(uri.host, 'graphql.anilist.co');
        expect(body!['variables'], {'search': 'example'});
        return animeResponse([anime('Example')]);
      },
    );
    addTearDown(repository.close);
    final matches = await Future.wait([
      repository.identify(-1, 'Example'),
      repository.identify(-1, 'Example'),
    ]);
    expect(calls, 1);
    expect(matches.first.selected?.title, 'Example');
    expect(matches.first.selected?.description, 'A story & a journey.');
    expect(matches.first.selected?.episodes, 12);
    final restarted = ChannelMetadataRepository(
      root,
      fetch: (_, _) async => throw StateError('offline'),
    );
    addTearDown(restarted.close);
    expect(
      (await restarted.identify(-1, 'Example')).selected?.title,
      'Example',
    );
    expect((await repository.search('Example')).single.title, 'Example');
    expect(calls, 1);
  });

  test(
    'Cinemeta supplies TV and film results with details after selection',
    () async {
      final requests = <Uri>[];
      final repository = ChannelMetadataRepository(
        root,
        fetch: (uri, _) async {
          requests.add(uri);
          if (uri.host == 'graphql.anilist.co') {
            throw const HttpException('offline');
          }
          if (uri.path == '/meta/series/tt0903747.json') {
            return {
              'meta': {
                ...show,
                'description': '<p>Series overview</p>',
                'background': 'https://example.test/banner.jpg',
                'imdbRating': '9.5',
                'runtime': '49 min',
                'genres': ['Drama'],
                'videos': [
                  {'season': 0, 'episode': 1},
                  {'season': 1, 'episode': 1},
                  {'season': 1, 'episode': 2},
                  {'season': 1, 'episode': 2},
                  {'season': 2, 'episode': 1},
                ],
              },
            };
          }
          if (uri.path == '/meta/movie/tt0816692.json') {
            throw const HttpException('details unavailable');
          }
          return {
            'metas': uri.pathSegments[1] == 'series'
                ? [
                    show,
                    {'name': 'Incomplete'},
                  ]
                : [film],
          };
        },
      );
      addTearDown(repository.close);

      final selected = (await repository.identify(-2, 'Breaking Bad')).selected;
      expect(selected?.provider, 'Cinemeta');
      expect(selected?.format, 'TV series');
      expect(selected?.description, 'Series overview');
      expect(selected?.cover, 'https://example.test/poster.jpg');
      expect(selected?.banner, 'https://example.test/banner.jpg');
      expect(selected?.episodes, 3);
      expect(selected?.minutes, 49);
      expect(selected?.rating, 9.5);
      expect(selected?.year, 2008);
      expect(selected?.url, 'https://www.imdb.com/title/tt0903747/');
      expect(requests.first.host, 'graphql.anilist.co');
      expect(requests.skip(1).map((uri) => uri.host).toSet(), {
        'v3-cinemeta.strem.io',
      });

      final rows = await repository.search(
        'Interstellar',
        kind: MetadataKind.tvAndFilm,
      );
      expect(rows.map((row) => row.title), ['Interstellar', 'Breaking Bad']);
      expect(rows.first.year, 2014);
      expect(rows.first.format, 'Film');
      await repository.select(-3, 'Interstellar', rows.first);
      expect((await repository.identifySaved(-3)).selected?.id, 'tt0816692');
      expect((await repository.identifySaved(-3)).manual, isTrue);
    },
  );

  test('IMDb links and IDs share an exact Cinemeta search', () async {
    final paths = <String>[];
    final repository = ChannelMetadataRepository(
      root,
      fetch: (uri, _) async {
        expect(uri.host, 'v3-cinemeta.strem.io');
        paths.add(uri.path);
        return {
          'metas': uri.pathSegments[1] == 'series' ? [show] : [film],
        };
      },
    );
    addTearDown(repository.close);
    final rows = await repository.search(
      'https://www.imdb.com/title/tt0816692/?ref_=example',
    );
    expect(rows.single.id, 'tt0816692');
    expect(paths, [
      '/catalog/series/top/search=tt0816692.json',
      '/catalog/movie/top/search=tt0816692.json',
    ]);
    expect((await repository.search('TT0816692')).single.id, rows.single.id);
    expect(paths, hasLength(2));
    final match = await repository.identify(-8, 'tt0816692');
    expect(match.selected?.id, rows.single.id);
    expect((await repository.identifySaved(-8)).selected?.id, rows.single.id);
  });

  test(
    'legacy automatic matches refresh while user selections remain saved',
    () async {
      const old = ChannelTitle(
        id: '20',
        provider: 'TVmaze',
        title: 'Breaking Bad',
        year: 2008,
      );
      final now = DateTime(2026, 1, 1);
      final oldQuery = sha256.convert(utf8.encode('any:breaking bad'));
      await File('${root.path}/search-$oldQuery.json').writeAsString(
        jsonEncode({
          'at': now.toIso8601String(),
          'rows': [old.toJson()],
        }),
      );
      for (final manual in [true, false]) {
        await File('${root.path}/channel-${manual ? -6 : -7}.json')
            .writeAsString(
              jsonEncode({
                'name': old.title,
                'at': now.toIso8601String(),
                'manual': manual,
                'selected': old.toJson(),
              }),
            );
      }
      final requests = <Uri>[];
      final repository = ChannelMetadataRepository(
        root,
        now: () => now,
        fetch: (uri, _) async {
          requests.add(uri);
          if (uri.host == 'graphql.anilist.co') return animeResponse([]);
          if (uri.path.startsWith('/meta/')) return {'meta': show};
          return {
            'metas': uri.pathSegments[1] == 'series' ? [show] : [],
          };
        },
      );
      addTearDown(repository.close);
      final pinned = await repository.identify(-6, old.title);
      expect(pinned.selected?.key, old.key);
      expect(pinned.manual, isTrue);
      expect(requests, isEmpty);
      final refreshed = await repository.identify(-7, old.title);
      expect(refreshed.selected?.key, 'Cinemeta:tt0903747');
      expect(refreshed.manual, isFalse);
      expect(requests.any((uri) => uri.host == 'api.tvmaze.com'), isFalse);
    },
  );

  test(
    'manual selection wins a late automatic response and survives renaming',
    () async {
      final pending = Completer<Object?>();
      final repository = ChannelMetadataRepository(
        root,
        fetch: (_, _) => pending.future,
      );
      addTearDown(repository.close);
      final auto = repository.identify(-3, 'Example');
      // Ensure the lookup has started, then pin another title.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await repository.select(-3, 'Example', third);
      pending.complete(animeResponse([anime('Example')]));
      expect((await auto).selected?.id, third.id);
      expect(
        (await repository.identify(-3, 'Renamed channel')).selected?.id,
        third.id,
      );
      expect((await repository.identify(-3, 'Renamed channel')).manual, isTrue);
    },
  );

  test(
    'a failed lookup does not poison the cache or replace saved information',
    () async {
      var offline = false;
      var date = DateTime(2026, 1, 1);
      final repository = ChannelMetadataRepository(
        root,
        now: () => date,
        fetch: (uri, _) async {
          if (offline) throw const HttpException('offline');
          if (uri.host == 'graphql.anilist.co') {
            return animeResponse([anime('Example')]);
          }
          return [];
        },
      );
      addTearDown(repository.close);
      expect((await repository.identify(-4, 'Example')).selected, isNotNull);
      date = date.add(const Duration(days: 8));
      offline = true;
      expect(
        (await repository.identify(-4, 'Example')).selected?.title,
        'Example',
      );
      expect(
        (await repository.identify(-4, 'Different channel name')).selected,
        isNull,
      );
      final unknown = await repository.identify(-5, 'New title');
      expect(unknown.failed, isTrue);
      offline = false;
      expect(
        (await repository.identify(-5, 'Example')).selected?.title,
        'Example',
      );
    },
  );

  test(
    'existing artwork is served from disk without an HTTP request',
    () async {
      const url = 'https://example.com/poster.jpg';
      final hash = sha256.convert(utf8.encode(url));
      final file = File('${root.path}/images/$hash.img');
      await file.parent.create(recursive: true);
      await file.writeAsBytes([1, 2, 3]);
      final repository = ChannelMetadataRepository(root);
      addTearDown(repository.close);
      expect((await repository.image(url))?.path, file.path);
    },
  );
}
