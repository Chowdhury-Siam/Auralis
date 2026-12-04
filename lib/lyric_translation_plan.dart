import 'lyrics.dart';
import 'models.dart';

// Classify conservatively: a missed match can still be translated, while an
// incorrect match can silently leave a foreign lyric untranslated.
final _letters = RegExp(r'\p{L}', unicode: true);
final _latinWord = RegExp(r"[A-Za-z]+(?:['’][A-Za-z]+)*");
final _latinPhrase = RegExp(
  r"[A-Za-z]+(?:['’][A-Za-z]+)*(?:[ \t]+[A-Za-z]+(?:['’][A-Za-z]+)*)*[!?.,:;…]*",
);
final _japanese = RegExp(
  r'[\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Han}々ー]',
  unicode: true,
);
final _kana = RegExp(
  r'[\p{Script=Hiragana}\p{Script=Katakana}]',
  unicode: true,
);
final _stamps = RegExp(
  r'\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\]|<\d{1,3}:\d{2}(?:[.:]\d{1,3})?>',
);
final _annotation = RegExp(
  r'^\s*(?:\[[a-z]+:.*\]|\[(?:intro|outro|chorus|verse|bridge|interlude|instrumental|refrain|hook|pre-chorus)(?:[ \t]+\d+)?\])\s*$',
  caseSensitive: false,
);
final _edge = RegExp(r'^\s+|\s+$');
final _adjoiningLatinLetter = RegExp(r'\p{Script=Latin}|\p{M}', unicode: true);
final _decorative = RegExp(r'^[\s\p{P}\p{S}0-9ーｰ]+$', unicode: true);
final _foreignMarks = RegExp(r'[¿¡\p{M}]', unicode: true);

final _englishGrammar =
    '''
a an the i you he she it we they me my your his her our their us them this that
these those who what when where why how to is am are was were be been being
will shall would should could can may might must do does did don't doesn't didn't
isn't aren't wasn't weren't ain't i'm you're he's she's it's we're they're i'll
you'll we'll i'd you'd i've you've we've haven't hasn't hadn't can't couldn't
won't wouldn't let let's and or but if then so because with without from for of
in on at by as about into than too not no yes all any some each every just gonna
wanna gotta
'''
        .split(RegExp(r'\s+'))
        .toSet();

final _englishWords =
    '''
always again alone alive alright away after before above below across along
anything anymore anyone anywhere another ahead back bad beat beautiful believe
better big blue body break breathe bright broken bring burn call care carry
catch change chase close cold come coming crazy cry dancing dark darkness dawn
day days dead deep desire die down dream dreams dreaming each easy end endless
enough escape ever everything eyes face fall falling far fast fear feel feeling
fight find fire fly forever forget forgiven free freedom friend friends found
game get gift give giving go going gone good goodbye great grow happy hard hear
heart hearts heaven hell hello hey here hero hide high hold home hope hurt keep
kind kiss know last late laugh lay leave left life light like listen little
live living lonely long look lose loss lost loud love lovely lover loving lucky
make maybe mean meet memories memory mind miss moment moon more morning move
much music name near need never new next nice night nights nothing now oh old
once one only open over pain paradise peace people place please power promise
rain ready real reason remember rest return right rise road rock roll run running
sad safe save say saying sea see seeing shine shooting show side silence sing
singing sky sleep slow smile snow somebody someday someone something sometimes
somewhere song songs soul sound speak stand star stars stay step still stop
storm strong summer sun sunshine sweet take talk tears tell thank thanks there
thing think through time times today together tomorrow tonight touch true truth
try under until up wake walk walking want warm watch water way well whatever
whenever while whole wide wild wind wish within wonder wonderful word words
world wrong yeah year yesterday yet young yourself
baby darling lightning thunder miracles extraordinary melodies melody echo echoes
silhouette shadows shadow rainbow colours colors brave dancing dance moonlight
sunrise sunset heartbeat english lyrics original freedom promises fallin
closer stronger harder forevermore awake secret secrets goodbye softly silently
cute sorry myself ourselves yours mine own best cherish unreasonable things
'''
        .split(RegExp(r'\s+'))
        .toSet();

// These stems are used only for English interjections inside Japanese lyrics.
const _extraEnglishStems = {
  'survive',
  'wander',
  'glow',
  'bloom',
  'melt',
  'drift',
};
final _shortKanji = RegExp(r'^\p{Script=Han}{1,10}\p{P}*$', unicode: true);

bool _englishInflection(String word) {
  final suffix = word.endsWith('ing')
      ? 3
      : word.endsWith('ed')
      ? 2
      : 0;
  if (suffix == 0 || word.length - suffix < 3) return false;
  final stem = word.substring(0, word.length - suffix);
  bool known(String value) =>
      _englishWords.contains(value) || _extraEnglishStems.contains(value);
  return known(stem) ||
      known('${stem}e') ||
      (stem.length > 3 &&
          stem[stem.length - 1] == stem[stem.length - 2] &&
          known(stem.substring(0, stem.length - 1)));
}

final _romanizedJapanese =
    '''
aishiteru anata arigatou arigato ashita boku bokura daijoubu daisuki demo desu
doko doushite eien ganbatte gomen hajimete hajimari hikari hitori itsuka jibun
kanashii kaze kimi kirei kiseki kokoro konbanwa konnichiwa kotoba kurai madamada
mou namae nande nani negai nemurenai nihon ningen omoi omou onegai oshiete
owari sayonara sekai shiawase shinjite shiranai shizuka sora subete suki sumimasen
tada takaramono tasukete teganai tokidoki tomodachi tomoni tsuki utsukushii utau
wakaranai wakatta wasurenai watashi watashitachi yami yoake yoru yume zutto kikoeru koe genki ichido aitai
'''
        .split(RegExp(r'\s+'))
        .toSet();

const _foreignWords = {
  'amor',
  'amore',
  'hola',
  'bonjour',
  'bonsoir',
  'mundo',
  'monde',
  'guten',
  'morgen',
  'ciao',
  'grazie',
  'merci',
  'siento',
  'bailar',
  'besame',
  'amour',
  "t'aime",
  "c'est",
  'aime',
  'ailleurs',
  'immer',
  'heute',
};

const _englishPairSignals = {
  'i',
  'you',
  'he',
  'she',
  'we',
  'they',
  'my',
  'your',
  'our',
  'their',
  'me',
  'myself',
  'yourself',
  'the',
  'with',
  'from',
  'what',
  'where',
  'how',
};

bool _english(
  String text, {
  bool pairedWithJapanese = false,
  bool allowInflections = false,
}) {
  if (_foreignMarks.hasMatch(text)) return false;
  final words = _latinWord
      .allMatches(text.toLowerCase().replaceAll('’', "'"))
      .map((match) => match[0]!)
      .toList();
  if (words.isEmpty ||
      words.any(
        (word) =>
            _romanizedJapanese.contains(word) || _foreignWords.contains(word),
      )) {
    return false;
  }
  final remainder = text.replaceAll(_latinWord, '');
  if (_letters.hasMatch(remainder)) return false;
  // A standalone Latin line at the same timestamp as Japanese lyrics can
  // contain unfamiliar words. Sentence markers are enough in that context.
  if (pairedWithJapanese &&
      words.length >= 2 &&
      words.any(
        (word) =>
            _englishPairSignals.contains(word) ||
            (word.contains("'") && _englishGrammar.contains(word)),
      )) {
    return true;
  }
  bool known(String word) =>
      _englishGrammar.contains(word) ||
      _englishWords.contains(word) ||
      (allowInflections &&
          (_extraEnglishStems.contains(word) || _englishInflection(word))) ||
      (word.length > 3 &&
          word.endsWith('s') &&
          _englishWords.contains(word.substring(0, word.length - 1)));
  if (words.every(known)) return true;
  final signals = words.where(_englishGrammar.contains).length;
  final recognizable = words.where(known).length;
  // Let context identify unfamiliar English nouns and slang in a phrase.
  return signals >= 2 && recognizable * 2 >= words.length ||
      signals == 1 && recognizable >= 3 && recognizable == words.length - 1;
}

LyricLine _cleanSyncedCue(LyricLine cue) {
  if (!cue.text.contains('\n')) return cue;
  final items = cue.text.split('\n');
  final japanese = items.indexWhere(_japanese.hasMatch);
  if (japanese < 0 || items.lastIndexWhere(_japanese.hasMatch) != japanese) {
    return cue;
  }
  final english = [
    for (var i = japanese + 1; i < items.length; i++)
      if (_english(items[i], pairedWithJapanese: true)) i,
  ];
  if (english.length < 2) return cue;

  List<String> words(String line) => _latinWord
      .allMatches(line.toLowerCase().replaceAll('’', "'"))
      .map((match) => match[0]!)
      .toList();
  bool sameTranslation(List<String> first, List<String> second) {
    if (first.join(' ') == second.join(' ')) return true;
    final a = first.toSet(), b = second.toSet();
    final common = a.intersection(b).length;
    final shorter = a.length < b.length ? a.length : b.length;
    if (shorter <= 3) {
      return common == shorter && (a.length - b.length).abs() <= 1;
    }
    return common >= 3 && common / shorter >= .55;
  }

  // Older builds inserted extra translations just before the saved one.
  // Keep the last wording, and keep distinct lines of a multiline translation.
  final duplicates = <int>{};
  final saved = words(items[english.last]);
  for (final index in english.take(english.length - 1)) {
    if (sameTranslation(words(items[index]), saved)) duplicates.add(index);
  }
  if (duplicates.isEmpty) return cue;
  return LyricLine(
    cue.time,
    [
      for (final (index, item) in items.indexed)
        if (!duplicates.contains(index)) item,
    ].join('\n'),
  );
}

Lyrics cleanSyncedLyricTranslations(Lyrics source) {
  if (source.lines.isEmpty) return source;
  final lines = source.lines.map(_cleanSyncedCue).toList();
  if (lines.indexed.every(
    (entry) => identical(entry.$2, source.lines[entry.$1]),
  )) {
    return source;
  }
  return Lyrics(
    source.online &&
            source.plain != source.lines.map((line) => line.text).join('\n')
        ? source.plain
        : lines.map((line) => line.text).join('\n'),
    lines,
    instrumental: source.instrumental,
    online: source.online,
    embedded: source.embedded,
    imported: source.imported,
    edited: source.edited,
    provider: source.provider,
  );
}

enum _InlineEnglish { strict, contextual, inflected }

typedef LyricPiece = ({String text, String? context, String? mixedLine});

class LyricTranslationPlan {
  factory LyricTranslationPlan(Lyrics source, TranslationDirection direction) {
    final plans = _plans[source] ??= {};
    if (plans[direction] case final cached?) return cached;
    if (plans.length >= 4) plans.remove(plans.keys.first);
    return plans[direction] = LyricTranslationPlan._(source, direction);
  }

  static final _plans =
      Expando<Map<TranslationDirection, LyricTranslationPlan>>();

  LyricTranslationPlan._(
    Lyrics source,
    this.direction, {
    _InlineEnglish inlineEnglish = _InlineEnglish.inflected,
  }) : rows = source.lines.isEmpty
           ? source.plain.split('\n')
           : source.lines.map((line) => line.text).toList() {
    final paired = _pairedRows(source);
    hasPairedRows = paired.isNotEmpty;
    for (final (index, row) in rows.indexed) {
      final lines = <List<({String literal, LyricPiece? piece})>>[];
      _plan.add(lines);
      for (final line in row.split('\n')) {
        final parts = paired.contains(index)
            ? [(literal: line, piece: null)]
            : _line(line, inlineEnglish: inlineEnglish);
        lines.add(parts);
        for (final part in parts) {
          if (part.piece case final piece?) {
            _pieces.add(piece);
            if (direction.to.isEnglish &&
                piece.mixedLine != null &&
                _shortKanji.hasMatch(piece.text) &&
                _hasJapaneseContext(index)) {
              _shortJapanesePieces.add(piece);
            }
          }
        }
      }
    }
  }

  final TranslationDirection direction;
  final List<String> rows;
  late final bool hasPairedRows;
  final _pieces = <LyricPiece>{};
  final _plan = <List<List<({String literal, LyricPiece? piece})>>>[];
  Iterable<LyricPiece> get pieces => _pieces;
  final _shortJapanesePieces = <LyricPiece>{};
  bool _expandedInlineEnglish = false;
  bool _expandedInflections = false;

  String get cacheVersion {
    final base = hasPairedRows ? 'smart-v3' : 'smart-v1';
    if (_expandedInflections) return '$base-inflected';
    return _expandedInlineEnglish ? '$base-inline' : base;
  }

  Iterable<LyricTranslationPlan> previousPlans(Lyrics source) sync* {
    if (_expandedInflections) {
      final contextual = LyricTranslationPlan._(
        source,
        direction,
        inlineEnglish: _InlineEnglish.contextual,
      );
      yield contextual;
      if (!contextual._expandedInlineEnglish) return;
    } else if (!_expandedInlineEnglish) {
      return;
    }
    yield LyricTranslationPlan._(
      source,
      direction,
      inlineEnglish: _InlineEnglish.strict,
    );
  }

  bool hasJapaneseHint(LyricPiece piece) =>
      _shortJapanesePieces.contains(piece);

  bool _hasJapaneseContext(int index) {
    if (direction.from == TranslationLanguage.japanese) return true;
    if (!direction.isAutomatic) return false;
    // A few nearby cues can disambiguate kanji that are also used in Chinese.
    final start = index > 2 ? index - 2 : 0;
    final end = index + 3 < rows.length ? index + 3 : rows.length;
    for (var i = start; i < end; i++) {
      if (_kana.hasMatch(rows[i])) return true;
    }
    return false;
  }

  bool get modifiesClipboard =>
      _pieces.length != rows.length ||
      !_pieces
          .map((piece) => piece.text)
          .indexed
          .every((entry) => rows[entry.$1] == entry.$2);

  RegExp get _japaneseTarget =>
      direction.from.deepLSource == 'ZH' ||
          direction.from == TranslationLanguage.cantonese
      ? _kana
      : _japanese;

  Set<int> _pairedRows(Lyrics source) {
    bool targetLine(String line) => direction.to.isEnglish
        ? _english(line)
        : direction.to == TranslationLanguage.japanese &&
              _japaneseTarget.hasMatch(line) &&
              !_latinWord.hasMatch(line);
    bool sourceLine(String line) =>
        !targetLine(line) && _line(line).any((part) => part.piece != null);

    if (source.lines.isNotEmpty) {
      // Auralis writes an original line and its translation at the same time.
      final paired = <int>{};
      for (final (index, row) in rows.indexed) {
        if (!row.contains('\n')) continue;
        final lines = row.split('\n');
        final japanesePair =
            direction.to.isEnglish &&
            lines.any(_japanese.hasMatch) &&
            lines.any((line) => _english(line, pairedWithJapanese: true));
        if (japanesePair || (lines.any(targetLine) && lines.any(sourceLine))) {
          paired.add(index);
        }
      }
      // One isolated bilingual cue in online lyrics can be an ad-lib.
      return source.embedded || source.imported || paired.length >= 2
          ? paired
          : const {};
    }

    // Untimed exports alternate languages. A lone English lyric in a song
    // is insufficient evidence that the preceding line has a translation.
    final nonempty = [
      for (final (index, row) in rows.indexed)
        if (row.trim().isNotEmpty) index,
    ];
    final paired = <int>{};
    var previous = -3;
    for (var i = 0; i + 1 < nonempty.length; i++) {
      if (!targetLine(rows[nonempty[i + 1]]) ||
          !sourceLine(rows[nonempty[i]])) {
        continue;
      }
      if (previous == i - 2) {
        paired.add(nonempty[previous]);
        paired.add(nonempty[i]);
      }
      if (source.embedded && nonempty.length == 2) paired.add(nonempty[i]);
      previous = i;
    }
    return paired;
  }

  List<({String literal, LyricPiece? piece})> _line(
    String original, {
    _InlineEnglish inlineEnglish = _InlineEnglish.strict,
  }) {
    final line = original.replaceAll(_stamps, '');
    if (_annotation.hasMatch(line) ||
        !_letters.hasMatch(line) ||
        _decorative.hasMatch(line) ||
        direction.to.isEnglish && _english(line)) {
      return [(literal: original, piece: null)];
    }
    final japaneseContext =
        inlineEnglish != _InlineEnglish.strict &&
        direction.to.isEnglish &&
        _japanese.hasMatch(line);
    final protected = direction.to.isEnglish
        ? _latinPhrase.allMatches(line).where((match) {
            // Don't protect the ASCII prefix of a word such as cafés.
            final before = line.substring(0, match.start);
            final after = line.substring(match.end);

            if ((after.isNotEmpty &&
                    _adjoiningLatinLetter.hasMatch(after[0])) ||
                (before.isNotEmpty &&
                    _adjoiningLatinLetter.hasMatch(
                      before[before.length - 1],
                    ))) {
              return false;
            }
            final phrase = match[0]!;
            if (_english(phrase)) return true;
            if (!japaneseContext) return false;
            if (_english(phrase, pairedWithJapanese: true)) {
              _expandedInlineEnglish = true;
              return true;
            }
            if (inlineEnglish == _InlineEnglish.inflected &&
                _english(phrase, allowInflections: true)) {
              _expandedInflections = true;
              return true;
            }
            return false;
          }).toList()
        : direction.to == TranslationLanguage.japanese
        ? _japaneseTarget.allMatches(line).toList()
        : const <RegExpMatch>[];
    final parts = <({String literal, LyricPiece? piece})>[];
    final gaps = <String>[
      for (var i = 0; i <= protected.length; i++)
        line.substring(
          i == 0 ? 0 : protected[i - 1].end,
          i == protected.length ? line.length : protected[i].start,
        ),
    ];
    // DeepL can use the remaining source fragments as context without sending
    // any protected target-language wording.
    final context = gaps
        .where(_letters.hasMatch)
        .map((gap) => gap.trim())
        .join('\n');
    for (var i = 0; i < gaps.length; i++) {
      final gap = gaps[i];
      final core = gap.trim();
      if (_letters.hasMatch(core) &&
          (!direction.from.isEnglish || _latinWord.hasMatch(core))) {
        final start = gap.indexOf(core);
        parts.add((literal: gap.substring(0, start), piece: null));
        parts.add((
          literal: '',
          piece: (
            text: core,
            context: protected.isEmpty || core == context ? null : context,
            mixedLine: protected.isEmpty ? null : line,
          ),
        ));
        parts.add((literal: gap.substring(start + core.length), piece: null));
      } else {
        parts.add((literal: gap, piece: null));
      }
      if (i < protected.length) {
        parts.add((literal: protected[i][0]!, piece: null));
      }
    }
    return parts;
  }

  List<String> assemble(Map<LyricPiece, String> translations) => [
    for (final (index, lines) in _plan.indexed)
      if (!lines.any((parts) => parts.any((part) => part.piece != null)))
        ''
      else
        [
          for (final (lineIndex, parts) in lines.indexed)
            if (!parts.any((part) => part.piece != null))
              rows[index].split('\n')[lineIndex]
            else
              _render(parts, translations),
        ].join('\n'),
  ];

  String _render(
    List<({String literal, LyricPiece? piece})> parts,
    Map<LyricPiece, String> translations,
  ) {
    final output = StringBuffer();
    String last = '';
    for (final part in parts) {
      final text = part.piece == null
          ? part.literal
          : translations[part.piece]!;
      if (text.isEmpty) continue;
      if (direction.to.isEnglish &&
          last.isNotEmpty &&
          _latinWord.hasMatch(last[last.length - 1]) &&
          _latinWord.hasMatch(text[0])) {
        output.write(' ');
      }
      output.write(text);
      last = text;
    }
    return output.toString().replaceAll(_edge, '');
  }

  // Existing complete, whole-line caches remain reusable. For an old mixed
  // line, only a new segmented translation can guarantee the protected text.
  List<String>? useLegacy(List<String> saved) {
    if (saved.length != rows.length) return null;
    final result = <String>[];
    for (final (index, lines) in _plan.indexed) {
      final work = lines.expand((parts) => parts).where((p) => p.piece != null);
      if (work.isEmpty) {
        result.add('');
      } else if (lines.length == 1 &&
          work.length == 1 &&
          work.first.piece!.text == rows[index] &&
          saved[index].trim().isNotEmpty) {
        result.add(saved[index]);
      } else {
        return null;
      }
    }
    return result;
  }

  String expandBrowserResult(Lyrics source, String pasted) {
    final result = pasted
        .split(RegExp(r'\r\n?|\n'))
        .where((line) => line.trim().isNotEmpty)
        .toList();
    if (result.length != pieces.length) {
      throw FormatException(
        'Keep one translated line for each of the ${pieces.length} copied lines.',
      );
    }
    final translated = assemble({
      for (final (index, piece) in pieces.indexed) piece: result[index].trim(),
    });
    final complete = [
      for (final (index, row) in rows.indexed)
        translated[index].isEmpty ? row : translated[index],
    ];
    return Lyrics(complete.join('\n'), [
      for (final (index, line) in source.lines.indexed)
        LyricLine(line.time, complete[index]),
    ]).timestampedText;
  }
}
