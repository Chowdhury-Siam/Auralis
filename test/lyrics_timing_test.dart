import 'dart:convert';
import 'dart:io';

import 'package:auralis/lyrics.dart';
import 'package:auralis/media_cache.dart';
import 'package:auralis/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'updater_test.dart' show Client, Response;

const _track = Track(
  id: '-100:12',
  title: 'Morning',
  artist: 'Test Artist',
  source: 'Telegram',
  size: 8,
  duration: Duration(seconds: 40),
);

const _ttml = '''
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:itunes="http://music.apple.com/lyric-ttml-internal"
    xmlns:ttm="http://www.w3.org/ns/ttml#metadata" itunes:timing="Word">
  <body dur="37s"><div begin="3.000">
    <p begin="3.100" end="5.000">
      <span begin="3.120" end="4.100"><span begin="3.120" end="3.400">Mor</span><span begin="3.700" end="4.100">ning</span></span>
      <span begin="4.420" end="4.850">lights</span>
      <span ttm:role="x-bg"><span begin="3.900" end="4.050">Oh</span></span>
      <span ttm:role="x-translation">朝の光</span>
    </p>
    <p begin="10.150" end="11.200"><span begin="10.150" end="10.500">朝</span><span begin="10.500" end="11.200">日</span></p>
  </div></body>
</tt>''';

void main() {
  test(
    'Apple TTML preserves syllables, pauses, backing vocals and translations',
    () {
      final parsed = Lyrics.fromFileBytes(utf8.encode(_ttml));
      expect(parsed.hasFineTiming, isTrue);
      expect(parsed.lines.first.text, 'Morning lights\nOh\n朝の光');
      expect(parsed.lines.first.time, const Duration(milliseconds: 3100));
      expect(parsed.lines.first.segments, [
        (from: 0, to: 3, start: 3120, end: 3400),
        (from: 3, to: 7, start: 3700, end: 4100),
        (from: 8, to: 14, start: 4420, end: 4850),
        (from: 15, to: 17, start: 3900, end: 4050),
      ]);
      expect(parsed.lines.last.segments.map((part) => part.start), [
        10150,
        10500,
      ]);
      final restored = Lyrics.parse(parsed.editedTagText, embedded: true);
      expect(restored.lines.first.text, parsed.lines.first.text);
      expect(restored.lines.first.segments, parsed.lines.first.segments);
      expect(restored.lines.last.segments, parsed.lines.last.segments);
      expect(restored.edited, isTrue);
    },
  );

  test('standard TTML uses nested offsets and duration rather than Apple media time', () {
    final parsed = Lyrics.parse('''
<tt xmlns="http://www.w3.org/ns/ttml">
<body><div begin="2s"><p begin="1s" dur="2s"><span begin="100ms" dur="200ms">夜</span><span begin="1s" end="1.350s">空</span></p></div></body>
</tt>''');
    expect(parsed.lines.single.text, '夜空');
    expect(parsed.lines.single.time.inMilliseconds, 3000);
    expect(parsed.lines.single.segments.map((part) => (part.start, part.end)), [
      (3100, 3300),
      (4000, 4350),
    ]);
  });

  test('enhanced LRC repeats and negative offset keep inline timing', () {
    final original = Lyrics.parse(
      '[offset:-100]\n[00:00.100][00:05.100]<00:00.100>あ<00:00.450>お<00:00.850>',
    );
    expect(original.lines.map((line) => line.time.inMilliseconds), [0, 5000]);
    expect(original.lines.last.text, 'あお');
    expect(original.lines.last.segments, [
      (from: 0, to: 1, start: 5000, end: 5350),
      (from: 1, to: 2, start: 5350, end: 5750),
    ]);
    expect(
      Lyrics.parse(original.timestampedText).lines.last.segments,
      original.lines.last.segments,
    );
  });

  test(
    'QQ Music QRC preserves timed segments in both supported text forms',
    () {
      for (final qrc in [
        '[2400,1200]小(2400,300)さ(2900,200)な(3150,450)',
        '[00:02.400](2400,300)小(2900,200)さ(3150,450)な',
        '<QrcInfos><LyricInfo><Lyric_1 LyricContent="[2400,1200]小(2400,300)さ(2900,200)な(3150,450)"/></LyricInfo></QrcInfos>',
      ]) {
        final line = Lyrics.parse(qrc).lines.single;
        expect(line.text, '小さな');
        expect(line.segments.map((part) => (part.start, part.end)), [
          (2400, 2700),
          (2900, 3100),
          (3150, 3600),
        ]);
      }
    },
  );

  test('long enhanced LRC and QRC preserve text and timed UTF-16 spans', () {
    final prefix = List.filled(64, '[ar:Padding]').join('\r\n');
    final cases = [
      (
        '[offset:-50]\r\n[01:99][00:01][00:05]  🎵<00:01.2>日<00:01.5>本<00:02>',
        '🎵日本',
        4950,
        [(2, 3, 5150, 5450), (3, 4, 5450, 5950)],
      ),
      (
        '[offset:-50]\r\n[2400,1000]🎵(2400,200)日(2600,300) tail',
        '🎵日 tail',
        2350,
        [(0, 2, 2350, 2550), (2, 3, 2550, 2850)],
      ),
      (
        '[00:02.400](2400,200)🎵(2600,300)日',
        '🎵日',
        2400,
        [(0, 2, 2400, 2600), (2, 3, 2600, 2900)],
      ),
    ];
    for (final (row, text, time, expected) in cases) {
      final line = Lyrics.parse('$prefix\r\n$row').lines.last;
      expect(line.text, text);
      expect(line.time.inMilliseconds, time);
      expect(
        line.segments.map((part) => (part.from, part.to, part.start, part.end)),
        expected,
      );
    }
  });

  test('detailed lookup uses genuine TTML and preserves its segments through cache reload', () async {
    final directory = await Directory.systemTemp.createTemp('auralis-timing-');
    addTearDown(() => directory.delete(recursive: true));
    final client = Client([
      Response(utf8.encode(jsonEncode({'ttml': _ttml}))),
    ]);
    final cache = MediaCache(directory);
    final repository = LyricsRepository(
      createClient: () => client,
      cache: () => cache,
    );
    final restored = LyricsRepository(cache: () => cache);
    addTearDown(repository.close);
    addTearDown(restored.close);
    final result = await repository.findDetailedTiming(_track);
    expect(client.requests.single.host, 'api.betterlyrics.org');
    expect(client.requests.single.queryParameters['d'], '40');
    expect(result!.provider, 'Better Lyrics');
    expect(result.hasFineTiming, isTrue);
    await repository.save(_track, result);
    final loaded = (await restored.loadCached(_track))!;
    expect(loaded.lines.first.segments, result.lines.first.segments);
    expect(loaded.lines.first.text, result.lines.first.text);
  });

  test(
    'a provider without real timing leaves line sync as a fallback',
    () async {
      final client = Client([
        Response(
          utf8.encode(
            jsonEncode({
              'ttml': '<tt><body><p begin="1s">Morning</p></body></tt>',
            }),
          ),
        ),
        Response(
          utf8.encode(
            jsonEncode({
              'primary': {
                'title': 'Morning',
                'artist': 'Test Artist',
                'lrc': '[00:01]Morning',
              },
            }),
          ),
        ),
        Response([], statusCode: 404),
      ]);
      final repository = LyricsRepository(createClient: () => client);
      addTearDown(repository.close);
      expect(await repository.findDetailedTiming(_track), isNull);
      expect(client.requests.map((uri) => uri.host), [
        'api.betterlyrics.org',
        'api.liriqo-alfarrizi.my.id',
        'api.betterlyrics.org',
      ]);
    },
  );

  test(
    'QQ fallback reads the documented QRC response when earlier sources miss',
    () async {
      final client = Client([
        Response([], statusCode: 404),
        Response(utf8.encode('{"primary":null}')),
        Response(
          utf8.encode(
            jsonEncode({
              'lyrics': '[2400,1200]小(2400,300)さ(2900,200)な(3150,450)',
              'provider': 'qq',
            }),
          ),
        ),
      ]);
      final repository = LyricsRepository(createClient: () => client);
      addTearDown(repository.close);
      final lyrics = await repository.findDetailedTiming(_track);
      expect(client.requests.last.path, '/qq/getLyrics');
      expect(lyrics!.lines.single.segments, hasLength(3));
    },
  );
}
