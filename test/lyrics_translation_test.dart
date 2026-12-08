import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:auralis/lyrics.dart';
import 'package:auralis/lyric_translation_plan.dart';
import 'package:auralis/translation_usage.dart';
import 'package:auralis/lyrics_translation.dart';
import 'package:auralis/media_cache.dart';
import 'package:auralis/models.dart';
import 'package:auralis/storage.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart' show MemorySettings;
import 'updater_test.dart' show Client, Response, Request;

class _GatedSettings extends AppSettings {
  _GatedSettings(super.file);

  final writeStarted = Completer<void>();
  final allowWrite = Completer<void>();

  @override
  Future<void> save() async {
    writeStarted.complete();
    await allowWrite.future;
    await super.save();
  }
}

const track = Track(
  id: 'japanese',
  title: 'Test',
  artist: 'Test artist',
  source: 'Test channel',
);
final japanese = Lyrics.parse(
  '[00:01]今日は晴れです。\n[00:04]明日も歩きます。\n[00:08]今日は晴れです。\n[00:10]\n[00:15]Good night',
);
Response google(String text) => Response(
  utf8.encode(
    jsonEncode([
      [
        [text, 'source', null, null],
      ],
      null,
      'ja',
    ]),
  ),
);
Response myMemory(String text, {bool quota = false}) => Response(
  utf8.encode(
    jsonEncode({
      'responseData': {'translatedText': text},
      'responseStatus': 200,
      'quotaFinished': quota,
    }),
  ),
);

class PendingTranslation extends Client {
  PendingTranslation() : super([]);
  final pending = Completer<HttpClientRequest>();
  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    requests.add(url);
    return pending.future;
  }
}

void main() {
  test(
    'translated lyrics embedded in an updated song need no provider',
    () async {
      final original = Lyrics.parse('[00:01]今日は晴れです。\n[00:02]星が落ちる');
      final client = Client([google('It is sunny today.\nA star falls.')]);
      final translator = LyricsTranslator(createClient: () => client);
      addTearDown(translator.close);
      final tagged = await translator.translate(
        track,
        original,
        active: () => true,
      );
      expect(client.requests, hasLength(1));

      final uploadedLyrics = Lyrics.parse(
        tagged.timestampedText,
        embedded: true,
      );
      final updatedTrack = Track(
        id: track.id,
        title: track.title,
        artist: track.artist,
        source: track.source,
        fileId: 2,
        size: 2048,
      );
      final repository = LyricsRepository(
        preferences: MemorySettings()
          ..automaticTranslation = true
          ..translationFirst = TranslationSource.deepL,
        createClient: () => throw StateError('No provider should be called'),
      );
      addTearDown(repository.close);
      await repository.save(track, original);

      final prepared = await repository.prepare(
        updatedTrack,
        loadEmbedded: (_) async => uploadedLyrics,
        active: () => true,
      );
      expect(prepared, same(uploadedLyrics));
      expect(LyricsTranslator.supports(uploadedLyrics), isFalse);
      expect(repository.translated(updatedTrack, uploadedLyrics), isNull);
      expect(
        await repository.translateJapanese(
          updatedTrack,
          uploadedLyrics,
          active: () => true,
        ),
        same(uploadedLyrics),
      );
      expect(uploadedLyrics.lines.map((line) => line.text), [
        '今日は晴れです。\nIt is sunny today.',
        '星が落ちる\nA star falls.',
      ]);
    },
  );

  test('new directions still skip older translated uploads automatically', () {
    final uploaded = Lyrics.parse(
      '[00:01]星が落ちる\n[00:01]A star falls.',
      embedded: true,
    );
    final direction = TranslationDirection.between(
      TranslationLanguage.japanese,
      TranslationLanguage.bengali,
    )!;
    expect(LyricsTranslator.supports(uploaded, direction: direction), isTrue);
    expect(
      LyricsTranslator.supportsAutomatic(uploaded, direction: direction),
      isFalse,
    );
  });

  test('partly translated embedded lyrics only send missing cues', () async {
    final source = Lyrics.parse(
      '[02:38.500]理不尽な我慢はさせたくない\n'
      '[02:38.500]I don’t want you to put up with unreasonable things\n'
      '[02:42.050]心の声を聞いて',
      embedded: true,
    );
    final client = Client([google('Listen to your heart.')]);
    final translator = LyricsTranslator(createClient: () => client);
    addTearDown(translator.close);
    final result = await translator.translate(
      track,
      source,
      active: () => true,
    );
    expect(client.requests.single.queryParameters['q'], '心の声を聞いて');
    expect(result.lines.first.text, source.lines.first.text);
    expect(result.lines.last.text, '心の声を聞いて\nListen to your heart.');
    expect(
      result.lines.map((line) => line.time),
      source.lines.map((line) => line.time),
    );
    final plan = LyricTranslationPlan(
      source,
      TranslationDirection.japaneseEnglish,
    );
    expect(plan.hasPairedRows, isTrue);
    expect(plan.pieces.single.text, '心の声を聞いて');
    expect(
      Lyrics.parse(plan.expandBrowserResult(source, 'Listen to your heart.'))
          .lines
          .first
          .text,
      source.lines.first.text,
    );
  });

  test('untimed embedded pairs are kept in either translation direction', () {
    final english = Lyrics.parse(
      '星が落ちる\nA star falls.\n\n今日は晴れです。\nIt is sunny today.',
      embedded: true,
    );
    expect(LyricsTranslator.supports(english), isFalse);
    final japanese = Lyrics.parse(
      'A star falls.\n星が落ちる\nIt is sunny today.\n今日は晴れです。',
      embedded: true,
    );
    expect(
      LyricsTranslator.supports(
        japanese,
        direction: TranslationDirection.englishJapanese,
      ),
      isFalse,
    );
    expect(
      LyricsTranslator.supports(
        Lyrics.parse('星が落ちる\nA star falls.\n今日は晴れです。', embedded: true),
      ),
      isTrue,
    );
  });

  test('cleans duplicate English versions embedded at the same timestamp', () {
    final source = Lyrics.parse(
      '[00:35]お決まりのハーフツイン巻いて\n'
      '[00:35]With the usual half-up, half-down twisted buns,\n'
      '[00:35]with my signature half-twisted buns,\n'
      '[00:35]with my signature half- twisted buns,\n'
      '[00:37]幸せだもん！\n'
      "[00:37]I'm happy anyway!\n"
      '[00:37]I’m happy anyway!\n'
      "[00:37]I'm happy anyway!\n"
      '[00:39]明日も歩く\n'
      '[00:39]We can wait here.\n'
      '[00:39]The road goes on.\n'
      '[00:41]まだ訳していない',
      embedded: true,
    );
    expect(source.lines.map((cue) => cue.text), [
      'お決まりのハーフツイン巻いて\nwith my signature half- twisted buns,',
      "幸せだもん！\nI'm happy anyway!",
      '明日も歩く\nWe can wait here.\nThe road goes on.',
      'まだ訳していない',
    ]);
    expect(
      source.plain.split("\n").where((line) => line.contains('happy anyway')),
      hasLength(1),
    );
    expect(LyricsTranslator.supportsAutomatic(source), isFalse);
    final plan = LyricTranslationPlan(
      source,
      TranslationDirection.japaneseEnglish,
    );
    expect(plan.pieces.map((item) => item.text), ['まだ訳していない']);
  });

  test('edited marker survives the audio tag and lyrics cache without sending lyrics', () async {
    final directory = await Directory.systemTemp.createTemp(
      'auralis-edited-lyrics-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final disk = MediaCache(directory);
    final settings = _GatedSettings(File('${directory.path}/settings.json'))
      ..automaticTranslation = true;
    final tags = Lyrics.parse('[00:01]今日は晴れです。').editedTagText;
    final edited = Lyrics.parse(tags, embedded: true);
    expect(edited.edited, isTrue);
    expect(edited.timestampedText, isNot(contains('[auralis:edited]')));
    expect(LyricsTranslator.supports(edited), isTrue);
    expect(LyricsTranslator.supportsAutomatic(edited), isFalse);

    var calls = 0;
    final repo = LyricsRepository(
      cache: () => disk,
      preferences: settings,
      createClient: () {
        calls++;
        return Client([]);
      },
    );
    addTearDown(() async {
      if (!settings.allowWrite.isCompleted) settings.allowWrite.complete();
      repo.close();
      await repo.drainWrites();
      await MediaCache.drain(directory);
    });
    expect(
      await repo.prepare(
        track,
        active: () => true,
        loadEmbedded: (_) async => edited,
      ),
      same(edited),
    );
    expect(settings.writeStarted.isCompleted, isTrue);
    await MediaCache.drain(directory);
    repo.close();
    var drained = false;
    final writes = repo.drainWrites().then((_) => drained = true);
    await Future<void>.delayed(Duration.zero);
    expect(drained, isFalse);
    settings.allowWrite.complete();
    await writes;
    expect(await settings.file.exists(), isTrue);

    final restored = LyricsRepository(
      cache: () => disk,
      createClient: () {
        calls++;
        return Client([]);
      },
    );
    addTearDown(restored.close);
    final cached = await restored.prepare(track, active: () => true);
    expect(cached!.edited, isTrue);
    expect(cached.plain, '今日は晴れです。');
    expect(calls, 0);
  });

  test('filters target lines and phrases while retaining lyric structure', () async {
    final source = const Lyrics('', [
      LyricLine(Duration(seconds: 1), '君の声が聞こえる'),
      LyricLine(Duration(seconds: 2), '  I will always love you!  '),
      LyricLine(Duration(seconds: 3), '夢の中で会いたい, Never give up!'),
      LyricLine(Duration(seconds: 4), ''),
      LyricLine(Duration(seconds: 5), '[Chorus]'),
      LyricLine(Duration(seconds: 6), '[00:06.002] ♪'),
      LyricLine(Duration(seconds: 7), '君の声が聞こえる\nNever give up!'),
      LyricLine(Duration(seconds: 8), 'Kimi no koe ga kikoeru'),
    ]);
    const query = '君の声が聞こえる\n夢の中で会いたい,\nKimi no koe ga kikoeru';
    final client = Client([
      google(
        'I hear your voice\nI want to see you in my dreams,\nI can hear you',
      ),
    ]);
    final dir = await Directory.systemTemp.createTemp(
      'auralis-translation-usage-',
    );
    final usage = TranslationUsage(File('${dir.path}/usage.json'));
    final translator = LyricsTranslator(
      createClient: () => client,
      usage: usage,
    );
    addTearDown(() async {
      translator.close();
      usage.dispose();
      await dir.delete(recursive: true);
    });
    final result = await translator.translate(
      track,
      source,
      active: () => true,
    );
    expect(client.requests.single.queryParameters['q'], query);
    expect(
      result.lines.map((line) => line.time),
      source.lines.map((line) => line.time),
    );
    expect(result.lines.map((line) => line.text), [
      '君の声が聞こえる\nI hear your voice',
      source.lines[1].text,
      '${source.lines[2].text}\nI want to see you in my dreams, Never give up!',
      '',
      '[Chorus]',
      '[00:06.002] ♪',
      '君の声が聞こえる\nI hear your voice\nNever give up!',
      'Kimi no koe ga kikoeru\nI can hear you',
    ]);
    final restarted = TranslationUsage(usage.file);
    addTearDown(restarted.dispose);
    await restarted.load();
    expect(restarted[TranslationSource.google], (
      submittedCharacters: query.runes.length,
      requests: 1,
      translatedSegments: 3,
    ));
    expect(restarted[TranslationSource.myMemory], emptyTranslationCounts);
  });

  test('mixed Japanese lyrics retain unfamiliar English phrases in place', () {
    final source = Lyrics.parse(
      "[00:21]増えてく諭吉's, I love cheese(I love cheese)",
    );
    final direction = TranslationDirection.between(
      TranslationLanguage.automatic,
      TranslationLanguage.britishEnglish,
    )!;
    final plan = LyricTranslationPlan(source, direction);

    expect(plan.pieces.map((piece) => piece.text), ["増えてく諭吉's,"]);
    final translated = plan.assemble({
      plan.pieces.single: 'My money keeps growing,',
    });
    expect(
      translated.single,
      'My money keeps growing, I love cheese(I love cheese)',
    );
  });

  test(
    'reuses cached cues and retries an echoed mixed fragment with fallback',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'auralis-inline-',
      );
      final disk = MediaCache(directory);
      const original = "増えてく諭吉's, I love cheese(I love cheese)";
      const fragment = "増えてく諭吉's,";
      final source = Lyrics.parse('[00:18]自由に生きる\n[00:21]$original');
      final direction = TranslationDirection.between(
        TranslationLanguage.automatic,
        TranslationLanguage.britishEnglish,
      )!;
      final oldFingerprint = sha256.convert(
        utf8.encode(
          jsonEncode([
            'smart-v1',
            TranslationSource.google.name,
            TranslationSource.myMemory.name,
            direction.name,
            source.plain,
            for (final line in source.lines)
              [line.time.inMilliseconds, line.text],
          ]),
        ),
      );
      await disk.write(
        track,
        'translation-${direction.target}-$oldFingerprint',
        utf8.encode(jsonEncode(['I live freely', original])),
      );
      final primary = Client([google(fragment)]);
      final fallback = Client([myMemory('My money keeps growing,')]);
      final clients = [primary, fallback];
      final translator = LyricsTranslator(
        cache: () => disk,
        createClient: () => clients.removeAt(0),
      );
      addTearDown(() async {
        translator.close();
        await MediaCache.drain(directory);
        await directory.delete(recursive: true);
      });

      final result = await translator.translate(
        track,
        source,
        direction: direction,
        active: () => true,
      );
      expect(primary.requests.single.queryParameters['q'], fragment);
      expect(
        fallback.requests.single.queryParameters,
        containsPair('q', fragment),
      );
      expect(fallback.requests.single.queryParameters['langpair'], 'ja|en-gb');
      expect(result.lines.map((line) => line.text), [
        '自由に生きる\nI live freely',
        '$original\nMy money keeps growing, I love cheese(I love cheese)',
      ]);
      expect(
        result.lines.map((line) => line.time),
        source.lines.map((line) => line.time),
      );

      // Only successful fragments are saved, and the repaired result works offline.
      final offline = LyricsTranslator(
        cache: () => disk,
        createClient: () =>
            throw StateError('The repaired result should be cached'),
      );
      addTearDown(offline.close);
      expect(
        (await offline.translate(
          track,
          source,
          direction: direction,
          active: () => true,
        )).plain,
        result.plain,
      );
    },
  );

  test('short Japanese cue keeps its single inflected English word', () {
    final source = Lyrics.parse(
      '[00:31]目を開いて\n[00:33]境目 surviving\n[00:34]街灯 wandering',
    );
    final direction = TranslationDirection.japaneseEnglish;
    final plan = LyricTranslationPlan(source, direction);
    expect(plan.pieces.map((piece) => piece.text), ['目を開いて', '境目', '街灯']);
    expect(plan.pieces.where(plan.hasJapaneseHint).map((piece) => piece.text), [
      '境目',
      '街灯',
    ]);
    expect(plan.previousPlans(source).first.pieces.map((piece) => piece.text), [
      '目を開いて',
      '境目 surviving',
      '街灯 wandering',
    ]);
    final chinese = LyricTranslationPlan(
      Lyrics.parse('[00:01]我愛你 surviving'),
      direction,
    );
    expect(chinese.pieces.any(chinese.hasJapaneseHint), isFalse);
    final romanized = LyricTranslationPlan(
      Lyrics.parse('[00:01]境目 konnichiwa'),
      direction,
    );
    expect(romanized.pieces.single.text, '境目 konnichiwa');
  });

  test(
    'upgrades the prior inline cache and retries only an echoed kanji fragment',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'auralis-short-cue-',
      );
      final disk = MediaCache(directory);
      final source = Lyrics.parse(
        '[00:29]夢を見る, I love cheese\n[00:31]目を開いて\n[00:33]境目 surviving',
      );
      final direction = TranslationDirection.japaneseEnglish;
      final cached = sha256.convert(
        utf8.encode(
          jsonEncode([
            'smart-v1-inline',
            TranslationSource.google.name,
            TranslationSource.myMemory.name,
            direction.name,
            source.plain,
            for (final line in source.lines)
              [line.time.inMilliseconds, line.text],
          ]),
        ),
      );
      await disk.write(
        track,
        'translation-en-$cached',
        utf8.encode(jsonEncode(['I dream,', 'I open my eyes', '境目 surviving'])),
      );
      final googleClient = Client([google('境目')]);
      final fallback = Client([myMemory('On the edge')]);
      final clients = [googleClient, fallback];
      final translator = LyricsTranslator(
        cache: () => disk,
        createClient: () => clients.removeAt(0),
      );
      addTearDown(() async {
        translator.close();
        await MediaCache.drain(directory);
        await directory.delete(recursive: true);
      });

      final translated = await translator.translate(
        track,
        source,
        active: () => true,
      );
      expect(
        googleClient.requests.single.queryParameters,
        containsPair('sl', 'ja'),
      );
      expect(
        googleClient.requests.single.queryParameters,
        containsPair('q', '境目'),
      );
      expect(
        fallback.requests.single.queryParameters,
        containsPair('langpair', 'ja|en'),
      );
      expect(fallback.requests.single.queryParameters, containsPair('q', '境目'));
      expect(translated.lines.map((line) => line.text), [
        '夢を見る, I love cheese\nI dream, I love cheese',
        '目を開いて\nI open my eyes',
        '境目 surviving\nOn the edge surviving',
      ]);
      expect(translated.lines.last.time, const Duration(seconds: 33));
    },
  );

  test(
    'Japanese-target plans preserve Japanese and protect it in mixed lines',
    () async {
      final source = Lyrics.parse(
        '[00:01]こんにちは\n[00:02]君へ Hello!\n[00:03]Good morning',
      );
      final client = Client([google('やあ！\nおはよう')]);
      final translator = LyricsTranslator(createClient: () => client);
      addTearDown(translator.close);
      final result = await translator.translate(
        track,
        source,
        direction: TranslationDirection.englishJapanese,
        active: () => true,
      );
      expect(
        client.requests.single.queryParameters['q'],
        'Hello!\nGood morning',
      );
      expect(result.lines[0].text, 'こんにちは');
      expect(result.lines[1].text, '君へ Hello!\n君へ やあ！');
    },
  );

  test(
    'identical simultaneous work shares the request across active readers',
    () async {
      final client = PendingTranslation();
      final translator = LyricsTranslator(createClient: () => client);
      addTearDown(translator.close);
      final source = Lyrics.parse('[00:01]明日も歩きます。\n[00:02]Never give up');
      var firstActive = true;
      final first = translator.translate(
        track,
        source,
        active: () => firstActive,
      );
      final second = translator.translate(
        track,
        Lyrics.parse(source.timestampedText),
        active: () => true,
      );
      firstActive = false;
      client.pending.complete(Request(google('I will walk again tomorrow.')));
      final results = await Future.wait([first, second]);
      expect(results.first.plain, results.last.plain);
      expect(client.requests.single.queryParameters['q'], '明日も歩きます。');
    },
  );

  test(
    'browser filtered copy restores skipped lines and repeated timestamps',
    () {
      final source = Lyrics.parse(
        '[00:01]夢を見た\n[00:03]Keep me in your memories\n[00:05]夢を見た\n[00:07]',
      );
      final plan = LyricTranslationPlan(
        source,
        TranslationDirection.japaneseEnglish,
      );
      expect(plan.pieces.map((piece) => piece.text), ['夢を見た']);
      expect(plan.modifiesClipboard, isTrue);
      final expanded = Lyrics.parse(
        plan.expandBrowserResult(source, 'I had a dream.'),
      );
      expect(
        expanded.lines.map((line) => line.time),
        source.lines.map((line) => line.time),
      );
      expect(expanded.lines.map((line) => line.text), [
        'I had a dream.',
        'Keep me in your memories',
        'I had a dream.',
        '',
      ]);
      expect(
        () => plan.expandBrowserResult(source, 'Two\nlines'),
        throwsFormatException,
      );
    },
  );

  for (final provider in [
    TranslationSource.google,
    TranslationSource.myMemory,
  ]) {
    for (final (language, words) in [
      ('Spanish', 'Hola mundo'),
      ('French', 'Bonjour le monde'),
      ('German', 'Guten Morgen'),
      ('Bengali', 'আজ সুন্দর দিন'),
      ('Hindi', 'आज अच्छा दिन है'),
      ('Arabic', 'مرحبا بالعالم'),
      ('Russian', 'Привет мир'),
      ('Korean', '안녕하세요'),
      ('Chinese', '你好世界'),
      ('Japanese', '今日は晴れです。'),
      ('Thai', 'สวัสดี'),
      ('Greek', 'Καλημέρα'),
    ]) {
      test(
        '$language lyrics auto-detect to English with ${provider.label}',
        () async {
          final source = Lyrics.parse('[00:01]$words\n[00:03]$words');
          final client = Client([
            provider == TranslationSource.google
                ? google('English translation')
                : myMemory('English translation'),
          ]);
          final translator = LyricsTranslator(createClient: () => client);
          addTearDown(translator.close);
          expect(LyricsTranslator.supports(source), isTrue);
          final result = await translator.translate(
            track,
            source,
            active: () => true,
            first: provider,
            fallback: null,
          );
          final query = client.requests.single.queryParameters;
          if (provider == TranslationSource.google) {
            expect(query['sl'], 'auto');
            expect(query['tl'], 'en');
          } else {
            expect(
              query['langpair'],
              language == 'Japanese' ? 'ja|en' : 'autodetect|en',
            );
          }
          expect(query['q'], words, reason: 'Deduplicate repeated choruses');
          expect(
            result.lines.map((line) => line.time),
            source.lines.map((line) => line.time),
          );
          expect(result.lines.first.text, '$words\nEnglish translation');
          expect(result.lines.last.text, result.lines.first.text);
          expect(source.lines.first.text, words);
        },
      );
    }
  }

  test(
    'English-only auto-detection does not duplicate original lyrics',
    () async {
      final source = Lyrics.parse('[00:01]Good morning\n[00:02]Good night');
      final client = Client([]);
      final translator = LyricsTranslator(createClient: () => client);
      addTearDown(translator.close);
      expect(LyricsTranslator.supports(source), isFalse);
      final translated = await translator.translate(
        track,
        source,
        active: () => true,
      );
      expect(translated, same(source));
      expect(client.requests, isEmpty);
      expect(source.lines.first.text, 'Good morning');
    },
  );

  test('existing Japanese-to-English preference upgrades without resetting other settings', () {
    final settings = AppSettings(File('unused'));
    settings.applyJson({
      ...settings.toJson(),
      'translationDirection': 'japaneseEnglish',
      'translationFirst': 'myMemory',
      'automaticTranslation': false,
    });
    expect(settings.translationDirection.label, 'Any language → English');
    expect(settings.translationDirection.source, 'auto');
    expect(settings.translationDirection.target, 'en');
    expect(settings.translationFirst, TranslationSource.myMemory);
    expect(settings.automaticTranslation, isFalse);
    expect(
      settings.toJson()['translationDirection'],
      'japaneseEnglish',
      reason: 'Keep saved translation compatibility',
    );
  });

  test(
    'auto-detected translations never reuse old Japanese-only disk caches',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'auralis-auto-translation-',
      );
      final disk = MediaCache(dir);
      final source = Lyrics.parse('[00:01]你好世界');
      final fingerprint = sha256.convert(
        utf8.encode(
          jsonEncode([
            'free-ja-en-v1',
            source.plain,
            for (final line in source.lines)
              [line.time.inMilliseconds, line.text],
          ]),
        ),
      );
      await disk.write(
        track,
        'translation-en-$fingerprint',
        utf8.encode(jsonEncode(['Incorrect old translation'])),
      );
      final client = Client([google('Hello world')]);
      final translator = LyricsTranslator(
        createClient: () => client,
        cache: () => disk,
      );
      addTearDown(() async {
        translator.close();
        await MediaCache.drain(dir);
        await dir.delete(recursive: true);
      });
      final result = await translator.translate(
        track,
        source,
        active: () => true,
      );
      expect(result.lines.single.text, '你好世界\nHello world');
      expect(client.requests, hasLength(1));
    },
  );

  test(
    'large translated lyrics reuse the same cache key and keep timestamps',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'auralis-large-lyrics-',
      );
      final disk = MediaCache(directory);
      final source = Lyrics('', [
        for (var i = 0; i < 130; i++)
          LyricLine(Duration(seconds: i), '日本語の歌詞 $i'),
      ]);
      final fingerprint = sha256.convert(
        utf8.encode(
          jsonEncode([
            'smart-v1',
            TranslationSource.google.name,
            TranslationSource.myMemory.name,
            TranslationDirection.japaneseEnglish.name,
            source.plain,
            for (final line in source.lines)
              [line.time.inMilliseconds, line.text],
          ]),
        ),
      );
      final padding = List.filled(2200, 'x').join();
      final cached = List.generate(
        source.lines.length,
        (i) => 'Line $i $padding',
      );
      await disk.write(
        track,
        'translation-en-$fingerprint',
        utf8.encode(jsonEncode(cached)),
      );
      final client = Client([]);
      final translator = LyricsTranslator(
        createClient: () => client,
        cache: () => disk,
      );
      addTearDown(() async {
        translator.close();
        await MediaCache.drain(directory);
        await directory.delete(recursive: true);
      });

      final result = await translator.translate(
        track,
        source,
        active: () => true,
      );
      expect(
        result.lines.map((line) => line.time),
        source.lines.map((line) => line.time),
      );
      expect(result.lines.last.text, '日本語の歌詞 129\n${cached.last}');
      expect(client.requests, isEmpty);
    },
  );

  test('existing valid translations are reused without showing old target rewrites', () async {
    final disk = MediaCache(
      await Directory.systemTemp.createTemp('auralis-legacy-smart-'),
    );
    addTearDown(() => disk.directory!.delete(recursive: true));
    final source = Lyrics.parse('[00:01]星が落ちる\n[00:02]Never give up');
    final fingerprint = sha256.convert(
      utf8.encode(
        jsonEncode([
          'free-auto-en-v2',
          source.plain,
          for (final line in source.lines)
            [line.time.inMilliseconds, line.text],
        ]),
      ),
    );
    await disk.write(
      track,
      'translation-en-$fingerprint',
      utf8.encode(jsonEncode(['A star falls', 'Do not surrender'])),
    );
    final client = Client([]);
    final translator = LyricsTranslator(
      createClient: () => client,
      cache: () => disk,
    );
    addTearDown(translator.close);
    final translated = await translator.translate(
      track,
      source,
      active: () => true,
    );
    expect(translated.lines.map((line) => line.text), [
      '星が落ちる\nA star falls',
      'Never give up',
    ]);
    expect(client.requests, isEmpty);
  });

  test('bilingual lyrics keep timestamps, breaks, English and deduplicated choruses; restart is offline', () async {
    final dir = await Directory.systemTemp.createTemp('auralis-translation-');
    var disk = MediaCache(Directory('${dir.path}/alice'));
    final client = Client([
      google('It is sunny today.\nI will walk tomorrow.'),
    ]);
    final translator = LyricsTranslator(
      createClient: () => client,
      cache: () => disk,
    );
    addTearDown(() async {
      translator.close();
      await MediaCache.drain(dir);
      await dir.delete(recursive: true);
    });
    final result = await translator.translate(
      track,
      japanese,
      active: () => true,
    );
    expect(
      result.lines.map((line) => line.time),
      japanese.lines.map((line) => line.time),
    );
    expect(result.lines.first.text, '今日は晴れです。\nIt is sunny today.');
    expect(result.lines[2].text, result.lines.first.text);
    expect(result.lines[3].text, isEmpty);
    expect(result.lines[4].text, 'Good night');
    expect(japanese.lines.first.text, '今日は晴れです。');
    expect(client.requests.single.host, 'translate.googleapis.com');
    expect(client.requests.single.queryParameters['q'], '今日は晴れです。\n明日も歩きます。');
    expect(client.requests.single.queryParameters['sl'], 'auto');
    expect(client.requests.single.queryParameters['tl'], 'en');
    expect(client.requests.single.queryParameters.keys.toSet(), {
      'client',
      'sl',
      'tl',
      'dt',
      'q',
    });
    expect(client.closed, isTrue);
    final offline = LyricsTranslator(
      createClient: () => throw StateError('Must use disk'),
      cache: () => disk,
    );
    addTearDown(offline.close);
    expect(
      (await offline.translate(track, japanese, active: () => true)).plain,
      result.plain,
    );
    // Changed lyric text and another account cannot reuse that translation.
    await expectLater(
      offline.translate(track, Lyrics.parse('新しい歌'), active: () => true),
      throwsA(isA<TranslationFailure>()),
    );
    disk = MediaCache(Directory('${dir.path}/bob'));
    await expectLater(
      offline.translate(track, japanese, active: () => true),
      throwsA(isA<TranslationFailure>()),
    );
  });

  test(
    'custom direction sends Japanese and Bengali to both providers',
    () async {
      final primary = Client([Response([], statusCode: 503)]);
      final secondary = Client([google('নতুন গান')]);
      final clients = [primary, secondary];
      final translator = LyricsTranslator(
        createClient: () => clients.removeAt(0),
      );
      addTearDown(translator.close);
      final source = Lyrics.parse('[00:02]新しい歌');
      final result = await translator.translate(
        track,
        source,
        active: () => true,
        first: TranslationSource.myMemory,
        fallback: TranslationSource.google,
        direction: TranslationDirection.between(
          TranslationLanguage.japanese,
          TranslationLanguage.bengali,
        )!,
      );
      expect(primary.requests.single.queryParameters['langpair'], 'ja|bn');
      expect(secondary.requests.single.queryParameters['sl'], 'ja');
      expect(secondary.requests.single.queryParameters['tl'], 'bn');
      expect(secondary.requests.single.queryParameters['q'], '新しい歌');
      expect(result.lines.single.text, '新しい歌\nনতুন গান');
      expect(result.lines.single.time, source.lines.single.time);
    },
  );

  test('configured MyMemory first falls back to Google and supports English to Japanese', () async {
    final primary = Client([Response([], statusCode: 503)]);
    final secondary = Client([google('こんにちは')]);
    final clients = [primary, secondary];
    final translator = LyricsTranslator(
      createClient: () => clients.removeAt(0),
    );
    addTearDown(translator.close);
    final source = Lyrics.parse('[00:02]Hello');
    expect(
      LyricsTranslator.supports(
        source,
        direction: TranslationDirection.englishJapanese,
      ),
      isTrue,
    );
    final result = await translator.translate(
      track,
      source,
      active: () => true,
      first: TranslationSource.myMemory,
      fallback: TranslationSource.google,
      direction: TranslationDirection.englishJapanese,
    );
    expect(primary.requests.single.host, 'api.mymemory.translated.net');
    expect(primary.requests.single.queryParameters['langpair'], 'en|ja');
    expect(secondary.requests.single.queryParameters['sl'], 'en');
    expect(secondary.requests.single.queryParameters['tl'], 'ja');
    expect(result.lines.single.text, 'Hello\nこんにちは');
    expect(source.lines.single.text, 'Hello');
  });

  test(
    '429 falls back to documented no-key API and decodes entities',
    () async {
      final googleClient = Client([Response([], statusCode: 429)]);
      final fallback = Client([myMemory('It&#39;s sunny.\nWalk &amp; smile.')]);
      final clients = [googleClient, fallback];
      final translator = LyricsTranslator(
        createClient: () => clients.removeAt(0),
      );
      addTearDown(translator.close);
      final result = await translator.translate(
        track,
        japanese,
        active: () => true,
      );
      expect(result.lines.first.text, "今日は晴れです。\nIt's sunny.");
      expect(result.lines[1].text, '明日も歩きます。\nWalk & smile.');
      expect(fallback.requests.single.host, 'api.mymemory.translated.net');
      expect(fallback.requests.single.path, '/get');
      expect(fallback.requests.single.queryParameters['langpair'], 'ja|en');
      expect(
        utf8.encode(fallback.requests.single.queryParameters['q']!).length,
        lessThanOrEqualTo(500),
      );
      expect(googleClient.closed && fallback.closed, isTrue);
    },
  );

  test('quota failures never cache an error or replace originals', () async {
    final dir = await Directory.systemTemp.createTemp('auralis-quota-');
    final clients = [
      Client([Response([], statusCode: 503)]),
      Client([myMemory('LIMIT', quota: true)]),
      Client([google('First\nSecond')]),
    ];
    final translator = LyricsTranslator(
      createClient: () => clients.removeAt(0),
      cache: () => MediaCache(dir),
    );
    addTearDown(() async {
      translator.close();
      await MediaCache.drain(dir);
      await dir.delete(recursive: true);
    });
    await expectLater(
      translator.translate(track, japanese, active: () => true),
      throwsA(isA<TranslationFailure>()),
    );
    expect(await dir.list().length, 0);
    expect(
      (await translator.translate(track, japanese, active: () => true)).plain,
      contains('First'),
    );
    expect(japanese.lines.first.text, '今日は晴れです。');
  });

  test('MyMemory retries merged Japanese lyrics line by line', () async {
    const firstLine = '今日は晴れです。', secondLine = '明日も歩きます。';
    final lyrics = Lyrics.parse(
      '[00:01]$firstLine\n[00:04]$secondLine\n[00:08]$firstLine',
    );
    final clients = [
      Client([myMemory('Combined lines')]),
      Client([myMemory('It is sunny today.')]),
      Client([myMemory('I will walk tomorrow, too.')]),
    ];
    var next = 0;
    final translator = LyricsTranslator(createClient: () => clients[next++]);
    addTearDown(translator.close);
    final result = await translator.translate(
      track,
      lyrics,
      active: () => true,
      first: TranslationSource.myMemory,
      fallback: null,
    );
    expect(
      result.lines.map((line) => line.time),
      lyrics.lines.map((line) => line.time),
    );
    expect(result.lines.first.text, '$firstLine\nIt is sunny today.');
    expect(result.lines.last.text, result.lines.first.text);
    expect(
      clients.map(
        (client) => client.requests.single.queryParameters['langpair'],
      ),
      ['ja|en', 'ja|en', 'ja|en'],
    );
  });

  test(
    'late response after account change is discarded before disk write',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'auralis-late-translation-',
      );
      var disk = MediaCache(Directory('${dir.path}/alice'));
      final client = PendingTranslation();
      final translator = LyricsTranslator(
        createClient: () => client,
        cache: () => disk,
      );
      addTearDown(() async {
        translator.close();
        await MediaCache.drain(dir);
        await dir.delete(recursive: true);
      });
      final pending = translator.translate(track, japanese, active: () => true);
      final expectation = expectLater(
        pending,
        throwsA(isA<TranslationFailure>()),
      );
      while (client.requests.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      disk = MediaCache(Directory('${dir.path}/bob'));
      client.pending.complete(Request(google('First\nSecond')));
      await expectation;
      expect(await dir.list(recursive: true).length, 0);
      expect(client.closed, isTrue);
    },
  );

  test('invalid and oversized responses close clients; unsupported lyrics do not call HTTP', () async {
    final bad = Client([Response(utf8.encode('not JSON'))]);
    final huge = Client([Response(List.filled(256 * 1024 + 1, 32))]);
    final translator = LyricsTranslator(
      createClient: () => bad.requests.isEmpty ? bad : huge,
    );
    addTearDown(translator.close);
    await expectLater(
      translator.translate(track, japanese, active: () => true),
      throwsA(isA<TranslationFailure>()),
    );
    expect(bad.closed && huge.closed, isTrue);
    final none = LyricsTranslator(
      createClient: () => throw StateError('No HTTP'),
    );
    addTearDown(none.close);
    expect(LyricsTranslator.supports(Lyrics.parse('♪ ... 123')), isFalse);
    await expectLater(
      none.translate(track, Lyrics.parse('♪ ... 123'), active: () => true),
      throwsA(isA<TranslationFailure>()),
    );
  });
}
