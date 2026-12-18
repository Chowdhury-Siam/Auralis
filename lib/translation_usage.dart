import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'models.dart';
import 'storage.dart';

typedef TranslationCounts = ({
  int submittedCharacters,
  int requests,
  int translatedSegments,
});

const emptyTranslationCounts = (
  submittedCharacters: 0,
  requests: 0,
  translatedSegments: 0,
);

TranslationCounts translationCountsFromJson(Object? value) {
  int count(String name) {
    final raw = value is Map ? value[name] : null;
    return raw is int && raw >= 0 ? raw : 0;
  }

  return (
    submittedCharacters: count('submittedCharacters'),
    requests: count('requests'),
    translatedSegments: count('translatedSegments'),
  );
}

Map<String, int> translationCountsToJson(TranslationCounts counts) => {
  'submittedCharacters': counts.submittedCharacters,
  'requests': counts.requests,
  'translatedSegments': counts.translatedSegments,
};

class TranslationUsage extends ChangeNotifier {
  TranslationUsage([this.file]);

  final File? file;
  final _counts = <TranslationSource, TranslationCounts>{};
  Future<void>? _loading;
  Future<void> _writes = Future.value();
  bool _closed = false;

  TranslationCounts operator [](TranslationSource provider) =>
      _counts[provider] ?? emptyTranslationCounts;

  Future<void> load() => _loading ??= _read();

  Future<void> _read() async {
    try {
      final storage = file;
      if (storage == null || !await storage.exists()) return;
      final data = jsonDecode(await storage.readAsString());
      if (_closed || data is! Map) return;
      for (final provider in TranslationSource.values) {
        _counts[provider] = translationCountsFromJson(data[provider.name]);
      }
      notifyListeners();
    } catch (_) {
      // A damaged counter file cannot prevent translation.
    }
  }

  Future<void> record(
    TranslationSource provider, {
    required int characters,
    required int segments,
  }) async {
    await load();
    if (_closed) return;
    final previous = this[provider];
    _counts[provider] = (
      submittedCharacters: previous.submittedCharacters + characters,
      requests: previous.requests + 1,
      translatedSegments: previous.translatedSegments + segments,
    );
    notifyListeners();
    final storage = file;
    if (storage == null) return;
    final values = <String, Object>{
      for (final entry in _counts.entries)
        entry.key.name: translationCountsToJson(entry.value),
    };
    await (_writes = _writes.then((_) async {
      try {
        await atomicWrite(storage, utf8.encode(jsonEncode(values)));
      } on FileSystemException {
        // Keep the in-memory count and retry the next time usage changes.
      }
    }));
  }

  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }
}
