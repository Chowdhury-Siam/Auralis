part of 'lyrics_view.dart';

class _WordLyricsText extends StatefulWidget {
  const _WordLyricsText({required this.line, required this.player});
  final LyricLine line;
  final PlayerController player;

  @override
  State<_WordLyricsText> createState() => _WordLyricsTextState();
}

class _WordLyricsTextState extends State<_WordLyricsText>
    with SingleTickerProviderStateMixin {
  final _position = ValueNotifier<double>(0);
  final _clock = Stopwatch()..start();
  late final _ticker = createTicker(_interpolate);

  void _interpolate(Duration elapsedFrame) {
    // Native samples own the timeline. Only fill small gaps between them.
    final elapsed = _clock.elapsedMilliseconds - _sampleAt;
    _position.value = math.max(
      _position.value,
      (_sample + elapsed.clamp(0, 230)).toDouble(),
    );
    if (elapsed >= 230) _ticker.stop();
  }

  int _sample = 0, _sampleAt = 0;
  bool _canAnimate = false, _moving = false;
  _WordPainter? _painter;

  @override
  void initState() {
    super.initState();
    widget.player.addListener(_sampleAudio);
    widget.player.visualizerSeekChanges.addListener(_sampleAudio);
    _sampleAudio();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _canAnimate =
        TickerMode.valuesOf(context).enabled &&
        !MediaQuery.disableAnimationsOf(context);
    _sampleAudio();
  }

  @override
  void didUpdateWidget(covariant _WordLyricsText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.player != oldWidget.player) {
      oldWidget.player.removeListener(_sampleAudio);
      oldWidget.player.visualizerSeekChanges.removeListener(_sampleAudio);
      widget.player.addListener(_sampleAudio);
      widget.player.visualizerSeekChanges.addListener(_sampleAudio);
      _ticker.stop();
      _moving = false;
      _sample = -1;
    }
    _sampleAudio();
  }

  void _sampleAudio() {
    final player = widget.player;
    final audio = player.audio;
    final position = audio.position.inMilliseconds;
    final moving =
        _canAnimate &&
        !player.settings.reducedMotion &&
        audio.playing &&
        !audio.buffering &&
        !audio.starting &&
        !audio.completed &&
        audio.error == null &&
        !player.loading &&
        !player.seekingForVisualizer &&
        !player.videoOwnsAudio;
    if (position != _sample || moving != _moving) {
      final continuing = moving && _moving && position >= _sample;
      _sample = position;
      _sampleAt = _clock.elapsedMilliseconds;
      _position.value = continuing
          ? math.max(_position.value, position.toDouble())
          : position.toDouble();
      if (moving && !_ticker.isActive) _ticker.start();
    }
    _moving = moving;
    if (!moving && _ticker.isActive) _ticker.stop();
  }

  @override
  void dispose() {
    widget.player.removeListener(_sampleAudio);
    widget.player.visualizerSeekChanges.removeListener(_sampleAudio);
    _ticker.dispose();
    _position.dispose();
    _painter?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final defaults = DefaultTextStyle.of(context);
    final colors = Theme.of(context).colorScheme;
    final style = defaults.style;
    final textScaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final layout = (
      line: widget.line,
      style: style.copyWith(color: colors.onSurface),
      accent: colors.primary,
      scaler: textScaler,
      direction: direction,
      height: defaults.textHeightBehavior,
      locale: Localizations.maybeLocaleOf(context),
      animate: _canAnimate && !widget.player.settings.reducedMotion,
    );
    if (_painter?.layout != layout) {
      _painter?.dispose();
      _painter = _WordPainter(layout, _position);
    }
    return RepaintBoundary(
      child: CustomPaint(
        key: const ValueKey('word-highlight'),
        foregroundPainter: _painter,
        child: Text(
          widget.line.text,
          textAlign: TextAlign.center,
          style: style.copyWith(color: Colors.transparent),
        ),
      ),
    );
  }
}

typedef _WordLayout = ({
  LyricLine line,
  TextStyle style,
  Color accent,
  TextScaler scaler,
  TextDirection direction,
  TextHeightBehavior? height,
  Locale? locale,
  bool animate,
});

typedef _PaintedWord = ({int start, int end, Path region});

class _WordPainter extends CustomPainter {
  _WordPainter(this.layout, this.position) : super(repaint: position);

  final _WordLayout layout;
  final ValueNotifier<double> position;
  late final _upcoming = _paragraph(
    layout.style.copyWith(color: layout.style.color!.withValues(alpha: .65)),
  );
  late final _sung = _paragraph(layout.style);
  late final _active = _paragraph(
    layout.style.copyWith(
      color: layout.accent,
      shadows: [
        Shadow(color: layout.accent.withValues(alpha: .38), blurRadius: 7),
      ],
    ),
  );
  static final _wordCharacters = RegExp(r'[\p{L}\p{N}\p{M}]', unicode: true);
  static final _kana = RegExp(
    r'[\p{Script=Hiragana}\p{Script=Katakana}]',
    unicode: true,
  );
  static final _japaneseRuns = RegExp(
    r'[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\u30fc\u3099\u309a]+',
    unicode: true,
  );
  static final _japaneseContinuation = RegExp(r'[\uDC00-\uDFFF\u3099\u309A]');
  static final _japanese = TinySegmenter();
  double? _width;
  List<_PaintedWord> _words = const [];

  TextPainter _paragraph(TextStyle style) => TextPainter(
    text: TextSpan(text: layout.line.text, style: style),
    textAlign: TextAlign.center,
    textDirection: layout.direction,
    textScaler: layout.scaler,
    textHeightBehavior: layout.height,
    locale: layout.locale,
  );

  void _measure(double width) {
    _width = width;
    for (final painter in [_upcoming, _sung, _active]) {
      painter.layout(minWidth: width, maxWidth: width);
    }
    _words = _measureWords().toList();
  }

  Iterable<_PaintedWord> _measureWords() sync* {
    final line = layout.line;
    final segments = line.segments;
    var firstSegment = 0;
    for (final range in _wordRanges()) {
      while (firstSegment < segments.length &&
          segments[firstSegment].to <= range.start) {
        firstSegment++;
      }
      if (firstSegment == segments.length) break;
      if (!_wordCharacters.hasMatch(range.textInside(line.text))) continue;
      int? start, end;
      for (var i = firstSegment; i < segments.length; i++) {
        final segment = segments[i];
        if (segment.from >= range.end) break;
        final following = segments.elementAtOrNull(i + 1);
        final defaultEnd = segment.start + 300;
        final segmentEnd =
            segment.end ??
            (following != null && following.start > segment.start
                ? math.min(following.start, defaultEnd)
                : defaultEnd);
        start = start == null ? segment.start : math.min(start, segment.start);
        end = end == null ? segmentEnd : math.max(end, segmentEnd);
      }
      if (start == null || end == null) continue;
      final region = Path();
      for (final box in _upcoming.getBoxesForSelection(
        TextSelection(baseOffset: range.start, extentOffset: range.end),
        boxHeightStyle: ui.BoxHeightStyle.max,
      )) {
        region.addRect(box.toRect());
      }
      yield (start: start, end: end, region: region);
    }
  }

  Iterable<TextRange> _wordRanges() sync* {
    final text = layout.line.text;
    var offset = 0;
    for (final run in _japaneseRuns.allMatches(text)) {
      final source = run[0]!;
      if (!_kana.hasMatch(source) && layout.locale?.languageCode != 'ja') {
        continue;
      }
      yield* _unicodeRanges(offset, run.start);
      offset = run.start;
      var end = offset;
      // Unicode's default breaks can split a kanji word into characters.
      for (final token in _japanese.segment(source)) {
        end += token.length;
        // Keep surrogate pairs and decomposed kana attached to the base glyph.
        if (end < run.end &&
            _japaneseContinuation.matchAsPrefix(text, end) != null) {
          continue;
        }
        yield TextRange(start: offset, end: end);
        offset = end;
      }
    }
    yield* _unicodeRanges(offset, text.length);
  }

  Iterable<TextRange> _unicodeRanges(int from, int to) sync* {
    if (from >= to) return;
    final boundaries = _upcoming.wordBoundaries;
    var offset = from;
    while (offset < to) {
      final range = boundaries.getTextBoundaryAt(offset);
      final end = math.min(range.end, to);
      if (range.isValid && end > offset) {
        yield TextRange(start: offset, end: end);
      }
      offset = math.max(offset + 1, end);
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (_width != size.width) _measure(size.width);
    final now = position.value;
    final upcoming = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size);
    final sung = Path();
    final active = <_PaintedWord>[];
    var hasSung = false;
    for (final word in _words) {
      if (now < word.start) continue;
      upcoming.addPath(word.region, Offset.zero);
      if (now >= word.end) {
        sung.addPath(word.region, Offset.zero);
        hasSung = true;
      } else {
        active.add(word);
      }
    }
    _paintClipped(canvas, _upcoming, upcoming);
    if (hasSung) _paintClipped(canvas, _sung, sung);
    for (final word in active) {
      // Move the complete word without changing text metrics or wrapping.
      final half = (word.end - word.start) / 2;
      final rise = ((now - word.start) / math.min(140, half)).clamp(0.0, 1.0);
      final fall = ((word.end - now) / math.min(180, half)).clamp(0.0, 1.0);
      final lift = layout.animate
          ? math.min(3.0, layout.style.fontSize! * .12) *
                Curves.easeOutCubic.transform(rise) *
                Curves.easeInOutCubic.transform(fall)
          : 0.0;
      _paintClipped(canvas, _active, word.region, Offset(0, -lift));
    }
  }

  void _paintClipped(
    Canvas canvas,
    TextPainter painter,
    Path region, [
    Offset offset = Offset.zero,
  ]) {
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    canvas.clipPath(region, doAntiAlias: false);
    painter.paint(canvas, Offset.zero);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _WordPainter oldDelegate) =>
      layout != oldDelegate.layout;

  void dispose() {
    _upcoming.dispose();
    _sung.dispose();
    _active.dispose();
  }
}
