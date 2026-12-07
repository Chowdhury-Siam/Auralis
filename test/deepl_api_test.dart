import 'dart:convert';
import 'dart:io';

import 'package:auralis/app.dart';
import 'package:auralis/deepl_api.dart';
import 'package:auralis/deepl_settings_view.dart';
import 'package:auralis/lyrics.dart';
import 'package:auralis/lyrics_translation.dart';
import 'package:auralis/media_cache.dart';
import 'package:auralis/models.dart';
import 'package:auralis/player.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';
import 'lyrics_translation_test.dart' show google, track;
import 'updater_test.dart' show Client, Headers, Request, Response;

const personal = 'fake-personal-key:fx';
const work = 'fake-project-key:fx';

class DeepLRequest extends Request {
  DeepLRequest(super.response);
  final _headers = DeepLHeaders();
  int _length = -1;
  @override
  DeepLHeaders get headers => _headers;
  @override
  int get contentLength => _length;
  @override
  set contentLength(int value) => _length = value;
  final body = <int>[];

  @override
  void add(List<int> data) => body.addAll(data);

  Map<String, dynamic> get json =>
      jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
}

class DeepLHeaders extends Headers {
  ContentType? _type;
  @override
  ContentType? get contentType => _type;
  @override
  set contentType(ContentType? value) => _type = value;
}

class DeepLClient extends Client {
  DeepLClient(super.responses);
  final calls = <({Uri uri, bool post, DeepLRequest request})>[];

  Future<HttpClientRequest> _make(Uri uri, bool post) async {
    final request = DeepLRequest(responses.removeAt(0) as Response);
    calls.add((uri: uri, post: post, request: request));
    return request;
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) => _make(url, false);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => _make(url, true);
}

Response reply(Object data) => Response(utf8.encode(jsonEncode(data)));
Response usage(int used, {int limit = 500000}) =>
    reply({'character_count': used, 'character_limit': limit});
Response translations(Iterable<String> lines, {int? billed}) => reply({
  'translations': [
    for (final line in lines) {'text': line, 'billed_characters': ?billed},
  ],
});

void main() {
  test('DeepL uses base source codes and preserves target variants', () async {
    final client = DeepLClient([
      usage(0),
      translations(['Ola'], billed: 2),
    ]);
    final api = DeepLApi(MemoryVault(), createClient: () => client);
    addTearDown(api.dispose);
    await api.add('Personal', personal);
    await api.translate(
      ['你好'],
      TranslationDirection.between(
        TranslationLanguage.traditionalChinese,
        TranslationLanguage.brazilianPortuguese,
      )!,
      active: () => true,
    );
    expect(client.calls.last.request.json['source_lang'], 'ZH');
    expect(client.calls.last.request.json['target_lang'], 'PT-BR');
  });

  test('saves named keys, selects the active key and keeps its usage across restarts', () async {
    final vault = MemoryVault();
    final client = DeepLClient([
      usage(1600),
      usage(10800),
      translations(['星'], billed: 3),
      usage(1800),
      usage(11000),
    ]);
    final api = DeepLApi(vault, createClient: () => client);
    addTearDown(api.dispose);
    await api.add('Personal', '  $personal ');
    final personalId = api.keys.single.id;
    await api.add('Project', work);
    final workId = api.keys.last.id;
    expect(api.selectedId, personalId);
    await api.select(workId);
    final translated = await api.translate(
      ['Star'],
      TranslationDirection.englishJapanese,
      active: () => true,
    );
    expect(translated, ['星']);
    final call = client.calls[2];
    expect(call.uri.path, '/v2/translate');
    expect(call.uri.hasQuery, isFalse);
    expect(call.request.headers.value('Authorization'), 'DeepL-Auth-Key $work');
    expect(call.request.headers.contentType, ContentType.json);
    expect(call.request.json, {
      'text': ['Star'],
      'target_lang': 'JA',
      'source_lang': 'EN',
      'show_billed_characters': true,
    });
    expect(api.keys.map((key) => key.deviceCharacters), [0, 3]);
    expect(api.keys.last.counts, (
      submittedCharacters: 4,
      requests: 1,
      translatedSegments: 1,
    ));
    expect(api.keys.map((key) => key.quota!.used), [1600, 10803]);
    await api.refreshUsage();
    expect(api.keys.map((key) => key.quota!.used), [1800, 11000]);
    expect(
      client.calls.every((call) => call.uri.host == 'api-free.deepl.com'),
      isTrue,
    );
    expect(client.calls.every((call) => !call.request.followRedirects), isTrue);

    final restarted = DeepLApi(vault, createClient: () => client);
    addTearDown(restarted.dispose);
    await restarted.load();
    expect(restarted.selectedId, workId);
    expect(restarted.keys.map((key) => key.label), ['Personal', 'Project']);
    expect(restarted.keys.map((key) => key.deviceCharacters), [0, 3]);
    expect(restarted.keys.last.counts, api.keys.last.counts);
    await restarted.remove(workId);
    expect(restarted.selectedId, personalId);
  });

  test(
    'DeepL skips target text and protects English even in the context field',
    () async {
      final client = DeepLClient([
        usage(0),
        translations(['In my dreams', 'I will be there']),
      ]);
      final api = DeepLApi(MemoryVault(), createClient: () => client);
      addTearDown(api.dispose);
      await api.add('Personal', personal);
      final translator = LyricsTranslator(deepL: api);
      addTearDown(translator.close);
      final source = Lyrics.parse(
        '[00:01]夢の中で I love cheese そばにいる\n[00:02]I will always love you',
      );
      final result = await translator.translate(
        track,
        source,
        active: () => true,
        first: TranslationSource.deepL,
        fallback: null,
      );
      final body = client.calls.singleWhere((call) => call.post).request.json;
      expect(body['text'], ['夢の中で', 'そばにいる']);
      final context = body['context'] as String;
      expect(context, contains('夢の中で'));
      expect(context, isNot(contains('I love cheese')));
      expect(context, isNot(contains('I will always love you')));
      expect(
        result.lines.first.text,
        endsWith('In my dreams I love cheese I will be there'),
      );
      expect(result.lines.last.text, 'I will always love you');
      final billed = '夢の中でそばにいる'.runes.length;
      expect(api.keys.single.deviceCharacters, billed);
      expect(
        api.keys.single.counts.submittedCharacters,
        billed + context.runes.length,
      );
      expect(api.keys.single.counts.translatedSegments, 2);
    },
  );

  test('DeepL receives a Japanese source hint for short mixed cues', () async {
    final client = DeepLClient([
      usage(0),
      translations(['I open my eyes', 'I love you']),
      translations(['On the edge']),
    ]);
    final api = DeepLApi(MemoryVault(), createClient: () => client);
    addTearDown(api.dispose);
    await api.add('Personal', personal);
    final translator = LyricsTranslator(deepL: api);
    addTearDown(translator.close);
    final result = await translator.translate(
      track,
      Lyrics.parse('[00:31]目を開いて\n[00:33]境目 surviving\n[00:35]我愛你'),
      active: () => true,
      first: TranslationSource.deepL,
      fallback: null,
    );
    final posts = client.calls.where((call) => call.post).toList();
    expect(posts.first.request.json['text'], ['目を開いて', '我愛你']);
    expect(posts.first.request.json.containsKey('source_lang'), isFalse);
    expect(posts.last.request.json['text'], ['境目']);
    expect(posts.last.request.json['source_lang'], 'JA');
    expect(result.lines[1].text, '境目 surviving\nOn the edge surviving');
  });

  test(
    'known quota and HTTP 429 stop new DeepL requests for the active key',
    () async {
      final client = DeepLClient([
        usage(0, limit: 2),
        usage(0, limit: 100),
        Response([], statusCode: 429),
        translations(['Translated']),
      ]);
      final api = DeepLApi(MemoryVault(), createClient: () => client);
      addTearDown(api.dispose);
      await api.add('Small', personal);
      await api.add('Project', work);
      Future<List<String>> translate(List<String> text) => api.translate(
        text,
        TranslationDirection.japaneseEnglish,
        active: () => true,
      );
      final failure = throwsA(isA<DeepLApiFailure>());
      await expectLater(translate(['三文字']), failure);
      expect(client.calls.length, 2);
      await expectLater(translate(['歌']), failure);
      await expectLater(translate(['夢']), failure);
      expect(client.calls.length, 3);
      expect(api.keys.first.counts.requests, 1);
      expect(api.keys.first.counts.submittedCharacters, 1);
      expect(api.keys.first.counts.translatedSegments, 0);
      await api.select(api.keys.last.id);
      expect(await translate(['夢']), ['Translated']);
      expect(api.keys.last.counts.translatedSegments, 1);
    },
  );

  test('partial results survive a provider failure and retry sends only the remaining line', () async {
    final cache = MediaCache(
      await Directory.systemTemp.createTemp('auralis-partial-'),
    );
    addTearDown(() => cache.directory!.delete(recursive: true));
    final lyrics = Lyrics.parse(
      [for (var i = 0; i < 51; i++) '[00:${i.toString().padLeft(2, '0')}]歌$i']
          .join('\n'),
    );
    final client = DeepLClient([
      usage(0),
      translations([for (var i = 0; i < 50; i++) 'Song $i']),
      Response([], statusCode: 503),
      translations(['Song 50']),
    ]);
    final api = DeepLApi(MemoryVault(), createClient: () => client);
    addTearDown(api.dispose);
    final translator = LyricsTranslator(deepL: api, cache: () => cache);
    addTearDown(translator.close);
    await api.add('Personal', personal);
    Future<Lyrics> translate() => translator.translate(
      track,
      lyrics,
      active: () => true,
      first: TranslationSource.deepL,
      fallback: null,
    );
    await expectLater(translate(), throwsA(isA<TranslationFailure>()));
    final result = await translate();
    expect(result.lines.last.text, '歌50\nSong 50');
    expect(
      client.calls
          .where((call) => call.post)
          .map((call) => (call.request.json['text'] as List).length),
      [50, 1, 1],
    );
  });

  test(
    'only saves verified Free keys and rejects duplicates and keys beyond ten',
    () async {
      final client = DeepLClient([
        Response([], statusCode: 403),
        for (var i = 0; i < 10; i++) usage(i),
      ]);
      final api = DeepLApi(MemoryVault(), createClient: () => client);
      addTearDown(api.dispose);
      final fails = throwsA(isA<DeepLApiFailure>());
      await expectLater(api.add('Wrong plan', 'fake-paid-project'), fails);
      await expectLater(api.add('Rejected', work), fails);
      expect(api.keys, isEmpty);
      for (var i = 0; i < 10; i++) {
        await api.add('Account $i', 'fake-account-key-$i:fx');
        if (i == 0) {
          await expectLater(
            api.add('Same key', 'fake-account-key-0:fx'),
            fails,
          );
        }
      }
      await expectLater(api.add('Extra', personal), fails);
      expect(api.keys.length, 10);
      expect(client.calls.length, 11);
    },
  );

  test('DeepL batches distinct lyric lines and only falls back for unfinished lines', () async {
    final lines = [for (var i = 0; i < 51; i++) '歌$i'];
    final apiHttp = DeepLClient([
      usage(20),
      translations([for (var i = 0; i < 50; i++) 'Lyric $i']),
      Response([], statusCode: 456),
    ]);
    final api = DeepLApi(MemoryVault(), createClient: () => apiHttp);
    addTearDown(api.dispose);
    await api.add('Personal', personal);
    final legacy = Client([google('Lyric 50')]);
    final translator = LyricsTranslator(deepL: api, createClient: () => legacy);
    addTearDown(translator.close);
    final original = Lyrics.parse(
      [
        for (var i = 0; i < lines.length; i++)
          '[00:${i.toString().padLeft(2, '0')}]${lines[i]}',
        '[00:55]${lines.first}',
      ].join('\n'),
    );
    final translation = await translator.translate(
      track,
      original,
      first: TranslationSource.deepL,
      fallback: TranslationSource.google,
      active: () => true,
    );
    final posts = apiHttp.calls.where((call) => call.post).toList();
    expect(posts.first.request.json['text'], lines.take(50));
    expect(posts.first.request.json['target_lang'], 'EN-US');
    expect(posts.first.request.json.containsKey('source_lang'), isFalse);
    expect(posts.last.request.json['text'], [lines[50]]);
    expect(legacy.requests.single.queryParameters['q'], lines[50]);
    expect(
      translation.lines.map((line) => line.time),
      original.lines.map((line) => line.time),
    );
    expect(translation.lines.first.text, '${lines.first}\nLyric 0');
    expect(translation.lines[50].text, '${lines.last}\nLyric 50');
    expect(translation.lines.last.text, translation.lines.first.text);
    expect(
      api.keys.single.deviceCharacters,
      lines.take(50).fold(0, (sum, line) => sum + line.runes.length),
    );
  });

  testWidgets(
    'lyrics settings let users add a masked key and check its quota',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy((_) async => {}),
        MemorySettings(),
      );
      final telegram = TelegramService(
        Directory('unused'),
        MemoryVault(),
        transport: FakeTd(),
      );
      final http = DeepLClient([usage(400), usage(800)]);
      final api = DeepLApi(MemoryVault(), createClient: () => http);
      addTearDown(player.shutdown);
      addTearDown(telegram.shutdown);
      addTearDown(api.dispose);
      await tester.pumpWidget(
        AuralisApp(player: player, telegram: telegram, deepL: api),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Library'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Settings').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Lyrics & translation'));
      await tester.pumpAndSettle();
      final direction = find.text('Direction');
      await tester.ensureVisible(direction);
      await tester.tap(direction);
      await tester.pumpAndSettle();
      expect(find.text('Translation direction'), findsOneWidget);
      final dialog = find.descendant(
        of: find.byType(Dialog),
        matching: find.byWidgetPredicate(
          (widget) => widget is Material && widget.type == MaterialType.card,
        ),
      );
      expect(tester.getRect(dialog).center.dx, closeTo(195, 1));
      expect(tester.getRect(dialog).center.dy, closeTo(422, 1));

      final search = find.byKey(const ValueKey('translation-language-search'));
      await tester.enterText(search, 'French (Canadian)');
      tester.view.viewInsets = const FakeViewPadding(bottom: 500);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.getRect(dialog).bottom, lessThanOrEqualTo(344));
      expect(
        find.byKey(const ValueKey('translation-language-fr-ca')).hitTestable(),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Cancel'));
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(
        player.settings.translationDirection,
        TranslationDirection.japaneseEnglish,
      );

      await tester.ensureVisible(find.text('DeepL API keys'));
      await tester.tap(find.text('DeepL API keys'));
      await tester.pumpAndSettle();
      expect(find.text('Add your first API key'), findsOneWidget);
      await tester.tap(find.text('Add key'));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      await tester.enterText(fields.first, 'Personal');
      await tester.enterText(fields.last, personal);
      expect(tester.widget<TextField>(fields.last).obscureText, isTrue);
      await tester.tap(find.text('Save key'));
      await tester.pumpAndSettle();
      expect(find.text('Personal'), findsOneWidget);
      expect(find.text('Active key'), findsOneWidget);
      expect(
        find.text('400 of 500,000 account characters used'),
        findsOneWidget,
      );
      expect(find.text(personal), findsNothing);
      await tester.tap(find.byTooltip('Refresh account usage'));
      await tester.pumpAndSettle();
      expect(
        find.text('800 of 500,000 account characters used'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'DeepL settings center their cards and keep key switching and removal reachable',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final http = DeepLClient([
        usage(800),
        usage(2400),
        usage(900),
        usage(2500),
      ]);
      final api = DeepLApi(MemoryVault(), createClient: () => http);
      addTearDown(api.dispose);
      await api.add('Personal', personal);
      await api.add('Project', work);
      final personalId = api.keys.first.id;
      final projectId = api.keys.last.id;
      await tester.pumpWidget(MaterialApp(home: DeepLSettingsView(api: api)));
      await tester.pumpAndSettle();
      final header = tester.getRect(
        find.byKey(const ValueKey('deepl-page-header')),
      );
      expect(header.center.dx, 640);
      expect(header.width, lessThan(960));
      final personalCard = find.byKey(ValueKey(('deepl-key-card', personalId)));
      final account = find.descendant(
        of: personalCard,
        matching: find.text('Account quota'),
      );
      final device = find.descendant(
        of: personalCard,
        matching: find.text('Usage on this device'),
      );
      expect(tester.getTopLeft(account).dy, tester.getTopLeft(device).dy);
      expect(
        tester.getTopLeft(account).dx,
        lessThan(tester.getTopLeft(device).dx),
      );

      final useKey = find.widgetWithText(FilledButton, 'Use key');
      await Scrollable.ensureVisible(tester.element(useKey), alignment: 0.5);
      await tester.pumpAndSettle();
      await tester.tap(useKey);
      await tester.pumpAndSettle();
      expect(api.selectedId, projectId);
      final remove = find.byTooltip('Remove Personal');
      await Scrollable.ensureVisible(tester.element(remove), alignment: 0.5);
      await tester.pumpAndSettle();
      await tester.tap(remove);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove key'));
      await tester.pumpAndSettle();
      expect(api.keys.map((key) => key.id), [projectId]);

      tester.view.physicalSize = const Size(340, 510);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      await tester.pumpAndSettle();
      final stackedDevice = find.text('Usage on this device');
      await tester.scrollUntilVisible(stackedDevice, 180);
      expect(
        tester.getTopLeft(stackedDevice).dy,
        greaterThan(tester.getTopLeft(find.text('Account quota')).dy),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
