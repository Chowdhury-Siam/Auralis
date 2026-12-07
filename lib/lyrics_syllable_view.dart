part of 'lyrics_view.dart';

class _SyllableLyricsText extends StatefulWidget {
  const _SyllableLyricsText({required this.line, required this.player});
  final LyricLine line;
  final PlayerController player;

  @override
  State<_SyllableLyricsText> createState() => _SyllableLyricsTextState();
}

class _SyllableLyricsTextState extends State<_SyllableLyricsText>
    with SingleTickerProviderStateMixin {
  final _position = ValueNotifier<double>(0);
  final _clock = Stopwatch()..start();
  late final _ticker = createTicker(_interpolate);

  void _interpolate(Duration elapsedFrame) {
    // Native samples own the timeline. Only fill small gaps between them.
    final elapsed = _clock.elapsedMilliseconds - _sampleAt;
    _position.value = (_sample + elapsed.clamp(0, 230)).toDouble();
    if (elapsed >= 230) _ticker.stop();
  }

  int _sample = 0, _sampleAt = 0;
  bool _canAnimate = false, _moving = false;
  _SyllablePainter? _painter;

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
  void didUpdateWidget(covariant _SyllableLyricsText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.player != oldWidget.player) {
      oldWidget.player.removeListener(_sampleAudio);
      oldWidget.player.visualizerSeekChanges.removeListener(_sampleAudio);
      widget.player.addListener(_sampleAudio);
      widget.player.visualizerSeekChanges.addListener(_sampleAudio);
      _ticker.stop();
      _moving = false;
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
      _sample = position;
      _sampleAt = _clock.elapsedMilliseconds;
      _position.value = position.toDouble();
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
      style: style.copyWith(color: colors.primary),
      scaler: textScaler,
      direction: direction,
      height: defaults.textHeightBehavior,
    );
    if (_painter?.layout != layout) {
      _painter?.dispose();
      _painter = _SyllablePainter(layout, _position);
    }
    return RepaintBoundary(
      child: CustomPaint(
        key: const ValueKey('syllable-highlight'),
        foregroundPainter: _painter,
        child: Text(
          widget.line.text,
          textAlign: TextAlign.center,
          style: style.copyWith(color: colors.onSurface.withValues(alpha: .68)),
        ),
      ),
    );
  }
}

typedef _SyllableLayout = ({
  LyricLine line,
  TextStyle style,
  TextScaler scaler,
  TextDirection direction,
  TextHeightBehavior? height,
});

class _SyllablePainter extends CustomPainter {
  _SyllablePainter(this.layout, this.position)
    : _text = TextPainter(
        text: TextSpan(text: layout.line.text, style: layout.style),
        textAlign: TextAlign.center,
        textDirection: layout.direction,
        textScaler: layout.scaler,
        textHeightBehavior: layout.height,
      ),
      super(repaint: position);

  final _SyllableLayout layout;
  final ValueNotifier<double> position;
  final TextPainter _text;
  double? _width;
  List<({LyricSegment timing, List<ui.TextBox> boxes, double width})> _parts =
      const [];

  void _measure(double width) {
    _width = width;
    _text.layout(minWidth: width, maxWidth: width);
    _parts = [for (final timing in layout.line.segments) _region(timing)];
  }

  ({LyricSegment timing, List<ui.TextBox> boxes, double width}) _region(
    LyricSegment timing,
  ) {
    final boxes = _text.getBoxesForSelection(
      TextSelection(baseOffset: timing.from, extentOffset: timing.to),
      boxHeightStyle: ui.BoxHeightStyle.max,
    );
    return (
      timing: timing,
      boxes: boxes,
      width: boxes.fold(0.0, (sum, box) => sum + box.right - box.left),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (_width != size.width) _measure(size.width);
    final now = position.value;
    final visible = Path();
    var any = false;
    for (final part in _parts) {
      final begin = part.timing.start;
      if (now < begin) continue;
      final end = part.timing.end;
      final amount = end == null
          ? 1.0
          : ((now - begin) / (end - begin)).clamp(0.0, 1.0);
      var pixels = part.width * amount;
      for (final box in part.boxes) {
        if (pixels <= 0) break;
        final span = math.min(box.right - box.left, pixels);
        final left = box.direction == TextDirection.rtl
            ? box.right - span
            : box.left;
        visible.addRect(Rect.fromLTRB(left, box.top, left + span, box.bottom));
        pixels -= span;
        any = true;
      }
    }
    if (!any) return;
    canvas.save();
    canvas.clipPath(visible);
    _text.paint(canvas, Offset.zero);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SyllablePainter oldDelegate) =>
      layout != oldDelegate.layout;

  void dispose() => _text.dispose();
}
