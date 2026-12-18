import 'dart:io';

import 'package:auralis/channel_metadata.dart';
import 'package:auralis/models.dart';
import 'package:auralis/video_channel_editions.dart';
import 'package:flutter_test/flutter_test.dart';

const mainTitle = ChannelTitle(
  id: '20458',
  provider: 'AniList',
  title: 'The Irregular at Magic High School',
  format: 'TV',
  episodes: 26,
);
const sequel = ChannelTitle(
  id: '2',
  provider: 'AniList',
  title: 'The Irregular at Magic High School: Visitor Arc',
  format: 'TV',
  episodes: 13,
);
const third = ChannelTitle(
  id: '3',
  provider: 'AniList',
  title: 'The Irregular at Magic High School Season 3',
  format: 'TV',
);
const movie = ChannelTitle(
  id: '4',
  provider: 'AniList',
  title: 'The Girl Who Summons the Stars',
  aliases: ['Mahouka Koukou no Rettousei: Hoshi wo Yobu Shoujo'],
  format: 'MOVIE',
  minutes: 90,
);
const ova = ChannelTitle(
  id: '5',
  provider: 'AniList',
  title: 'A Summer Story',
  format: 'OVA',
);
const ona = ChannelTitle(
  id: '6',
  provider: 'AniList',
  title: 'Online Side Story',
  format: 'ONA',
);
const special = ChannelTitle(
  id: '7',
  provider: 'AniList',
  title: 'Reminiscence Arc',
  aliases: ['Mahouka Koukou no Rettousei: Tsuioku-hen'],
  format: 'SPECIAL',
);

const relations = {
  '20458': AnimeEditions(
    hasPrequel: false,
    related: [sequel, ova, ona],
    sequels: ['2'],
  ),
  '2': AnimeEditions(
    hasPrequel: true,
    related: [third, movie, special],
    prequels: ['20458'],
    sequels: ['3'],
  ),
};

class Catalogue extends ChannelMetadataRepository {
  Catalogue() : super(Directory('unused'));
  final calls = <String>[];
  final searches = <String>[];

  @override
  Future<AnimeEditions?> animeEditions(ChannelTitle title) async {
    calls.add(title.id);
    return relations[title.id];
  }

  @override
  Future<List<ChannelTitle>> search(
    String name, {
    MetadataKind kind = MetadataKind.any,
  }) async {
    expect(kind, MetadataKind.anime);
    searches.add(name);
    return [movie, special];
  }
}

void main() {
  test(
    'only visible editions are grouped from explicit and catalogue names',
    () {
      final filenames = {
        'first': '[Judas] Mahouka S1 - 01.mkv',
        'second': '[Judas] Mahouka S2 - 02.mkv',
        'subtitle': 'The Irregular at Magic High School: Visitor Arc - 03.mkv',
        'third': 'Mahouka S3 - 04.mkv',
        'movie': 'The Girl Who Summons the Stars.mkv',
        'ova': 'A Summer Story - 01.mkv',
        'ona': 'Online Side Story - 02.mkv',
        'special': 'Reminiscence Arc.mkv',
        'extra': 'Mahouka S00E01.mp4',
        'unknown': 'Behind the scenes.mp4',
        'other': 'Other Series S01E02.mp4',
        'missing': 'Mahouka S4 - 01.mkv',
        'emberFilm': 'Mahouka.Koukou.no.Rettousei-Hoshi.wo.Yobu.Shoujo.Movie1080p BDRip.10.bits.DD.x265-EMBER.mkv',
        'emberSpecial': 'Mahouka.Koukou.no.Rettousei-Tsuioku-hen.1080p.Dual.Audio.BDRip.10.bits.DD.x265-EMBER.mkv',
        'filmYear': '[NewGroup] Mahouka Koukou no Rettousei - Hoshi wo Yobu Shoujo (2017) [1080p].mkv',
        'ovaNumber': 'Mahouka Koukou no Rettousei OVA02 (720p).mkv',
        'spNumber': 'Mahouka SP03 [BD 1080p].mkv',
        'ncop': 'Mahouka NCOP01 [BD 1080p].mkv',
        'multi': 'Mahouka S02E01-E02 [1080p].mkv',
        'namedEpisode': 'Mahouka S02E03 - The Movie [1080p].mkv',
      };
      final groups = groupVideoChannelEditions(
        MusicChat(1, mainTitle.title),
        [
          for (final entry in filenames.entries)
            Track(
              id: entry.key,
              title: entry.value,
              artist: '',
              source: mainTitle.title,
            ),
        ],
        const MetadataMatch(selected: mainTitle),
        relations,
      );
      expect(groups.byVideo['first']?.title, mainTitle);
      expect(groups.byVideo['second']?.title, sequel);
      expect(groups.byVideo['subtitle']?.key, groups.byVideo['second']?.key);
      expect(groups.byVideo['third']?.title, third);
      expect(groups.byVideo['movie']?.title, movie);
      expect(groups.byVideo['ova']?.title, ova);
      expect(groups.byVideo['ona']?.title, ona);
      expect(groups.byVideo['special']?.title, special);
      expect(groups.byVideo['special']?.isSpecial, isTrue);
      expect(groups.byVideo['extra']?.title, isNull);
      expect(groups.byVideo['unknown'], isNull);
      expect(groups.byVideo['other']?.title, isNull);
      expect(groups.byVideo['other']?.key, isNot(groups.byVideo['first']?.key));
      expect(groups.byVideo['missing']?.label, 'Season 4');
      expect(groups.byVideo['missing']?.title, isNull);
      expect(groups.byVideo['emberFilm']?.title, movie);
      expect(groups.byVideo['emberSpecial']?.title, special);
      expect(groups.byVideo['filmYear']?.title, movie);
      expect(groups.byVideo['ovaNumber']?.label, 'OVA 2');
      expect(groups.byVideo['spNumber']?.label, startsWith('Special 3'));
      expect(groups.byVideo['spNumber']?.isSpecial, isTrue);
      expect(groups.byVideo['ncop']?.label, startsWith('Extras'));
      expect(groups.byVideo['multi']?.title, sequel);
      expect(groups.byVideo['namedEpisode']?.title, sequel);
    },
  );

  test(
    'follows a sequel to match later seasons and stops when identified',
    () async {
      final catalogue = Catalogue();
      addTearDown(catalogue.close);
      final found = await loadVideoChannelEditions(
        catalogue,
        mainTitle,
        {1, 2, 3},
        channel: MusicChat(1, mainTitle.title),
        active: () => true,
      );
      expect(found.keys, ['20458', '2']);
      expect(catalogue.calls, ['20458', '2']);
    },
  );

  test(
    'follows a related season for a named movie after TV seasons match',
    () async {
      final catalogue = Catalogue();
      addTearDown(catalogue.close);
      const movieFile = Track(
        id: 'm',
        title: 'Mahouka.Koukou.no.Rettousei-Hoshi.wo.Yobu.Shoujo.Movie1080p.BDRip.DD.x265-EMBER',
        artist: '',
        source: 'Mahouka',
      );
      final channel = MusicChat(1, mainTitle.title);
      final found = await loadVideoChannelEditions(
        catalogue,
        mainTitle,
        {1, 2},
        channel: channel,
        namedEditions: [movieFile],
        active: () => true,
      );
      expect(catalogue.calls, ['20458', '2']);
      expect(
        groupVideoChannelEditions(
          channel,
          [movieFile],
          const MetadataMatch(selected: mainTitle),
          found,
        ).byVideo['m']?.title,
        movie,
      );
    },
  );

  test('standalone catalogue search requires an exact alias and deduplicates releases', () async {
    final catalogue = Catalogue();
    addTearDown(catalogue.close);
    final files = [
      for (final (id, name) in [
        (
          'movie',
          'The Girl Who Summons the Stars (2017).1080p.BDRip.x265-GROUP.mkv',
        ),
        ('movie2', 'The Girl Who Summons the Stars [720p].mkv'),
        ('other', 'A Different Movie (2017).1080p.BDRip.x265-GROUP.mkv'),
      ])
        Track(id: id, title: name, artist: '', source: 'Cinema'),
    ];
    final titles = await searchNamedVideoEditions(
      catalogue,
      files,
      active: () => true,
    );
    expect(catalogue.searches, [
      'The Girl Who Summons the Stars',
      'A Different',
    ]);
    expect(titles, [movie]);
    final groups = groupVideoChannelEditions(
      const MusicChat(2, 'Cinema'),
      files,
      null,
      const {},
      additionalTitles: titles,
    );
    expect(groups.byVideo['movie']?.title, movie);
    expect(groups.byVideo['movie2']?.title, movie);
    expect(groups.byVideo['other']?.title, isNull);
  });
}
