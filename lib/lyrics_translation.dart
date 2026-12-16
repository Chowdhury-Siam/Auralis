import 'native/core.dart' show ApplicationJobs, ApplicationJobKind;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'deepl_api.dart';
import 'json_processing.dart';
import 'lyrics.dart';
import 'lyrics_added_translation.dart';
import 'lyric_translation_plan.dart';
import 'media_cache.dart';
import 'library_content.dart';
import 'models.dart';
import 'translation_usage.dart';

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
    this.jobs,
    this.cache,
    this.portable,
    this.localCache,
    this.deepL,
    this.usage,
  }) : _createClient = createClient ?? HttpClient.new;
  final HttpClient Function() _createClient;
  final ApplicationJobs? jobs;
  final MediaCache Function()? cache;
  final PortableContent? portable;
  final MediaCache? localCache;
  final DeepLApi? deepL;
  final TranslationUsage? usage;
  final _clients = <HttpClient>{};
  final _jobs =
      <Object, ({Set<bool Function()> readers, Future<Lyrics> result})>{};
  bool _closed = false;
  int _generation = 0;
  final _unavailableUntil = <TranslationSource, DateTime>{};
  static final _japanese = RegExp(r'[\u3040-\u30ff\u3400-\u9fff\uff66-\uff9f]');
  static final _kana = RegExp(r'[\u3040-\u30ff\uff66-\uff9f]');
  static const _cacheLimit = 2 * 1024 * 1024;

  static bool supports(
    Lyrics lyrics, {
    TranslationDirection direction = TranslationDirection.japaneseEnglish,
  }) =>
      !lyrics.instrumental &&
      LyricTranslationPlan(lyrics, direction).pieces.isNotEmpty;

  static bool supportsAutomatic(
    Lyrics lyrics, {
    TranslationDirection direction = TranslationDirection.japaneseEnglish,
  }) {
    if (lyrics.instrumental || lyrics.edited) return false;
    final plan = LyricTranslationPlan(lyrics, direction);
    if (plan.pieces.isEmpty) return false;
    if (!lyrics.embedded) return true;
    // Older Auralis uploads lack the marker. Recognize the embedded pairs
    // made with the old default even after the user changes languages.
    return !plan.hasPairedRows &&
        (direction == TranslationDirection.japaneseEnglish ||
            !LyricTranslationPlan(
              lyrics,
              TranslationDirection.japaneseEnglish,
            ).hasPairedRows);
  }

  Future<Lyrics> translate(
    Track track,
    Lyrics source, {
    required bool Function() active,
    TranslationSource first = TranslationSource.google,
    TranslationSource? fallback = TranslationSource.myMemory,
    TranslationDirection direction = TranslationDirection.japaneseEnglish,
  }) async {
    if (_closed || !active()) {
      throw const TranslationFailure('Translation cancelled.');
    }
    if (source.instrumental) {
      throw const TranslationFailure('There are no lyrics to translate.');
    }
    MediaCache? cacheForTrack() =>
        track.localUri == null ? cache?.call() : localCache ?? cache?.call();
    final disk = cacheForTrack();
    final scope = disk?.directory?.absolute.path;
    final syncScope = portable?.settings.syncState['scope'];
    final plan = LyricTranslationPlan(source, direction);
    if (plan.pieces.isEmpty) {
      if (plan.rows.any(
        (row) => RegExp(r'\p{L}', unicode: true).hasMatch(row),
      )) {
        return source;
      }
      throw const TranslationFailure(
        'No lyrics in the selected source language to translate.',
      );
    }
    final generation = _generation;
    final keyLookup = _cacheFingerprint(plan.cacheVersion, [
      first.name,
      fallback?.name,
      direction.name,
    ], source);
    final fingerprint = keyLookup is String ? keyLookup : await keyLookup;
    if (_closed ||
        generation != _generation ||
        !active() ||
        portable?.settings.syncState['scope'] != syncScope ||
        cacheForTrack()?.directory?.absolute.path != scope) {
      throw const TranslationFailure('Translation cancelled.');
    }
    final key = (
      scope,
      disk?.key(track) ?? track.id,
      fingerprint,
      source.online,
      source.embedded,
      source.imported,
      source.provider,
      syncScope,
    );
    if (_jobs[key] case final pending?) {
      pending.readers.add(active);
      return pending.result;
    }
    final readers = {active};
    final elapsed = Stopwatch()..start();
    void check() {
      if (_closed ||
          generation != _generation ||
          !readers.any((reader) => reader()) ||
          portable?.settings.syncState['scope'] != syncScope ||
          cacheForTrack()?.directory?.absolute.path != scope) {
        throw const TranslationFailure('Translation cancelled.');
      }
      if (elapsed.elapsed > const Duration(seconds: 90)) {
        throw const TranslationFailure(
          'Translation took too long. Please try again later.',
        );
      }
    }

    late final Future<Lyrics> job;
    job =
        _translateSong(
          track,
          source,
          plan,
          disk,
          key.$3,
          first,
          fallback,
          check,
        ).whenComplete(() {
          if (identical(_jobs[key]?.result, job)) _jobs.remove(key);
        });
    _jobs[key] = (readers: readers, result: job);
    return job;
  }

  static FutureOr<String> _cacheFingerprint(
    String version,
    List<Object?> config,
    Lyrics source,
  ) => source.lines.length >= 128 || source.plain.length >= 16384
      ? Isolate.run(() => _fingerprint(version, config, source))
      : _fingerprint(version, config, source);

  static String _fingerprint(
    String version,
    List<Object?> config,
    Lyrics source,
  ) => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            version,
            ...config,
            source.plain,
            for (final line in source.lines)
              [line.time.inMilliseconds, line.text],
          ]),
        ),
      )
      .toString();

  Future<Lyrics> _translateSong(
    Track track,
    Lyrics source,
    LyricTranslationPlan plan,
    MediaCache? disk,
    String fingerprint,
    TranslationSource first,
    TranslationSource? fallback,
    void Function() check,
  ) async {
    final direction = plan.direction;
    final parts = plan.pieces.toList();
    final kind = 'translation-${direction.target}-$fingerprint';
    final translated = <LyricPiece, String>{};
    final echoed = <LyricPiece, String>{};
    void accept(LyricPiece piece, String result) {
      if (direction.to.isEnglish &&
          piece.mixedLine != null &&
          (_kana.hasMatch(piece.text) || plan.hasJapaneseHint(piece)) &&
          result.trim() == piece.text) {
        // Language detection can echo a short fragment unchanged.
        echoed[piece] = piece.text;
      } else {
        translated[piece] = result;
      }
    }

    String? contentId(String name) =>
        portable?.trackKey('translation', track, variant: name);

    Future<List<Object?>?> read(String name, int length) async {
      final id = contentId(name);
      final shared = id == null ? null : await portable?.read(id);
      final bytes = shared ?? await disk?.read(track, name, _cacheLimit);
      check();
      if (bytes == null) return null;
      dynamic saved;
      try {
        saved = await decodeJsonBytes(bytes);
      } catch (_) {
        // A damaged cache is retried without changing the original.
        return null;
      }
      check();
      if (saved is List &&
          saved.length == length &&
          saved.every(
            (value) =>
                value == null || value is String && value.length <= 16000,
          )) {
        if (id != null && shared == null && portable?.revision(id) == null) {
          await portable?.write(id, bytes);
          check();
        }
        return saved;
      }
      return null;
    }

    void restore(List<Object?> saved, List<LyricPiece> order) {
      for (final (index, value) in saved.indexed) {
        final piece = order[index];
        if (value is String &&
            value.trim().isNotEmpty &&
            plan.pieces.contains(piece)) {
          accept(piece, value);
        }
      }
    }

    final saved = await read(kind, parts.length);
    if (saved != null) {
      restore(saved, parts);
    } else if (disk != null) {
      for (final earlier in plan.previousPlans(source)) {
        final order = earlier.pieces.toList();
        final previousKey = await _cacheFingerprint(earlier.cacheVersion, [
          first.name,
          fallback?.name,
          direction.name,
        ], source);
        final previous = await read(
          'translation-${direction.target}-$previousKey',
          order.length,
        );
        if (previous == null) continue;
        restore(previous, order);
        break;
      }
    }
    if (saved == null &&
        translated.isEmpty &&
        disk != null &&
        (direction == TranslationDirection.japaneseEnglish ||
            direction == TranslationDirection.englishJapanese)) {
      final legacy = _fingerprint(
        direction.target == 'en' ? 'free-auto-en-v2' : 'free-en-ja-v1',
        [
          if (first != TranslationSource.google ||
              fallback != TranslationSource.myMemory)
            [first.name, fallback?.name],
        ],
        source,
      );
      final previous = await read(
        'translation-${direction.target}-$legacy',
        plan.rows.length,
      );
      if (previous != null && previous.every((value) => value is String)) {
        final aligned = plan.useLegacy(previous.cast<String>());
        if (aligned != null) return _bilingual(source, plan.rows, aligned);
      }
    }

    final providers = [
      first,
      if (fallback != null && fallback != first) fallback,
    ];
    if (parts.length > 500 ||
        parts.fold<int>(0, (n, piece) => n + piece.text.length) > 20000) {
      throw const TranslationFailure(
        'These lyrics are too long for the translator.',
      );
    }
    final initialCount = translated.length;
    TranslationFailure? providerFailure;
    try {
      for (final provider in providers) {
        final pending = parts
            .where((piece) => !translated.containsKey(piece))
            .toList();
        if (pending.isEmpty) break;
        try {
          if (provider == TranslationSource.deepL) {
            final api = deepL;
            if (api == null) {
              throw const DeepLApiFailure(
                'Add a DeepL API Free key in Lyrics & translation settings.',
              );
            }
            await api.load();
            final keyId = api.selectedId;
            for (final (batch, requestDirection) in _providerBatches(
              pending,
              provider,
              plan,
            )) {
              check();
              final context = _deepLContext(batch, parts);
              final result = await api.translate(
                batch.map((piece) => piece.text).toList(),
                requestDirection,
                keyId: keyId,
                context: context,
                active: () {
                  check();
                  return true;
                },
              );
              check();
              for (final (i, piece) in batch.indexed) {
                accept(piece, result[i]);
              }
            }
          } else {
            for (final (batch, requestDirection) in _providerBatches(
              pending,
              provider,
              plan,
            )) {
              check();
              final lines = batch.map((piece) => piece.text).toList();
              final sourceHint = requestDirection == direction
                  ? null
                  : requestDirection.source;
              final result = await _translateBatch(
                lines,
                provider,
                direction,
                sourceHint: sourceHint,
              );
              check();
              if (result == null) {
                throw const TranslationFailure(
                  'The translator returned an incomplete response.',
                );
              }
              final aligned = _aligned(result, lines.length);
              if (aligned != null) {
                for (final (i, piece) in batch.indexed) {
                  accept(piece, aligned[i]);
                }
                continue;
              }
              if (batch.length == 1 &&
                  result.trim().isNotEmpty &&
                  result.length <= 16000) {
                accept(
                  batch.single,
                  result.trim().replaceAll(RegExp(r'[\r\n]+'), ' '),
                );
                continue;
              }
              // A provider may merge multiple lyric lines. Retry by line
              // rather than shifting a translation to the wrong timestamp.
              if (batch.length > 1) {
                final japaneseContext = lines.any(_kana.hasMatch);
                for (final piece in batch) {
                  check();
                  final line = await _translateBatch(
                    [piece.text],
                    provider,
                    direction,
                    sourceHint: sourceHint,
                    japaneseContext: japaneseContext,
                  );
                  check();
                  if (line == null ||
                      line.trim().isEmpty ||
                      line.length > 16000) {
                    break;
                  }
                  accept(
                    piece,
                    line.trim().replaceAll(RegExp(r'[\r\n]+'), ' '),
                  );
                }
              }
              if (batch.any(
                (piece) =>
                    !translated.containsKey(piece) &&
                    !echoed.containsKey(piece),
              )) {
                throw const TranslationFailure(
                  'The translator could not align the lyric lines.',
                );
              }
            }
          }
        } on DeepLApiFailure catch (error) {
          check();
          providerFailure = TranslationFailure(error.message);
        } on TranslationFailure catch (error) {
          check();
          providerFailure ??= error;
        }
      }
    } finally {
      if (translated.length > initialCount) {
        check();
        final bytes = utf8.encode(
          jsonEncode([for (final piece in parts) translated[piece]]),
        );
        if (bytes.length <= _cacheLimit) {
          final id = contentId(kind);
          if (id != null) await portable?.write(id, bytes);
          await disk?.write(track, kind, bytes);
        }
      }
    }
    check();
    if (parts.any(
      (piece) => !translated.containsKey(piece) && !echoed.containsKey(piece),
    )) {
      throw providerFailure ??
          const TranslationFailure(
            'Translation services could not finish this song. Try again later or switch translators in Settings.',
          );
    }
    return _bilingual(
      source,
      plan.rows,
      plan.assemble({...echoed, ...translated}),
    );
  }

  Iterable<(List<LyricPiece>, TranslationDirection)> _providerBatches(
    List<LyricPiece> pending,
    TranslationSource provider,
    LyricTranslationPlan plan,
  ) sync* {
    final direction = plan.direction;
    if (!direction.isAutomatic || !pending.any(plan.hasJapaneseHint)) {
      for (final batch in _batches(pending, provider)) {
        yield (batch, direction);
      }
      return;
    }
    final japanese = TranslationDirection.between(
      TranslationLanguage.japanese,
      direction.to,
    )!;
    for (final batch in _batches(
      pending.where((piece) => !plan.hasJapaneseHint(piece)),
      provider,
    )) {
      yield (batch, direction);
    }
    for (final batch in _batches(
      pending.where(plan.hasJapaneseHint),
      provider,
    )) {
      yield (batch, japanese);
    }
  }

  Iterable<List<LyricPiece>> _batches(
    Iterable<LyricPiece> pending,
    TranslationSource provider,
  ) sync* {
    final pieces = pending.toList(growable: false);
    final lengths = [
      for (final piece in pieces)
        switch (provider) {
          TranslationSource.deepL => utf8.encode(jsonEncode(piece.text)).length,
          TranslationSource.google => Uri.encodeQueryComponent(
            piece.text,
          ).length,
          TranslationSource.myMemory => utf8.encode(piece.text).length,
        },
    ];
    final wire = switch (provider) {
      TranslationSource.deepL => 'deep_l',
      TranslationSource.google => 'google',
      TranslationSource.myMemory => 'my_memory',
    };
    if (jobs?.translationBatches(wire, lengths)?['batches']
        case final List batches) {
      for (final indices in batches.cast<List>()) {
        yield [for (final index in indices.cast<int>()) pieces[index]];
      }
      return;
    }
    var batch = <LyricPiece>[];
    var size = 0;
    for (final (index, piece) in pieces.indexed) {
      final bytes = lengths[index];
      final limit = switch (provider) {
        TranslationSource.deepL => 112 * 1024,
        TranslationSource.google => 5800,
        TranslationSource.myMemory => 480,
      };
      if (bytes > limit) continue; // Another configured provider can take it.
      if (batch.isNotEmpty &&
          (batch.length == DeepLApi.maxTexts || size + bytes + 3 > limit)) {
        yield batch;
        batch = [];
        size = 0;
      }
      batch.add(piece);
      size += bytes + 3;
    }
    if (batch.isNotEmpty) yield batch;
  }

  static String? _deepLContext(List<LyricPiece> batch, List<LyricPiece> song) {
    final context = <String>{for (final piece in batch) ?piece.context};
    // DeepL translates each text independently. Include adjacent source text
    // as context for a small group, excluding target-language lines entirely.
    if (batch.length > 1) {
      final start = song.indexOf(batch.first);
      final end = song.indexOf(batch.last);
      for (final piece in song.sublist(
        start > 0 ? start - 1 : start,
        end + 1 < song.length ? end + 2 : end + 1,
      )) {
        context.add(piece.text);
      }
    }
    final result = context.join('\n');
    return result.isEmpty
        ? null
        : String.fromCharCodes(result.runes.take(1200));
  }

  Future<String?> _translateBatch(
    List<String> lines,
    TranslationSource provider,
    TranslationDirection direction, {
    String? sourceHint,
    bool japaneseContext = false,
  }) async {
    if (_unavailableUntil[provider]?.isAfter(DateTime.now()) == true) {
      throw TranslationFailure(
        '${provider.label} is temporarily rate limited. Try again shortly.',
      );
    }
    final text = lines.join('\n');
    final source =
        sourceHint ??
        (!direction.isAutomatic
            ? direction.source
            : _kana.hasMatch(text) ||
                  (japaneseContext && _japanese.hasMatch(text))
            ? 'ja'
            : 'autodetect');
    final google = provider == TranslationSource.google;
    final uri = google
        ? Uri.https('translate.googleapis.com', '/translate_a/single', {
            'client': 'gtx',
            'sl': sourceHint ?? direction.from.googleSource,
            'tl': direction.to.googleCode,
            'dt': 't',
            'q': text,
          })
        : Uri.https('api.mymemory.translated.net', '/get', {
            'q': text,
            'langpair': '$source|${direction.target}',
            'mt': '1',
          });
    var submitted = false;
    String? result;
    try {
      final data = await _request(
        uri,
        onSubmit: () => submitted = true,
        onStatus: (status) {
          if (status == 429) {
            _unavailableUntil[provider] = DateTime.now().add(
              const Duration(seconds: 30),
            );
          }
        },
      );
      if (google) {
        if (data is! List || data.isEmpty || data[0] is! List) return null;
        final segments = data[0] as List;
        if (!segments.every(
          (v) => v is List && v.isNotEmpty && v[0] is String,
        )) {
          return null;
        }
        return result = segments.map((v) => v[0] as String).join();
      }
      if (data is! Map) return null;
      if (data['quotaFinished'] == true) {
        _unavailableUntil[provider] = DateTime.now().add(
          const Duration(minutes: 5),
        );
        return null;
      }
      if ('${data['responseStatus']}' != '200') return null;
      final payload = data['responseData'];
      if (payload is! Map || payload['translatedText'] is! String) return null;
      return result = _decodeEntities(payload['translatedText'] as String);
    } finally {
      if (submitted) {
        final output = result;
        await usage?.record(
          provider,
          characters: text.runes.length,
          segments:
              output != null &&
                  (_aligned(output, lines.length) != null ||
                      lines.length == 1 &&
                          output.trim().isNotEmpty &&
                          output.length <= 16000)
              ? lines.length
              : 0,
        );
      }
    }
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
        combineBilingualLyricRow(rows[i], translated[i]),
    ];
    return Lyrics(
      combined.join('\n'),
      [
        for (var i = 0; i < source.lines.length; i++)
          source.lines[i].withText(combined[i]),
      ],
      online: source.online,
      embedded: source.embedded,
      imported: source.imported,
      edited: source.edited,
      provider: source.provider,
    );
  }

  Future<dynamic> _request(
    Uri uri, {
    required void Function() onSubmit,
    required void Function(int) onStatus,
  }) async {
    final generation = _generation;
    Future<dynamic> fetch() => _fetch(
      uri, onSubmit: onSubmit, onStatus: onStatus,
    );
    return jobs?.run(
      ApplicationJobKind.translation, fetch,
      active: () => !_closed && generation == _generation,
    ) ?? fetch();
  }

  Future<dynamic> _fetch(
    Uri uri, {
    required void Function() onSubmit,
    required void Function(int) onStatus,
  }) async {
    HttpClient? client;
    try {
      final connection = client = _createClient();
      _clients.add(connection);
      connection.connectionTimeout = const Duration(seconds: 8);
      return await (() async {
        final request = await connection.getUrl(uri);
        request.followRedirects = false;
        request.headers.set('Accept', 'application/json');
        onSubmit();
        final response = await request.close();
        onStatus(response.statusCode);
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
      client?.close(force: true);
    }
  }

  void invalidate() {
    _generation++;
    _jobs.clear();
  }

  void close() {
    _closed = true;
    invalidate();
    for (final client in _clients) {
      client.close(force: true);
    }
    _clients.clear();
  }
}
