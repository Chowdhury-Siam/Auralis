import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'deepl_api.dart';
import 'lyrics.dart';
import 'media_cache.dart';
import 'models.dart';

class TranslationFailure implements Exception {
  const TranslationFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Cached bilingual lyrics. Source text and timestamps are always retained.
class LyricsTranslator {
  LyricsTranslator({
    HttpClient Function()? createClient,
    this.cache,
    this.localCache,
    this.deepL,
  })
    : _createClient = createClient ?? HttpClient.new;
  final HttpClient Function() _createClient;
  final MediaCache Function()? cache;
  final MediaCache? localCache;
  final DeepLApi? deepL;
  final _clients = <HttpClient>{};
  bool _closed = false;
  static final _japanese = RegExp(r'[\u3040-\u30ff\u3400-\u9fff\uff66-\uff9f]');
  static final _kana = RegExp(r'[\u3040-\u30ff\uff66-\uff9f]');
  static final _english = RegExp(r'[A-Za-z]');
  static final _letters = RegExp(r'\p{L}', unicode: true);
  static bool _needsTranslation(String text, TranslationDirection direction) =>
      direction == TranslationDirection.japaneseEnglish
      // ASCII-only French, Spanish, etc. cannot be ruled out as English locally.
      // Let the provider detect the language; identical output is not duplicated.
      ? _letters.hasMatch(text)
      : _english.hasMatch(text) && !_japanese.hasMatch(text);
  static bool supports(
    Lyrics lyrics, {
    TranslationDirection direction = TranslationDirection.japaneseEnglish,
  }) =>
      !lyrics.instrumental &&
      (_needsTranslation(lyrics.plain, direction) ||
          lyrics.lines.any((line) => _needsTranslation(line.text, direction)));

  Future<Lyrics> translate(
    Track track,
    Lyrics source, {
    required bool Function() active,
    TranslationSource first = TranslationSource.google,
    TranslationSource? fallback = TranslationSource.myMemory,
    TranslationDirection direction = TranslationDirection.japaneseEnglish,
  }) async {
    final elapsed = Stopwatch()..start();
    MediaCache? cacheForTrack() =>
        track.localUri == null ? cache?.call() : localCache ?? cache?.call();
    final disk = cacheForTrack();
    final scope = disk?.directory?.path;
    void check() {
      if (_closed || !active() || cacheForTrack()?.directory?.path != scope) {
        throw const TranslationFailure('Translation cancelled.');
      }
      if (elapsed.elapsed > const Duration(seconds: 90)) {
        throw const TranslationFailure(
          'Translation took too long. Please try again later.',
        );
      }
    }

    check();
    final rows = source.lines.isEmpty
        ? source.plain.split('\n')
        : source.lines.map((line) => line.text).toList();
    final fingerprint = sha256
        .convert(
          utf8.encode(
            jsonEncode([
              direction == TranslationDirection.japaneseEnglish
                  ? 'free-auto-en-v2'
                  : 'free-en-ja-v1',
              if (first != TranslationSource.google ||
                  fallback != TranslationSource.myMemory)
                [first.name, fallback?.name],
              source.plain,
              for (final line in source.lines)
                [line.time.inMilliseconds, line.text],
            ]),
          ),
        )
        .toString();
    final kind = 'translation-${direction.target}-$fingerprint';
    final bytes = await disk?.read(track, kind, 2 * 1024 * 1024);
    check();
    if (bytes != null) {
      try {
        final saved = jsonDecode(utf8.decode(bytes));
        if (saved is List &&
            saved.length == rows.length &&
            saved.every((v) => v is String && v.length <= 16000)) {
          return _bilingual(source, rows, saved.cast<String>());
        }
      } catch (_) {
        // A damaged cache is retried online without changing the original.
      }
    }
    final parts = rows
        .expand((row) => row.split('\n'))
        .toSet()
        .where((row) => _needsTranslation(row, direction))
        .toList();
    if (parts.isEmpty) {
      throw const TranslationFailure(
        'No lyrics in the selected source language to translate.',
      );
    }
    final providers = [
      first,
      if (fallback != null && fallback != first) fallback,
    ];
    if (parts.length > 500 ||
        parts.fold<int>(0, (n, s) => n + s.length) > 20000 ||
        (!providers.contains(TranslationSource.deepL) &&
            parts.any((s) => utf8.encode(s).length > 480))) {
      throw const TranslationFailure(
        'These lyrics are too long for the free translator.',
      );
    }
    final translated = <String, String>{};
    // Keep each request below MyMemory's documented 500-byte limit. Deduplicate
    // repeated choruses, and preserve alignment rather than guessing timestamps.
    final batches = <List<String>>[];
    var batch = <String>[];
    for (final part in parts) {
      if (batch.isNotEmpty &&
          utf8.encode([...batch, part].join('\n')).length > 480) {
        batches.add(batch);
        batch = [];
      }
      batch.add(part);
    }
    if (batch.isNotEmpty) batches.add(batch);
    final unavailable = <TranslationSource>{};
    TranslationFailure? deepLFailure;
    for (final batch in batches) {
      check();
      var pending = batch
          .where((line) => !translated.containsKey(line))
          .toList();
      if (pending.isEmpty) continue;
      List<String>? output;
      for (final provider in providers) {
        if (unavailable.contains(provider)) continue;
        if (provider == TranslationSource.deepL) {
          try {
            final api = deepL;
            if (api == null) {
              throw const DeepLApiFailure(
                'Add a DeepL API Free key in Lyrics & translation settings.',
              );
            }
            final remaining = parts
                .where((line) => !translated.containsKey(line))
                .toList();
            for (
              var offset = 0;
              offset < remaining.length;
              offset += DeepLApi.maxTexts
            ) {
              final group = remaining
                  .skip(offset)
                  .take(DeepLApi.maxTexts)
                  .toList();
              check();
              final result = await api.translate(
                group,
                direction,
                active: () {
                  check();
                  return true;
                },
              );
              check();
              for (var i = 0; i < group.length; i++) {
                translated[group[i]] = result[i];
              }
            }
          } on DeepLApiFailure catch (error) {
            check();
            deepLFailure = TranslationFailure(error.message);
            unavailable.add(provider);
          }
          pending = batch
              .where((line) => !translated.containsKey(line))
              .toList();
          if (pending.isEmpty) break;
          continue;
        }
        if (provider == TranslationSource.myMemory &&
            utf8.encode(pending.join('\n')).length > 480) {
          continue;
        }
        try {
          final result = await _translateBatch(pending, provider, direction);
          check();
          if (result == null) {
            unavailable.add(provider);
            continue;
          }
          output = _aligned(result, pending.length);
          if (output == null && pending.length > 1) {
            // Providers can merge lines even when every phrase translated.
            // Reissue by line so repeated choruses and timestamps stay aligned.
            final lines = <String>[];
            for (var i = 0; i < pending.length; i += 3) {
              final group = await Future.wait(
                pending
                    .skip(i)
                    .take(3)
                    .map(
                      (line) => _translateBatch(
                        [line],
                        provider,
                        direction,
                        japaneseContext: pending.any(_kana.hasMatch),
                      ),
                    ),
              );
              check();
              if (group.any((line) => line == null || line.trim().isEmpty)) {
                break;
              }
              lines.addAll(
                group.cast<String>().map(
                  (line) => line.trim().replaceAll(RegExp(r'[\r\n]+'), ' '),
                ),
              );
            }
            if (lines.length == pending.length &&
                lines.every((line) => line.length <= 16000)) {
              output = lines;
            }
          }
        } catch (_) {
          check();
          unavailable.add(provider);
        }
        if (output != null) break;
      }
      if (pending.isEmpty) continue;
      if (output == null) {
        throw deepLFailure ??
            const TranslationFailure(
              'Translation services could not finish this song. Try again later or switch translators in Settings.',
            );
      }
      for (var i = 0; i < pending.length; i++) {
        translated[pending[i]] = output[i];
      }
      if (batches.length > 1) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
    check();
    final result = [
      for (final row in rows)
        row.split('\n').map((part) => translated[part] ?? '').join('\n').trim(),
    ];
    final encoded = utf8.encode(jsonEncode(result));
    if (encoded.length > 2 * 1024 * 1024) {
      throw const TranslationFailure('The translation is too large.');
    }
    if (deepLFailure == null || first != TranslationSource.deepL) {
      await disk?.write(track, kind, encoded);
    }
    check();
    return _bilingual(source, rows, result);
  }

  Future<String?> _translateBatch(
    List<String> lines,
    TranslationSource provider,
    TranslationDirection direction, {
    bool japaneseContext = false,
  }) async {
    final text = lines.join('\n');
    if (provider == TranslationSource.google) {
      final data = await _request(
        Uri.https('translate.googleapis.com', '/translate_a/single', {
          'client': 'gtx',
          'sl': direction.source,
          'tl': direction.target,
          'dt': 't',
          'q': text,
        }),
      );
      if (data is! List || data.isEmpty || data[0] is! List) return null;
      final segments = data[0] as List;
      if (!segments.every((v) => v is List && v.isNotEmpty && v[0] is String)) {
        return null;
      }
      return segments.map((v) => v[0] as String).join();
    }
    final source = direction.source != 'auto'
        ? direction.source
        : _kana.hasMatch(text) || (japaneseContext && _japanese.hasMatch(text))
        ? 'ja'
        : 'autodetect';
    final data = await _request(
      Uri.https('api.mymemory.translated.net', '/get', {
        'q': text,
        'langpair': '$source|${direction.target}',
        'mt': '1',
      }),
    );
    if (data is! Map ||
        data['quotaFinished'] == true ||
        '${data['responseStatus']}' != '200') {
      return null;
    }
    final result = data['responseData'];
    return result is Map && result['translatedText'] is String
        ? _decodeEntities(result['translatedText'] as String)
        : null;
  }

  static List<String>? _aligned(String text, int count) {
    final lines = text.replaceAll('\r\n', '\n').trim().split('\n');
    if (lines.length != count ||
        lines.any((s) => s.trim().isEmpty || s.length > 16000)) {
      return null;
    }
    return lines.map((s) => s.trim()).toList();
  }

  static String _decodeEntities(String text) => text.replaceAllMapped(
    RegExp(r'&(#x[0-9a-fA-F]+|#[0-9]+|amp|quot|apos|lt|gt);'),
    (match) {
      final value = match[1]!;
      const named = {
        'amp': '&',
        'quot': '"',
        'apos': "'",
        'lt': '<',
        'gt': '>',
      };
      if (named.containsKey(value)) return named[value]!;
      final code = value.startsWith('#x')
          ? int.tryParse(value.substring(2), radix: 16)
          : int.tryParse(value.substring(1));
      return code != null &&
              code > 0 &&
              code <= 0x10ffff &&
              !(code >= 0xd800 && code <= 0xdfff)
          ? String.fromCharCode(code)
          : match[0]!;
    },
  );

  static Lyrics _bilingual(
    Lyrics source,
    List<String> rows,
    List<String> translated,
  ) {
    final combined = [
      for (var i = 0; i < rows.length; i++)
        translated[i].isEmpty || translated[i] == rows[i]
            ? rows[i]
            : '${rows[i]}\n${translated[i]}',
    ];
    return Lyrics(
      combined.join('\n'),
      [
        for (var i = 0; i < source.lines.length; i++)
          LyricLine(source.lines[i].time, combined[i]),
      ],
      online: source.online,
      embedded: source.embedded,
      imported: source.imported,
    );
  }

  Future<dynamic> _request(Uri uri) async {
    final client = _createClient();
    _clients.add(client);
    client.connectionTimeout = const Duration(seconds: 8);
    try {
      return await (() async {
        final request = await client.getUrl(uri);
        request.followRedirects = false;
        request.headers.set('Accept', 'application/json');
        final response = await request.close();
        if (response.statusCode != 200) {
          throw const TranslationFailure(
            'The free translator is busy. Try again later.',
          );
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response) {
          if (bytes.length + chunk.length > 256 * 1024) {
            throw const TranslationFailure(
              'The translation response is too large.',
            );
          }
          bytes.add(chunk);
        }
        return jsonDecode(utf8.decode(bytes.takeBytes()));
      })().timeout(const Duration(seconds: 15));
    } on TranslationFailure {
      rethrow;
    } catch (_) {
      throw const TranslationFailure(
        'Could not translate. Check your connection and try again.',
      );
    } finally {
      _clients.remove(client);
      client.close(force: true);
    }
  }

  void close() {
    _closed = true;
    for (final client in _clients) {
      client.close(force: true);
    }
    _clients.clear();
  }
}
