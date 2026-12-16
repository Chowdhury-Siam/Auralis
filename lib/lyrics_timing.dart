part of 'lyrics.dart';

const _maxLyricTime = 86400000;
const _lyricLinesLimit = 2000;
final _lyricMetadata = RegExp(r'^\s*\[[a-z]+:.*\]\s*$', caseSensitive: false);
final _lrcStamp = RegExp(r'\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]');
final _inlineStamp = RegExp(r'<(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?>');
final _qrcStamp = RegExp(r'\((\d{1,8}),(\d{1,8})\)');
final _qrcLine = RegExp(r'^\[(\d{1,8}),(\d{1,8})\]');
final _xmlPrefix = RegExp(
  r'^(?:<\?xml\b[^>]*\?>\s*)?(?:<!--.*?-->\s*)*',
  dotAll: true,
);
final _ttmlRoot = RegExp(r'^<(?:[\w.-]+:)?tt(?:[\s>])');

String _stamp(int ms) =>
    '${(ms ~/ 60000).toString().padLeft(2, '0')}:'
    '${(ms ~/ 1000 % 60).toString().padLeft(2, '0')}.'
    '${(ms % 1000).toString().padLeft(3, '0')}';

Iterable<String> _encodeTimedCue(LyricLine line) sync* {
  final stamp = '[${_stamp(line.time.inMilliseconds)}]';
  var offset = 0;
  var index = 0;
  for (final row in line.text.split('\n')) {
    final out = StringBuffer(stamp);
    var cursor = 0;
    final limit = offset + row.length;
    while (index < line.segments.length && line.segments[index].from < limit) {
      final part = line.segments[index++];
      if (part.from < offset || part.to > limit) continue;
      final from = part.from - offset, to = part.to - offset;
      out.write(row.substring(cursor, from));
      out.write('<${_stamp(part.start)}>${row.substring(from, to)}');
      final following = line.segments.elementAtOrNull(index);
      if (part.end case final end?
          when end != following?.start || (following?.from ?? limit) >= limit) {
        out.write('<${_stamp(end)}>');
      }
      cursor = to;
    }
    out.write(row.substring(cursor));
    yield out.toString();
    offset = limit + 1;
  }
}

bool _looksLikeTtml(String text) =>
    _ttmlRoot.hasMatch(text.replaceFirst(_xmlPrefix, ''));

bool _looksLikeQrc(String text) {
  if (!_qrcStamp.hasMatch(text)) return false;
  if (text.startsWith('<')) return text.contains('LyricContent=');
  return text.split('\n').any((row) {
    final value = row.trimLeft();
    final stamp = _lrcStamp.matchAsPrefix(value);
    return _qrcLine.hasMatch(value) ||
        stamp != null && _qrcStamp.matchAsPrefix(value, stamp.end) != null;
  });
}

int? _readStamp(Match stamp) {
  final seconds = int.parse(stamp[2]!);
  if (seconds >= 60) return null;
  return int.parse(stamp[1]!) * 60000 +
      seconds * 1000 +
      int.parse((stamp[3] ?? '').padRight(3, '0'));
}

int _offset(String text) =>
    int.tryParse(
      RegExp(
            r'^\s*\[offset:([+-]?\d+)\]',
            caseSensitive: false,
            multiLine: true,
          ).firstMatch(text)?[1] ??
          '',
    ) ??
    0;

List<String> _lyricRows(String text) {
  final rows = text.split(RegExp(r'\r?\n'));
  if (rows.length > _lyricLinesLimit) {
    throw const FormatException('Too many lyric lines.');
  }
  return rows;
}

List<LyricLine> _groupCues(Iterable<LyricLine> cues) {
  final groups = <Duration, List<LyricLine>>{};
  for (final cue in cues) {
    groups.putIfAbsent(cue.time, () => []).add(cue);
  }
  final times = groups.keys.toList()..sort();
  return [for (final time in times) _mergeCues(time, groups[time]!)];
}

LyricLine _mergeCues(Duration time, List<LyricLine> cues) {
  if (cues.length == 1) return cues.single;
  final text = StringBuffer();
  final segments = <LyricSegment>[];
  for (final (index, cue) in cues.indexed) {
    if (index > 0) text.write('\n');
    final offset = text.length;
    for (final part in cue.segments) {
      if (segments.length == 512) break;
      segments.add((
        from: part.from + offset,
        to: part.to + offset,
        start: part.start,
        end: part.end,
      ));
    }
    text.write(cue.text);
  }
  final raw = text.toString();
  final trimmed = raw.trim();
  final prefix = raw.length - raw.trimLeft().length;
  return LyricLine(
    time,
    trimmed,
    segments: List.unmodifiable([
      for (final part in segments)
        (
          from: part.from - prefix,
          to: part.to - prefix,
          start: part.start,
          end: part.end,
        ),
    ]),
  );
}

class _LyricCueBuilder {
  final text = StringBuffer();
  final _parts = <LyricSegment>[];
  bool endsWithSpace = false;

  void add(String value, {int? start, int? end}) {
    final from = text.length + value.length - value.trimLeft().length;
    final to = text.length + value.trimRight().length;
    text.write(value);
    if (value.isNotEmpty) endsWithSpace = value.endsWith(' ');
    if (start == null ||
        to <= from ||
        _parts.length >= 512 ||
        start < 0 ||
        start >= _maxLyricTime) {
      return;
    }
    _parts.add((
      from: from,
      to: to,
      start: start,
      end: end != null && end > start && end <= _maxLyricTime ? end : null,
    ));
  }

  LyricLine line(int start) {
    final raw = text.toString();
    final clean = raw.trim();
    final prefix = raw.length - raw.trimLeft().length;
    return LyricLine(
      Duration(milliseconds: start.clamp(0, _maxLyricTime)),
      clean,
      segments: List.unmodifiable([
        for (final part in _parts)
          if (part.from >= prefix && part.to - prefix <= clean.length)
            (
              from: part.from - prefix,
              to: part.to - prefix,
              start: part.start,
              end: part.end,
            ),
      ]),
    );
  }
}

List<LyricLine>? _nativeWordTiming(
  String text,
  int offset, {
  bool qrc = false,
}) {
  // The legacy parser handles tiny files and extreme offsets with the exact
  // same integer semantics it used before the FFI path.
  if (text.length < 512 ||
      offset < -_maxLyricTime * 2 ||
      offset > _maxLyricTime * 2) {
    return null;
  }
  return NativeCore.instance?.readLyricTiming(
    text,
    qrc: qrc,
    decode: (data) {
      var position = 0;
      int word() {
        final value = data.getUint32(position, Endian.little);
        position += 4;
        return value;
      }

      final cues = <LyricLine>[];
      const noTime = 0xffffffff;
      while (position < data.lengthInBytes) {
        final count = word(), pieces = word();
        final starts = List.generate(count, (_) => word(), growable: false);
        final parts = List.generate(pieces, (_) {
          final from = word(), to = word(), start = word(), end = word();
          return (text.substring(from, to), start, end);
        }, growable: false);
        for (final start in starts) {
          final shift = qrc ? offset : offset + start - starts.first;
          final cue = _LyricCueBuilder();
          for (final (value, begin, end) in parts) {
            cue.add(
              value,
              start: begin == noTime
                  ? null
                  : (begin + shift).clamp(0, _maxLyricTime),
              end: end == noTime ? null : (end + shift).clamp(0, _maxLyricTime),
            );
          }
          cues.add(cue.line(start + offset));
        }
      }
      return _groupCues(cues);
    },
  );
}

List<LyricLine> _readLrc(String text) {
  final cues = <LyricLine>[];
  final offset = _offset(text);
  if (text.contains('<')) {
    final native = _nativeWordTiming(text, offset);
    if (native != null) return native;
  } else if (text.length >= 512) {
    final native = NativeCore.instance?.scanLrc(
      text,
      (start, line) => LyricLine(
        Duration(milliseconds: (start + offset).clamp(0, _maxLyricTime)),
        line.trim(),
      ),
    );
    if (native != null) return _groupCues(native);
  }
  for (final row in _lyricRows(text)) {
    final source = row.trimLeft();
    final starts = <int>[];
    var cursor = 0;
    while (true) {
      final match = _lrcStamp.matchAsPrefix(source, cursor);
      if (match == null) break;
      if (_readStamp(match) case final time?) starts.add(time);
      cursor = match.end;
      if (starts.length + cues.length > _lyricLinesLimit) {
        throw const FormatException('Too many lyric lines.');
      }
    }
    if (starts.isEmpty) continue;
    final words = source.substring(cursor);
    final tags = _inlineStamp.allMatches(words).take(513).toList();
    if (tags.isEmpty) {
      final plain = words.trim();
      cues.addAll(
        starts.map(
          (start) => LyricLine(
            Duration(milliseconds: (start + offset).clamp(0, _maxLyricTime)),
            plain,
          ),
        ),
      );
      continue;
    }
    for (final start in starts) {
      final cue = _LyricCueBuilder()
        ..add(words.substring(0, tags.firstOrNull?.start ?? words.length));
      final shift = offset + start - starts.first;
      for (final (i, tag) in tags.indexed) {
        final next = tags.elementAtOrNull(i + 1);
        final begin = _readStamp(tag);
        final end = next == null ? null : _readStamp(next);
        cue.add(
          words.substring(tag.end, next?.start ?? words.length),
          start: begin == null ? null : (begin + shift).clamp(0, _maxLyricTime),
          end: end == null ? null : (end + shift).clamp(0, _maxLyricTime),
        );
      }
      cues.add(cue.line(start + offset));
    }
  }
  return _groupCues(cues);
}

XmlDocument _lyricXml(String text) {
  if (RegExp(r'<!DOCTYPE\b', caseSensitive: false).hasMatch(text)) {
    throw const FormatException('Lyrics XML cannot contain a document type.');
  }
  try {
    return XmlDocument.parse(text);
  } on XmlException {
    throw const FormatException('Invalid lyrics XML.');
  }
}

Iterable<XmlElement> _lyricElements(XmlElement root, [int depth = 0]) sync* {
  if (depth > 32) {
    throw const FormatException('Lyrics XML is nested too deeply.');
  }
  yield root;
  for (final child in root.childElements) {
    yield* _lyricElements(child, depth + 1);
  }
}

List<LyricLine> _readQrc(String input) {
  var text = input;
  if (input.startsWith('<')) {
    final document = _lyricXml(input);
    text =
        _lyricElements(document.rootElement)
            .map((element) => element.getAttribute('LyricContent'))
            .whereType<String>()
            .firstOrNull ??
        '';
  }
  final cues = <LyricLine>[];
  final offset = _offset(text);
  final native = _nativeWordTiming(text, offset, qrc: true);
  if (native != null) return native;
  for (final row in _lyricRows(text)) {
    final raw = row.trimLeft();
    final numeric = _qrcLine.matchAsPrefix(raw);
    final clock = _lrcStamp.matchAsPrefix(raw);
    final start = numeric == null
        ? (clock == null ? null : _readStamp(clock))
        : int.parse(numeric[1]!);
    if (start == null) continue;
    final words = raw.substring((numeric ?? clock)!.end);
    final tags = _qrcStamp.allMatches(words).take(513).toList();
    final cue = _LyricCueBuilder();
    var cursor = 0;
    for (final (index, tag) in tags.indexed) {
      final begin = int.parse(tag[1]!) + offset;
      final end = begin + int.parse(tag[2]!);
      final boundary = tags.elementAtOrNull(index + 1)?.start ?? words.length;
      cue.add(
        numeric == null
            ? words.substring(tag.end, boundary)
            : words.substring(cursor, tag.start),
        start: begin.clamp(0, _maxLyricTime),
        end: end.clamp(0, _maxLyricTime),
      );
      cursor = numeric == null ? boundary : tag.end;
    }
    cue.add(words.substring(cursor));
    cues.add(cue.line(start + offset));
  }
  return _groupCues(cues);
}

String? _attribute(XmlElement element, String localName) => element.attributes
    .where((item) => item.name.local == localName)
    .firstOrNull
    ?.value;

final _ttmlClock = RegExp(r'^(?:(\d{1,2}):)?(\d{1,3}):(\d{2})(\.\d+)?$');
final _ttmlOffset = RegExp(r'^(\d+(?:\.\d+)?)(ms|s|m|h)?$');

int? _ttmlTime(String? text) {
  final value = text?.trim();
  if (value == null) return null;
  final clock = _ttmlClock.firstMatch(value);
  final num milliseconds;
  if (clock != null) {
    final seconds = int.parse(clock[3]!);
    if (seconds >= 60) return null;
    milliseconds =
        ((int.parse(clock[1] ?? '0') * 60 + int.parse(clock[2]!)) * 60 +
            seconds +
            double.parse(clock[4] ?? '0')) *
        1000;
  } else {
    final offset = _ttmlOffset.firstMatch(value);
    if (offset == null) return null;
    milliseconds =
        double.parse(offset[1]!) *
        switch (offset[2]) {
          'ms' => 1,
          'h' => 3600000,
          'm' => 60000,
          _ => 1000,
        };
  }
  return milliseconds.isFinite &&
          milliseconds >= 0 &&
          milliseconds <= _maxLyricTime
      ? milliseconds.round()
      : null;
}

typedef _CueTime = ({int start, int? end});

class _TtmlReader {
  _TtmlReader({required this.absolute});
  final bool absolute;

  _CueTime timing(XmlElement element, _CueTime parent) {
    final base = absolute ? 0 : parent.start;
    final begin = _ttmlTime(_attribute(element, 'begin'));
    final start = begin == null ? parent.start : base + begin;
    final end = _ttmlTime(_attribute(element, 'end'));
    final duration = _ttmlTime(_attribute(element, 'dur'));
    return (
      start: start,
      end: end != null
          ? base + end
          : duration != null && duration > 0
          ? start + duration
          : parent.end,
    );
  }

  String? role(XmlElement node) =>
      _attribute(node, 'role')?.trim().toLowerCase();

  LyricLine paragraph(XmlElement element, _CueTime time) {
    final lead = _LyricCueBuilder();
    final supplements = <String>{};
    final vocals = <LyricLine>[];
    void textIn(
      XmlElement parent,
      _CueTime current,
      _LyricCueBuilder output,
      _CueTime? word,
      int depth,
    ) {
      if (depth > 32) {
        throw const FormatException('Lyrics XML is nested too deeply.');
      }
      for (final child in parent.children) {
        if (child is XmlText || child is XmlCDATA) {
          final clean = child.value!.replaceAll(RegExp(r'[\t\r\n ]+'), ' ');
          output.add(
            output.endsWithSpace && clean.startsWith(' ')
                ? clean.substring(1)
                : clean,
            start: word?.start,
            end: word?.end,
          );
        } else if (child is XmlElement) {
          final childTime = timing(child, current);
          switch (role(child)) {
            case 'x-translation' ||
                'x-roman' ||
                'translation' ||
                'romanization':
              supplements.add(child.innerText.trim());
            case 'x-bg' || 'background':
              final backing = _LyricCueBuilder();
              textIn(child, childTime, backing, null, depth + 1);
              final line = backing.line(childTime.start);
              if (line.text.isNotEmpty) vocals.add(line);
            default:
              if (child.name.local == 'br') {
                output.add('\n');
              } else {
                final explicit = _attribute(child, 'begin') != null;
                textIn(
                  child,
                  childTime,
                  output,
                  explicit ? childTime : word,
                  depth + 1,
                );
              }
          }
        }
      }
    }

    textIn(element, time, lead, null, 0);
    final main = lead.line(time.start);
    final leadingTime = main.text.isEmpty && vocals.isNotEmpty
        ? vocals.first.time
        : main.time;
    return _mergeCues(leadingTime, [
      main,
      ...vocals,
      for (final text in supplements)
        if (text.isNotEmpty && text != main.text) LyricLine(leadingTime, text),
    ]);
  }

  List<LyricLine> read(XmlElement root) {
    final cues = <LyricLine>[];
    void visit(XmlElement element, _CueTime time, int depth) {
      if (depth > 32) {
        throw const FormatException('Lyrics XML is nested too deeply.');
      }
      final current = timing(element, time);
      if (element.name.local == 'p') {
        final cue = paragraph(element, current);
        if (cue.text.isNotEmpty) cues.add(cue);
        if (cues.length > _lyricLinesLimit) {
          throw const FormatException('Too many lyric lines.');
        }
      } else {
        for (final child in element.childElements) {
          if (child.name.local != 'head' && child.name.local != 'metadata') {
            visit(child, current, depth + 1);
          }
        }
      }
    }

    visit(root, (start: 0, end: null), 0);
    return _groupCues(cues);
  }
}

List<LyricLine> _readTtml(String text) {
  final root = _lyricXml(text).rootElement;
  final appleTiming = root.attributes.any(
    (attribute) =>
        attribute.name.prefix == 'itunes' ||
        attribute.value.contains('music.apple.com/lyric-ttml'),
  );
  final cues = _TtmlReader(absolute: appleTiming).read(root);
  if (cues.isEmpty) throw const FormatException('The TTML file has no lyrics.');
  return cues;
}
