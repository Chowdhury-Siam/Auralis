import 'dart:isolate';

import 'package:auralis/channel_metadata.dart';
import 'package:auralis/models.dart';
import 'package:auralis/video_catalogue.dart';
import 'package:auralis/video_episode_title.dart';
import 'package:auralis/video_playback_data.dart';
import 'package:flutter_test/flutter_test.dart';

import 'telegram_video_test.dart' show channel, post;

void main() {
  test(
    'long ambiguous tag runs leave neighbouring title words intact',
    () async {
      final results = ReceivePort();
      final worker = await Isolate.spawn(
        (SendPort port) {
          final tags = List.filled(64, 'Dual Audio').join(' ');
          port.send([
            formatVideoTitle('Archive $tags Bonus Feature.mkv'),
            formatVideoTitle('Archive 1080p $tags Bonus Feature.mkv'),
            formatVideoTitle('Archive [$tags Bonus Feature].mkv'),
            formatVideoTitle('Archive [$tags] Bonus Feature.mkv'),
            formatVideoTitle('1080p $tags Bonus Feature.mkv'),
          ]);
        },
        results.sendPort,
        onError: results.sendPort,
      );
      try {
        expect(await results.first.timeout(const Duration(seconds: 5)), [
          'Archive Bonus Feature',
          'Archive Bonus Feature',
          'Archive [ Bonus Feature]',
          'Archive Bonus Feature',
          'Bonus Feature',
        ]);
      } finally {
        worker.kill(priority: Isolate.immediate);
        results.close();
      }
    },
  );

  test('ignores list numbers while preserving title and episode numbers', () {
    const titles = {
      '01 Kyoukai no Kanta - Mira-Hen.mkv': 'Kyoukai no Kanta - Mira-Hen',
      '02. Chasing! Titan Junior High School.mkv':
          'Chasing! Titan Junior High School',
      '1. Nekomonogatari Shiro.mkv': 'Nekomonogatari Shiro',
      '10.Recommendation! Titan Junior High School.mkv':
          'Recommendation! Titan Junior High School',
      '[SubsPlease] 02_Frieren S02E03 1080p.mkv': 'Frieren - S02E03',
      '03. 1917.mkv': '1917',
      '3 Idiots.mkv': '3 Idiots',
      '07-Ghost.mkv': '07-Ghost',
      '2001 A Space Odyssey.mkv': '2001 A Space Odyssey',
      '0.0MHz.mkv': '0.0MHz',
    };
    for (final MapEntry(key: original, value: title) in titles.entries) {
      expect(formatVideoTitle(original), title, reason: original);
    }
    final episode = parseAnimeEpisode('01. Frieren S02E03.mkv');
    expect(episode?.title.name, 'Frieren');
    expect(episode?.title.season, 2);
    expect(episode?.number, 3);
  });

  test('cleans bracketed and dotted release metadata', () {
    const examples = {
      '[DB]Yamada-kun to 7-nin no Majo_-_01_(Dual Audio_10bit_BD1080p_x265).mkv':
          'Yamada-kun to 7-nin no Majo - 01',
      '[SubsPlease] Sousou no Frieren - 05 (1080p) [A1B2C3D4].mkv':
          'Sousou no Frieren - 05',
      'Frieren.S1E2.2160p.WEB-DL.AAC5.1.H.265.10bit.HDR10+.mp4':
          'Frieren - S01E02',
      '[Erai-raws] SPY×FAMILY — Ep. 3v2 【BluRay FLAC】.AVI': 'SPY×FAMILY - 03',
      '魔法使いの嫁 · E1 [BD 720p x264 Dual Audio].mkv': '魔法使いの嫁 - 01',
      'D.Gray-man_002_[AV1_OPUS].webm': 'D.Gray-man - 02',
      'Steins;Gate_0_-_7_[BDRemux_10bit_DTS-HD MA 5.1].mkv':
          'Steins;Gate 0 - 07',
      'One Piece - 1120 [1080p HEVC E-AC-3 5.1].mkv': 'One Piece - 1120',
      '[Neko-Encodes] 葬送のフリーレン [S1E2]（1080p）.mkv': '葬送のフリーレン - S01E02',
      'Black Clover [001] [720p].mkv': 'Black Clover - 01',
      'Black Clover - 01 5.1 [CRC32:12345678].mkv': 'Black Clover - 01',
      'Mahouka.Koukou.no.Rettousei-Hoshi.wo.Yobu.Shoujo.Movie1080p BDRip.10.bits.DD.x265-EMBER.mkv':
          'Mahouka Koukou no Rettousei-Hoshi wo Yobu Shoujo Movie',
      'Mahouka.Koukou.no.Rettousei-Tsuioku-hen.1080p.Dual.Audio.BDRip.10.bits.DD.x265-EMBER.mkv':
          'Mahouka Koukou no Rettousei-Tsuioku-hen',
      'Frieren.Beyond.Journeys.End.S02E01.1080p.CR.WEB-DL.MULTi.AAC2.0.H.264-VARYG.mkv':
          'Frieren Beyond Journeys End - S02E01',
      'Show.2x03.720p.WEB-DL.x264-GROUP.mkv': 'Show - S02E03',
      '葬送のフリーレン 第08話 [1920x1080 HEVC].mkv': '葬送のフリーレン - 08',
      'Mahouka Koukou no Rettousei-Tsuioku-hen 1080p Dual Audio BDR':
          'Mahouka Koukou no Rettousei-Tsuioku-hen',
      '[ToonsHub] Frieren.1080p.Dual.Audio.S02E03.x265.mkv': 'Frieren - S02E03',
      '[Yameii] Show - 09 [CR WEB-DL 720p AAC 2.0 MULTi SUBS] [DUAL].mkv':
          'Show - 09',
      'Show - S03E04 480p BDR - The Promised Day.mkv':
          'Show - S03E04 - The Promised Day',
      'Show Season 3 Episodes 01-12 360p ENG SUB Batch.mkv':
          'Show Season 3 Episodes 01-12',
      'Show Movie 2 (2024) 4K BDMV DTS-HD MA 5.1.mkv': 'Show Movie 2 (2024)',
      'Show - 05 ⟦B-Global WEBRip 1080p AV1⟧ 〔Multi-Subs〕.mkv': 'Show - 05',
      'Show - 06 Dual Sub.mkv': 'Show - 06',
      'Show - S02E03 720p Audio Sub.mkv': 'Show - S02E03',
    };
    for (final MapEntry(key: original, value: expected) in examples.entries) {
      expect(formatVideoTitle(original), expected, reason: original);
    }
  });

  test(
    'uses the same release tags for labels, metadata and catalogue names',
    () {
      const tags = [
        'Judas',
        'BDRip 1080p x265 10bit',
        'Kayoanime',
        'kayoanime',
        '1080p Dual Audio HEVC 10 bits DDP',
        'Ripcrabbyanime',
        'Multi-Subs',
        'BD 1080p x265 10bit Opus',
        'HEVC 10bit x265',
        'AAC',
        'Multi Sub',
        'Multiple Subtitle',
        'Erai-raws',
        'h.265',
        'Dual Audio_10bit_BD1080p_x265',
        '(Dual Audio_10bit_BD1080p_x265)',
        'BD',
        'WEBRip 1080p',
        'BluRay',
        'WEB-DL',
        'ESub',
        'Batch',
        '(Batch)',
        'SA',
        'Dual',
        'Audio',
        'Eng',
        'sub',
        'Tenrai-Sensei',
        'Web',
        "'",
        '’',
        '!',
      ];
      for (final tag in tags) {
        expect(
          formatVideoTitle('Frieren S02E03 [$tag].mkv'),
          'Frieren - S02E03',
          reason: tag,
        );
        expect(
          cleanChannelTitle('Frieren Season 2 [$tag]'),
          'frieren season 2',
          reason: tag,
        );
      }

      const filename =
          'Kayoanime Frieren S02E03, BDRip 1080p, Dual, Audio, Eng, sub, '
          'Multi Subs, Tenrai-Sensei, !, ’, Ripcrabbyanime.mkv';
      final track = Track.fromVideoMessage(post(78, filename), channel.title)!;
      final entry = catalogueVideo(track);
      expect(entry.name, 'Frieren');
      expect(entry.season, 2);
      expect(entry.episode, 3);
      expect(track.originalFilename, filename);
      expect(
        metadataSearchText(
          'Judas, Frieren S02, WEBRip 1080p HEVC 10bit ESub, Kayoanime',
        ),
        'frieren season 2',
      );
      expect(formatVideoTitle('Show S02E03 - SA.mkv'), 'Show - S02E03');
      expect(formatVideoTitle('Show S02E03 Web.mkv'), 'Show - S02E03');
      expect(formatVideoTitle('Show WEB-DL S02E03.mkv'), 'Show - S02E03');
      expect(formatVideoTitle('K-On!! S02E03 [BD].mkv'), 'K-On!! - S02E03');
      expect(
        formatVideoTitle('Show S02E03, Dual, Audio, WEB-DL, 1080p.mkv'),
        'Show - S02E03',
      );
      expect(
        formatVideoTitle('Star Wars The Bad Batch [1080p].mkv'),
        'Star Wars The Bad Batch',
      );
      expect(formatVideoTitle('BDRip 1080p x265 10bit.mkv'), 'Video');
      expect(
        formatVideoTitle("Charlotte's Web (2006) [BD].mkv"),
        "Charlotte's Web (2006)",
      );
      expect(
        formatVideoTitle('Judas and the Black Messiah [BD].mkv'),
        'Judas and the Black Messiah',
      );
      expect(
        cleanChannelTitle('Judas and the Black Messiah [BD]'),
        'judas and the black messiah',
      );
    },
  );

  test(
    'edition grouping keeps a multi-episode title without choosing episode one',
    () {
      const filename = 'Show.S02E03-E04.1080p.WEB-DL.x265-GROUP.mkv';
      expect(formatVideoTitle(filename), 'Show S02E03-E04');
      expect(parseAnimeEpisode(filename), isNull);
      expect(animeEpisodeRangeTitle(formatVideoTitle(filename)), (
        name: 'Show',
        season: 2,
        cour: null,
      ));
      expect(animeEpisodeRangeTitle('Show S01E12-S02E01'), isNull);
      expect(animeEpisodeRangeTitle('Show Season 2 - 03-04'), (
        name: 'Show',
        season: 2,
        cour: null,
      ));
    },
  );

  test('uses a reliable series only when the filename needs one', () {
    const short = 'S03E01-Double Seven (1) [AC52A009].mkv';
    expect(
      formatVideoTitle(short, series: 'Black Clover', channel: 'Anime Archive'),
      'Black Clover - S03E01',
    );
    expect(
      formatVideoTitle(short, channel: 'Black Clover'),
      'Black Clover - S03E01',
    );
    expect(
      formatVideoTitle(short, channel: 'Anime Archive'),
      'S03E01 - Double Seven (1)',
    );
    expect(
      formatVideoTitle('[DB] Bleach - 01.mkv', series: 'Black Clover'),
      'Bleach - 01',
    );
    for (final original in [
      '1.avi',
      '01.mkv',
      '001.mp4',
      'Ep 1',
      'E01',
      'Episode 01',
    ]) {
      expect(
        formatVideoTitle(original, series: 'Black Clover'),
        'Black Clover - 01',
      );
    }
    expect(formatVideoTitle('12', series: 'Black Clover'), 'Black Clover - 12');
    expect(
      formatVideoTitle('S1E1', series: 'Black Clover'),
      'Black Clover - S01E01',
    );
    expect(formatVideoTitle('001.mkv', channel: 'Anime Archive'), '01');
  });

  test(
    'preserves meaningful numbers, Unicode brackets and ambiguous episode text',
    () {
      const preserved = [
        'Room 101',
        '2001: A Space Odyssey',
        'Blade Runner - 2049',
        '9-1-1',
        'Mob Psycho 100',
        '86',
        'The 5.1 Experience',
        'Project X264 Origins',
        'Dual',
        'Dual Survival',
        'The Audio Guide',
        'Sub Rosa',
        'Interlude (Part 2)',
        '映画 [20240112]',
        'Show - 01-02',
        'Show - S01E01-E02',
        'Eureka Seven - 3.5',
        'Eureka Seven 3.05',
        'The 3.5.1 Release',
        'Season 2 Preview',
      ];
      for (final title in preserved) {
        expect(formatVideoTitle('$title.mkv'), title, reason: title);
      }
      expect(formatVideoTitle('[推しの子] - 02 [1080p].mkv'), '[推しの子] - 02');
      expect(
        formatVideoTitle('昭和元禄落語心中 - 02 - 助六再び.mkv'),
        '昭和元禄落語心中 - 02 - 助六再び',
      );
      expect(
        formatVideoTitle('Shows - S1E4 - Recap.mkv'),
        'Shows - S01E04 - Recap',
      );
      expect(formatVideoTitle('86.mkv', series: '86'), '86');
    },
  );

  test('Telegram keeps the useful suffix of an extensionless filename', () {
    final track = Track.fromVideoMessage(
      post(77, 'Black.Clover.S1E2'),
      channel.title,
    )!;
    final source = VideoSource.telegram(track);
    expect(track.title, 'Black.Clover.S1E2');
    expect(source.displayTitle(), 'Black Clover - S01E02');
    expect(
      VideoSource.restore(source.toJson())?.displayTitle(),
      source.displayTitle(),
    );
    expect(track.fileId, 77);
    expect(source.id, 'telegram:${channel.id}:77');
  });
}
