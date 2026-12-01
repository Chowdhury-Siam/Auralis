import 'dart:convert';
import 'dart:io';

import 'package:auralis/channel_metadata.dart';
import 'package:auralis/video_anime.dart';
import 'package:auralis/video_episode_title.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

const yamada = ChannelTitle(
  id: '1',
  provider: 'AniList',
  title: 'Yamada-kun and the Seven Witches',
  aliases: ['Yamada-kun to 7-nin no Majo'],
  format: 'TV',
  cover: 'https://example.test/yamada.webp',
);
const first = ChannelTitle(
  id: '2',
  provider: 'AniList',
  title: 'Example Show',
  format: 'TV',
  cover: 'https://example.test/first.webp',
);
const second = ChannelTitle(
  id: '3',
  provider: 'AniList',
  title: 'Example Show 2nd Season',
  format: 'TV',
  cover: 'https://example.test/second.webp',
);
const courTwo = ChannelTitle(
  id: '4',
  provider: 'AniList',
  title: 'Example Show Season 2 Part 2',
  format: 'TV',
  cover: 'https://example.test/cour.webp',
);
const sequel = ChannelTitle(
  id: '5',
  provider: 'AniList',
  title: 'Example Show: Another Story',
  format: 'TV',
  cover: 'https://example.test/sequel.webp',
);
const ova = ChannelTitle(
  id: '6',
  provider: 'AniList',
  title: 'Example Show OVA',
  format: 'OVA',
  cover: 'https://example.test/ova.webp',
);

class _Catalogue extends ChannelMetadataRepository {
  _Catalogue({this.related = const [], this.results = const []})
    : super(Directory('unused'));

  final List<ChannelTitle> related, results;

  @override
  Future<AnimeEditions?> animeEditions(ChannelTitle title) async =>
      AnimeEditions(
        hasPrequel: title == sequel || title == second,
        related: related,
      );

  @override
  Future<List<ChannelTitle>> search(
    String name, {
    MetadataKind kind = MetadataKind.any,
  }) async => results;
}

AnimeEpisodeQuery plan(
  String filename,
  String channel,
  ChannelTitle selected, {
  bool manual = false,
}) => animeEpisodeQuery(
  parseAnimeEpisode(filename)!,
  channel,
  MetadataMatch(selected: selected, manual: manual),
)!;

void main() {
  test('extracts exact episode numbers from the requested filename formats', () {
    const examples = {
      'Plastic Memories - 12.mkv': (null, 12),
      'Plastic Memories - 12 - Memories.mkv': (null, 12),
      '[DB]Yamada-kun to 7-nin no Majo_-_01_(Dual Audio_10bit_BD1080p_x265).mkv':
          (null, 1),
      'S03E01-Double Seven (1) [AC52A009].mkv': (3, 1),
      '[SubsPlease] Sousou no Frieren - 05 (1080p).mkv': (null, 5),
      'S1E9.mp4': (1, 9),
      'S02E12.mkv': (2, 12),
      'Yamada Kun 01[T4TSA cc].mkv': (null, 1),
      'Yamada Kun 10[T4TSA cc].mkv': (null, 10),
      'Yamada Kun 01[T4TSA.cc].mkv': (null, 1),
      'Yamada Kun 10[T4TSA.cc].mkv': (null, 10),
      'Yamada Kun 09［T4TSA cc\u200b］.mkv': (null, 9),
      'Episode 12': (null, 12),
      'Ep12': (null, 12),
      '12': (null, 12),
    };
    for (final example in examples.entries) {
      final parsed = parseAnimeEpisode(example.key);
      expect(
        (parsed?.title.season, parsed?.number),
        example.value,
        reason: example.key,
      );
    }
    expect(animeEpisodeLabel('Example Show', 1, 9), 'Example Show - S01E09');
    expect(parseAnimeEpisode('Example - S01E02-E03'), isNull);
    expect(parseAnimeEpisode('Example - 02-03'), isNull);
    expect(parseAnimeEpisode('Blade Runner - 2049'), isNull);
    expect(parseAnimeEpisode('Mob Psycho 100'), isNull);
    expect(formatVideoTitle('Yamada Kun 09［T4TSA cc\u200b］'), 'Yamada Kun 09');
    expect(formatVideoTitle('Yamada Kun 01[T4TSA.cc].mkv'), 'Yamada Kun 01');
  });

  test('verified first season expands abbreviated names and preserves matched aliases', () async {
    final catalogue = _Catalogue();
    addTearDown(catalogue.close);
    final edition = await resolveAnimeEpisodeEdition(
      catalogue,
      plan('Yamada Kun 01[T4TSA cc]', 'Yamada-kun to 7-nin no Majo', yamada),
    );
    expect(edition, (
      name: 'Yamada-kun to 7-nin no Majo',
      season: 1,
      cover: yamada.cover,
    ));
    final romaji = await resolveAnimeEpisodeEdition(
      catalogue,
      plan('[DB]Yamada-kun to 7-nin no Majo - 01', yamada.title, yamada),
    );
    expect(romaji, edition);
  });

  test(
    'the saved Yamada TV entry identifies episodes 01 through 12 offline',
    () async {
      const name = 'Yamada-kun to 7-nin no Majo';
      const selected = ChannelTitle(
        id: '20966',
        provider: 'AniList',
        title: 'Yamada and the Seven Witches',
        aliases: [name],
        format: 'TV',
        episodes: 12,
        cover: 'https://example.test/yamada.webp',
      );
      var lookups = 0;
      final repository = ChannelMetadataRepository(
        Directory('unused'),
        fetch: (_, _) async {
          lookups++;
          throw const SocketException('Offline');
        },
      );
      addTearDown(repository.close);
      for (var episode = 1; episode <= 12; episode++) {
        final padded = episode.toString().padLeft(2, '0');
        final query = plan('Yamada Kun $padded[T4TSA.cc].mkv', name, selected);
        expect(identifiedChannelEdition(query), (
          name: name,
          season: 1,
          cover: selected.cover,
        ));
        expect(
          await resolveAnimeEpisodeEdition(repository, query),
          identifiedChannelEdition(query),
        );
        expect(animeEpisodeLabel(name, 1, episode), '$name - S01E$padded');
      }
      expect(lookups, 0);
      expect(identifiedChannelEdition(plan('S02E10', name, selected)), isNull);
      expect(identifiedChannelEdition(plan('S00E01', name, selected)), isNull);

      bool confirmed(String filename, MetadataMatch? match) {
        final episode = parseAnimeEpisode(filename, unrecognizedUploader: true);
        if (episode == null) return false;
        final query = animeEpisodeQuery(episode, name, match);
        return confirmsTaggedAnimeEpisode(episode, query);
      }

      const match = MetadataMatch(selected: selected);
      const ambiguousTag = 'Yamada Kun 10[T4TSA c\u0441].mkv';
      expect(parseAnimeEpisode(ambiguousTag), isNull);
      expect(confirmed(ambiguousTag, match), isTrue);
      expect(confirmed('Yamada Kun 09〔T4TSA CC〕.mkv', match), isTrue);
      expect(confirmed(ambiguousTag, null), isFalse);
      expect(confirmed('Yamada Kun 13[T4TSA c\u0441].mkv', match), isFalse);
      expect(confirmed('Different Show 10[T4TSA c\u0441].mkv', match), isFalse);
      expect(confirmed('Yamada Kun 09[OVA].mkv', match), isFalse);
      expect(confirmed('Yamada Kun 09[10v2].mkv', match), isFalse);
      expect(confirmed('Yamada Kun 09[Season_2].mkv', match), isFalse);
      expect(confirmed('Yamada Kun S02E09[T4TSA c\u0441].mkv', match), isFalse);
    },
  );

  test('a cached channel supplies artwork without inventing a season', () {
    final query = plan('Ep10', 'Example Show', first);
    expect(identifiedChannelEdition(query), (
      name: 'Example Show',
      season: null,
      cover: first.cover,
    ));
    expect(
      identifiedChannelEdition(plan('S02E10', 'Example Show', first)),
      isNull,
    );
  });

  test(
    'Mahouka abbreviation is verified only for the 26-episode first season',
    () async {
      const name = 'The Irregular at Magic High School';
      const selected = ChannelTitle(
        id: '20458',
        provider: 'AniList',
        title: name,
        aliases: ['Mahouka'],
        format: 'TV',
        episodes: 26,
        cover: 'https://example.test/mahouka.webp',
      );
      final repository = ChannelMetadataRepository(
        Directory('unused'),
        fetch: (_, _) async => fail('A saved first-season match works offline'),
      );
      addTearDown(repository.close);
      for (var number = 1; number <= 26; number++) {
        final filename =
            '[Judas] Mahouka S1 - ${number.toString().padLeft(2, '0')}.mkv';
        expect(parseAnimeEpisode(filename)?.number, number);
        final query = plan(filename, name, selected);
        final edition = (name: name, season: 1, cover: selected.cover);
        expect(identifiedChannelEdition(query), edition);
        expect(await resolveAnimeEpisodeEdition(repository, query), edition);
      }
      for (final filename in [
        'Mahouka S2 - 01',
        'Mahouka S1 - 27',
        'Mahouka S1 Cour 2 - 01',
        'Mahouka OVA S1 - 01',
      ]) {
        expect(
          identifiedChannelEdition(plan(filename, name, selected)),
          isNull,
        );
      }
      expect(
        identifiedChannelEdition(plan('Mahouka S1 - 01', first.title, first)),
        isNull,
      );
    },
  );

  test(
    'matches numbered seasons and leaves unsupported seasons without artwork',
    () async {
      final catalogue = _Catalogue(related: [second, sequel, ova]);
      addTearDown(catalogue.close);
      final resolved = await resolveAnimeEpisodeEdition(
        catalogue,
        plan('S02E12.mkv', 'Example Show', first),
      );
      expect(resolved, (name: 'Example Show', season: 2, cover: second.cover));
      final missing = await resolveAnimeEpisodeEdition(
        catalogue,
        plan('S03E01-Double Seven (1)', 'Example Show', first),
      );
      expect(missing?.cover, isNull);
      final fromChannel = await resolveAnimeEpisodeEdition(
        catalogue,
        plan('Ep12', 'Example Show Season 2', first),
      );
      expect(fromChannel?.cover, second.cover);
    },
  );

  test('split cours need a matching part, and sequels do not supply a season ordinal', () async {
    final catalogue = _Catalogue(related: [second, courTwo]);
    addTearDown(catalogue.close);
    final ambiguous = await resolveAnimeEpisodeEdition(
      catalogue,
      plan('S02E09', 'Example Show', first),
    );
    expect(ambiguous?.cover, isNull);
    final exact = await resolveAnimeEpisodeEdition(
      catalogue,
      plan('S02E09', 'Example Show Season 2 Cour 2', first),
    );
    expect(exact, (name: 'Example Show', season: 2, cover: courTwo.cover));
    final noOrdinal = await resolveAnimeEpisodeEdition(
      catalogue,
      plan('01', 'Example Show: Another Story', sequel),
    );
    expect(noOrdinal?.season, isNull);
    expect(noOrdinal?.cover, sequel.cover);
    final manual = await resolveAnimeEpisodeEdition(
      catalogue,
      plan('01', 'Example Show Season 4', sequel, manual: true),
    );
    expect(manual?.season, 4);
    expect(manual?.cover, sequel.cover);
  });

  test(
    'unrelated names and specials cannot inherit a regular season poster',
    () async {
      final catalogue = _Catalogue(related: [ova], results: [first, second]);
      addTearDown(catalogue.close);
      final mismatch = plan('Other Show - 01', 'Example Show', first);
      expect(mismatch.selected, isNull);
      expect(await resolveAnimeEpisodeEdition(catalogue, mismatch), isNull);
      final unknownSpecial = await resolveAnimeEpisodeEdition(
        catalogue,
        plan('S00E01', 'Example Show', first),
      );
      expect(unknownSpecial?.cover, isNull);
      final identifiedOva = await resolveAnimeEpisodeEdition(
        catalogue,
        plan('S00E01', 'Example Show OVA', ova),
      );
      expect(identifiedOva?.cover, ova.cover);
      expect(identifiedOva?.season, 0);
    },
  );

  test('coalesces catalogue requests and restores the correct season after reopening', () async {
    final dir = await Directory.systemTemp.createTemp(
      'auralis-anime-editions-',
    );
    addTearDown(() => dir.delete(recursive: true));
    var requests = 0;
    final repo = ChannelMetadataRepository(
      dir,
      fetch: (_, body) async {
        requests++;
        expect(body?['variables'], {'id': 2});
        return {
          'data': {
            'Media': {
              'relations': {
                'edges': [
                  {
                    'relationType': 'SEQUEL',
                    'node': {
                      'id': 3,
                      'type': 'ANIME',
                      'format': 'TV',
                      'title': {'english': 'Example Show Season 2'},
                      'coverImage': {'large': second.cover},
                    },
                  },
                ],
              },
            },
          },
        };
      },
    );
    addTearDown(repo.close);
    await repo.select(123, 'Example Show', first);
    final query = plan('S02E09', 'Example Show', first);
    final editions = await Future.wait([
      resolveAnimeEpisodeEdition(repo, query),
      resolveAnimeEpisodeEdition(repo, query),
    ]);
    expect(
      editions.map((edition) => edition?.cover),
      everyElement(second.cover),
    );
    expect(requests, 1);
    final hash = sha256.convert(utf8.encode(second.cover!));
    final image = File('${dir.path}/images/$hash.img');
    await image.parent.create(recursive: true);
    final bytes = await File('test/fixtures/cover.png').readAsBytes();
    await image.writeAsBytes(bytes);
    repo.close();

    final reopened = ChannelMetadataRepository(
      dir,
      fetch: (_, _) async {
        fail('The cached edition should work offline');
      },
    );
    addTearDown(reopened.close);
    final match = await reopened.identifySaved(123);
    final restored = animeEpisodeQuery(
      parseAnimeEpisode('S02E09')!,
      'Example Show',
      match,
    )!;
    final cover = (await resolveAnimeEpisodeEdition(reopened, restored))?.cover;
    expect(cover, second.cover);
    expect(await (await reopened.image(cover!))?.readAsBytes(), bytes);
  });
}
