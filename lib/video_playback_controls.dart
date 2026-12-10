part of 'video_playback.dart';

enum _DragMode { seek, volume, brightness, zoom }

enum _BoostInput { pointer, space }

enum _VideoLevel {
  brightness('Brightness', Icons.brightness_6_rounded),
  volume('Volume', Icons.volume_up_rounded);

  const _VideoLevel(this.label, this.icon);

  final String label;
  final IconData icon;
}

typedef _LevelFeedback = ({_VideoLevel kind, double value, double max});
typedef _GestureFeedback = ({String text, IconData icon, String? detail});

class _VideoHud extends StatefulWidget {
  const _VideoHud(this.session, this.video);

  final _VideoPlaybackState session;
  final VideoState video;

  @override
  State<_VideoHud> createState() => _VideoHudState();
}

class _VideoHudState extends State<_VideoHud> with WidgetsBindingObserver {
  _VideoPlaybackState get session => widget.session;
  mpv.Player get player => session._player!;
  ColorScheme get colors => Theme.of(context).colorScheme;
  Color get _chromeAccent => Color.lerp(Colors.white, colors.primary, .40)!;
  bool get _playing => player.state.playing;
  bool get _buffering =>
      session._error == null &&
      (session._loading || player.state.buffering || session._waitingForVideo);
  bool get _gestures =>
      session._data.gestures &&
      !session._locked &&
      session._canPlay &&
      session._error == null;
  bool get _timelineVisible =>
      _visible &&
      !session.widget.minimized &&
      !session._pip &&
      !session._appInBackground;
  bool get _fullscreen => isFullscreen(context);
  VideoGestureOptions get _gestureOptions => session._data.gestureOptions;
  bool _gesture(VideoGesture gesture) =>
      _gestures && _gestureOptions.enabled(gesture);
  bool get _doubleTapGestures =>
      _gesture(VideoGesture.seekDoubleTap) ||
      _gesture(VideoGesture.pauseDoubleTap);
  bool get _dragGestures => [
    VideoGesture.swipeSeek,
    VideoGesture.swipeVolume,
    VideoGesture.swipeBrightness,
    VideoGesture.pinchZoom,
    VideoGesture.panZoom,
  ].any(_gesture);
  final _subscriptions = <StreamSubscription<dynamic>>[];
  final _timelineChanges = ValueNotifier(0);
  final _levelFeedback = ValueNotifier<_LevelFeedback?>(null);
  Timer? _hide, _feedbackTimer, _spaceHold, _introPromptTimer;
  Timer? _levelHide;
  bool _spaceDown = false, _spaceBoosted = false;
  late bool _visible;
  bool _exitArmed = false, _remaining = true;
  _BoostInput? _boostInput;
  double? _boostRateRequested;
  double _startRate = 1, _gestureValue = 0, _startZoom = 0;
  int _lastSeekDirection = 0, _accumulated = 0;
  Offset _tap = Offset.zero, _dragOrigin = Offset.zero;
  Duration _seekOrigin = Duration.zero, _target = Duration.zero;
  Duration? _scrub;
  _DragMode? _drag;
  _GestureFeedback? _feedback;
  static const _playButtonSize = 56.0;
  static const _skipButtonSize = 48.0;
  static const _transportPadding = 4.0;
  static const _transportSpacing = 2.0;
  static const _transportHalfWidth =
      _playButtonSize / 2 +
      _skipButtonSize +
      _transportSpacing +
      _transportPadding;
  static const _buttonSize = 44.0;
  static const _buttonLabelInset = 10.0;
  static const _buttonLabelIconSize = 19.0;
  static const _buttonLabelSpacing = 6.0;
  static const _drawerLabel = 'Controls';
  static const _levelMeterInset = 8.0;
  static const _levelReadoutWidth = 34.0;
  static const _skipPromptAlignment = AlignmentDirectional(.95, .4);
  static const _skipPromptVerticalInset = 12.0;
  static const _skipPromptMinHeight = 48.0;
  static const _seekTrackInset = 14.0;
  static final _containerExtension = RegExp(
    r'\.([a-z0-9]{2,5})$',
    caseSensitive: false,
  );
  DateTime? _lastZoomUpdate;
  VideoSkipSegment? _lastSegment;
  bool _skippingSegment = false;

  VideoSkipSegment? get _activeSkipPrompt =>
      session._canPlay && !session._opening && session._error == null
      ? session._skipButtonSegment
      : null;

  VideoSkipSegment? get _visibleSkipPrompt =>
      _introPromptTimer?.isActive == false ? null : _lastSegment;
  int _lastHideSeconds = 4;

  @override
  void initState() {
    super.initState();
    _visible = !session._awaitingControlsTap;
    WidgetsBinding.instance.addObserver(this);
    session._changes.addListener(_refresh);
    _subscriptions.addAll([
      player.stream.playing.listen((playing) {
        if (!playing) _show();
        _refresh();
        _armHide();
      }),
      player.stream.position.listen((_) {
        if (_timelineVisible) _timelineChanges.value++;
        if (!identical(_activeSkipPrompt, _lastSegment)) _refresh();
      }),
      player.stream.duration.listen((_) => _refresh()),
      player.stream.buffering.listen((_) => _refresh()),
      player.stream.buffer.listen((_) {
        if (_timelineVisible) _timelineChanges.value++;
      }),
      player.stream.rate.listen((_) => _refresh()),
      player.stream.videoParams.listen((_) => _refresh()),
      player.stream.audioParams.listen((_) => _refresh()),
      player.stream.track.listen((_) => _refresh()),
      player.stream.tracks.listen((_) => _refresh()),
    ]);
    _updateSkipPrompt();
    _armHide();
  }

  @override
  void didUpdateWidget(covariant _VideoHud oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateSkipPrompt();
  }

  void _updateSkipPrompt() {
    final segment = _activeSkipPrompt;
    final previous = _lastSegment;
    // Chapter rereads may replace a segment with an equivalent object.
    if (segment?.start != previous?.start ||
        segment?.end != previous?.end ||
        segment?.label != previous?.label) {
      _introPromptTimer?.cancel();
      _introPromptTimer = null;
    }
    _lastSegment = segment;
    if (segment == null ||
        _introPromptTimer != null ||
        session._pip ||
        session.widget.minimized) {
      return;
    }
    final label = videoSkipChapterLabel(segment.label);
    if (label != 'Intro' && label != 'Opening') return;
    _introPromptTimer = Timer(const Duration(seconds: 15), () {
      if (mounted) setState(() {});
    });
  }

  void _refresh() {
    _updateSkipPrompt();
    if (session._awaitingControlsTap && _visible) {
      _visible = false;
      _hide?.cancel();
    }
    if (_lastHideSeconds != _gestureOptions.hideSeconds) {
      if (_gestureOptions.hideSeconds == 0 && !session._awaitingControlsTap) {
        _visible = true;
      }
      _armHide();
    }
    if (!_gestureOptions.enabled(VideoGesture.keyboard) ||
        session._locked ||
        !session._canPlay) {
      _cancelSpaceHold();
    } else if (!_gestureOptions.enabled(VideoGesture.spaceHold)) {
      _spaceHold?.cancel();
      _spaceHold = null;
      _stopBoost(_BoostInput.space);
    }
    if (!_gesture(VideoGesture.holdSpeed)) _stopBoost(_BoostInput.pointer);
    if (_drag == _DragMode.seek && !_gesture(VideoGesture.swipeSeek)) {
      _drag = null;
      _scrub = null;
      _armHide();
    }
    if ((_drag == _DragMode.brightness &&
            !_gesture(VideoGesture.swipeBrightness)) ||
        (_drag == _DragMode.volume && !_gesture(VideoGesture.swipeVolume))) {
      _drag = null;
      _dismissLevel();
    }
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _cancelSpaceHold();
      _stopBoost(_BoostInput.pointer);
      _dismissLevel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancelSpaceHold();
    _stopBoost(_BoostInput.pointer);
    session._changes.removeListener(_refresh);
    _hide?.cancel();
    _feedbackTimer?.cancel();
    _levelHide?.cancel();
    _introPromptTimer?.cancel();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _timelineChanges.dispose();
    _levelFeedback.dispose();
    super.dispose();
  }

  void _armHide() {
    _hide?.cancel();
    _lastHideSeconds = _gestureOptions.hideSeconds;
    if (_visible && _playing && _scrub == null && _lastHideSeconds > 0) {
      _hide = Timer(Duration(seconds: _lastHideSeconds), () {
        if (mounted) setState(() => _visible = false);
      });
    }
  }

  void _show({bool fromTap = false}) {
    if (!mounted || (session._awaitingControlsTap && !fromTap)) return;
    session._awaitingControlsTap = false;
    if (!_visible) setState(() => _visible = true);
    _armHide();
  }

  Future<void> _perform(Future<void> Function() operation) async {
    _hide?.cancel();
    try {
      await operation();
    } catch (_) {
      if (mounted) {
        session._notice('This playback action could not be applied.');
      }
    } finally {
      if (mounted) _armHide();
    }
  }

  Future<void> _skipSegment() async {
    if (_skippingSegment || session._pip || _visibleSkipPrompt == null) {
      return;
    }
    // Resolve at activation time, not from an older frame's button callback.
    final segment = _activeSkipPrompt;
    if (segment == null) return;
    setState(() => _skippingSegment = true);
    try {
      await _perform(() => session._seek(segment.end));
    } finally {
      if (mounted) setState(() => _skippingSegment = false);
    }
  }

  void _feedbackFor(
    String text,
    IconData icon, {
    String? detail,
    bool resetSeek = true,
  }) {
    _feedbackTimer?.cancel();
    if (!mounted) return;
    _dismissLevel();
    if (resetSeek) {
      _lastSeekDirection = 0;
      _accumulated = 0;
    }
    setState(() => _feedback = (text: text, icon: icon, detail: detail));
    _feedbackTimer = Timer(const Duration(milliseconds: 1200), () {
      if (!mounted) return;
      setState(() {
        _feedback = null;
        _lastSeekDirection = 0;
        _accumulated = 0;
        _exitArmed = false;
      });
    });
  }

  bool _feedbackForLevel(
    _VideoLevel kind,
    double value, {
    double max = 100,
    bool dragging = false,
  }) {
    _levelHide?.cancel();
    _lastSeekDirection = 0;
    _accumulated = 0;
    if (_feedback != null) {
      _feedbackTimer?.cancel();
      setState(() {
        _feedback = null;
        _exitArmed = false;
      });
    }
    final next = (kind: kind, value: value, max: max);
    final changed = next != _levelFeedback.value;
    _levelFeedback.value = next;
    if (!dragging) _armLevelHide();
    return changed;
  }

  void _armLevelHide() {
    _levelHide?.cancel();
    _levelHide = Timer(const Duration(milliseconds: 850), _dismissLevel);
  }

  void _dismissLevel() {
    _levelHide?.cancel();
    _levelHide = null;
    _levelFeedback.value = null;
  }

  int _seekZone(double x, double width) =>
      x < width * (_gestureOptions.seekZonePercent / 100)
      ? -1
      : x > width * (1 - _gestureOptions.seekZonePercent / 100)
      ? 1
      : 0;

  void _skip(int direction) {
    if (!session._canPlay || session._duration <= Duration.zero) return;
    if (direction != _lastSeekDirection) {
      _target = session._position;
      _accumulated = 0;
    }
    final seconds = direction * session._data.seekSeconds;
    final millis = (_target.inMilliseconds + seconds * 1000).clamp(
      0,
      session._duration.inMilliseconds,
    );
    final newTarget = Duration(milliseconds: millis);
    if (newTarget == _target) return;
    _target = newTarget;
    _lastSeekDirection = direction;
    _accumulated += seconds;
    _feedbackFor(
      '${_accumulated > 0 ? '+' : '−'}${_accumulated.abs()} s',
      direction < 0 ? Icons.fast_rewind_rounded : Icons.fast_forward_rounded,
      resetSeek: false,
    );
    unawaited(_perform(() => session._seek(_target)));
  }

  void _tapUp(TapUpDetails details, double width) {
    if (session._locked) {
      _show(fromTap: true);
      return;
    }
    if (session._awaitingControlsTap && _gesture(VideoGesture.tapControls)) {
      _show(fromTap: true);
      return;
    }
    final zone = _seekZone(details.localPosition.dx, width);
    if (_gesture(VideoGesture.seekDoubleTap) &&
        !session._data.strictDoubleTap &&
        zone != 0 &&
        zone == _lastSeekDirection) {
      _skip(zone);
    } else if (_gesture(VideoGesture.tapControls)) {
      setState(() => _visible = !_visible);
      _armHide();
    }
  }

  void _doubleTap(double width) {
    if (!_gestures) return;
    final zone = _seekZone(_tap.dx, width);
    if (zone == 0) {
      if (!_gesture(VideoGesture.pauseDoubleTap)) return;
      unawaited(_perform(session._togglePlayback));
      _show(fromTap: true);
    } else {
      if (!_gesture(VideoGesture.seekDoubleTap)) return;
      _skip(zone);
    }
  }

  void _startBoost(_BoostInput input) {
    if (_boostInput != null ||
        !session._canPlay ||
        session._opening ||
        session._locked ||
        session._error != null) {
      return;
    }
    _boostInput = input;
    _startRate = player.state.rate;
    if (input == _BoostInput.pointer) {
      unawaited(Feedback.forLongPress(context));
    }
    _boostAt(input, _gestureOptions.boostRate);
  }

  void _boostAt(_BoostInput input, double rate) {
    if (_boostInput != input) return;
    _feedbackFor(
      rate == 2 ? '2×' : '${rate.toStringAsFixed(2)}×',
      Icons.speed_rounded,
    );
    // Pointer motion often remains within the same speed step. Keep feedback
    // timing, but don't queue identical platform calls for each input pixel.
    if (_boostRateRequested == rate) {
      _armHide();
      return;
    }
    _boostRateRequested = rate;
    unawaited(_perform(() => player.setRate(rate)));
  }

  void _stopBoost(_BoostInput input) {
    if (_boostInput != input) return;
    _boostInput = null;
    _boostRateRequested = null;
    final rate = _startRate;
    if (session._canPlay) {
      unawaited(_perform(() => player.setRate(rate)));
    }
  }

  void _cancelSpaceHold() {
    _spaceHold?.cancel();
    _spaceHold = null;
    _spaceDown = false;
    _spaceBoosted = false;
    _stopBoost(_BoostInput.space);
  }

  KeyEventResult _spaceKey(KeyEvent event) {
    if (!_gestureOptions.enabled(VideoGesture.keyboard)) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent &&
        !event.synthesized &&
        !session._locked &&
        session._canPlay) {
      if (_spaceDown) return KeyEventResult.handled;
      _spaceDown = true;
      _spaceBoosted = false;
      if (_gestureOptions.enabled(VideoGesture.spaceHold)) {
        _spaceHold = Timer(
          Duration(milliseconds: _gestureOptions.spaceHoldMs),
          () {
            if (_gestureOptions.enabled(VideoGesture.spaceHold)) {
              _spaceBoosted = true;
              _startBoost(_BoostInput.space);
            }
          },
        );
      }
    }
    if (!_spaceDown) return KeyEventResult.ignored;
    if (event is KeyUpEvent) {
      final tap = !_spaceBoosted && !event.synthesized;
      _cancelSpaceHold();
      if (tap && !session._locked) {
        unawaited(_perform(session._togglePlayback));
      }
    }
    return KeyEventResult.handled;
  }

  void _dragStart(ScaleStartDetails details) {
    if (!_gestures) return;
    _drag = null;
    _dragOrigin = details.localFocalPoint;
    _seekOrigin = session._position;
    _startZoom = session._zoom;
  }

  void _dragUpdate(ScaleUpdateDetails details, Size size) {
    if (!_gestures) return;
    final delta = details.localFocalPoint - _dragOrigin;
    if (details.pointerCount > 1) {
      if (!_gesture(VideoGesture.pinchZoom) &&
          !_gesture(VideoGesture.panZoom)) {
        return;
      }
      if (_drag != _DragMode.zoom) {
        _scrub = null;
        _dismissLevel();
      }
      _drag = _DragMode.zoom;
    } else if (_startZoom > .02 &&
        _drag == null &&
        _gesture(VideoGesture.panZoom)) {
      _drag = _DragMode.zoom;
    }
    if (_drag == null) {
      if (delta.distance < 7) return;
      final horizontal = delta.dx.abs() >= delta.dy.abs();
      _drag = switch (_gestureOptions.swipeAction(
        horizontal: horizontal,
        startsOnLeft: _dragOrigin.dx < size.width / 2,
        supportsBrightness: session._supportsBrightnessGestures,
      )) {
        VideoGesture.swipeSeek => _DragMode.seek,
        VideoGesture.swipeVolume => _DragMode.volume,
        VideoGesture.swipeBrightness => _DragMode.brightness,
        _ => null,
      };
      if (_drag == null) return;
      _gestureValue = _drag == _DragMode.brightness
          ? (session._brightness ?? .5)
          : player.state.volume / 100;
    }
    switch (_drag!) {
      case _DragMode.seek:
        if (!_gesture(VideoGesture.swipeSeek)) return;
        final span = math.min(
          _gestureOptions.swipeSeekSeconds * 1000,
          session._duration.inMilliseconds,
        );
        final offset = (delta.dx / size.width * span).round();
        final target = Duration(
          milliseconds: (_seekOrigin.inMilliseconds + offset).clamp(
            0,
            session._duration.inMilliseconds,
          ),
        );
        _scrub = target;
        final difference = (target - _seekOrigin).inSeconds;
        _feedbackFor(
          clockText(target),
          Icons.swap_horiz_rounded,
          detail: '${difference >= 0 ? '+' : '−'}${difference.abs()} s',
        );
      case _DragMode.volume:
        if (!_gesture(VideoGesture.swipeVolume) || session._opening) return;
        final max = session._data.volumeBoost ? 1.3 : 1.0;
        final value = (_gestureValue + _levelDragChange(delta, size)).clamp(
          0.0,
          max,
        );
        if (_feedbackForLevel(
          _VideoLevel.volume,
          value * 100,
          max: max * 100,
          dragging: true,
        )) {
          unawaited(_perform(() => session._setVideoVolume(value * 100)));
        }
      case _DragMode.brightness:
        if (!_gesture(VideoGesture.swipeBrightness) || session._opening) return;
        final value = (_gestureValue + _levelDragChange(delta, size)).clamp(
          .01,
          1.0,
        );
        if (_feedbackForLevel(
          _VideoLevel.brightness,
          value * 100,
          dragging: true,
        )) {
          unawaited(session._setBrightness(value));
        }
      case _DragMode.zoom:
        final now = DateTime.now();
        if (_lastZoomUpdate != null &&
            now.difference(_lastZoomUpdate!) <
                const Duration(milliseconds: 36)) {
          return;
        }
        _lastZoomUpdate = now;
        if (!_gesture(VideoGesture.pinchZoom) &&
            !_gesture(VideoGesture.panZoom)) {
          return;
        }
        final zoom =
            (_startZoom +
                    (_gesture(VideoGesture.pinchZoom)
                        ? math.log(details.scale) /
                              math.ln2 *
                              _gestureOptions.zoomSensitivity
                        : 0))
                .clamp(-1.0, 2.0);
        _feedbackFor(
          '${math.pow(2, zoom).toStringAsFixed(2)}×',
          Icons.zoom_in_rounded,
        );
        unawaited(
          _perform(
            () => session._setZoom(
              zoom,
              x: _gesture(VideoGesture.panZoom)
                  ? session._panX + details.focalPointDelta.dx / size.width * 2
                  : session._panX,
              y: _gesture(VideoGesture.panZoom)
                  ? session._panY + details.focalPointDelta.dy / size.height * 2
                  : session._panY,
            ),
          ),
        );
    }
  }

  double _levelDragChange(Offset delta, Size size) =>
      -delta.dy / size.height * 1.5 * _gestureOptions.swipeSensitivity;

  void _dragEnd(ScaleEndDetails _) {
    final target = _gesture(VideoGesture.swipeSeek) ? _scrub : null;
    if (_drag == _DragMode.brightness || _drag == _DragMode.volume) {
      _armLevelHide();
    }
    _drag = null;
    _scrub = null;
    if (target != null) unawaited(_perform(() => session._seek(target)));
    _armHide();
  }

  Future<void> _back() async {
    if (session._locked) {
      if (_exitArmed) {
        _exitArmed = false;
        session._locked = false;
        session._changed();
        _show();
      } else {
        _exitArmed = true;
        _feedbackFor('Press Back again to unlock', Icons.lock_rounded);
      }
      return;
    }
    if (_fullscreen) {
      await exitFullscreen(context);
    } else if (mounted) {
      final onBack = session.widget.onBack;
      if (onBack == null) {
        Navigator.of(context).pop();
      } else {
        onBack();
      }
    }
  }

  Future<void> _toggleFullscreen() => toggleFullscreen(context);

  KeyEventResult _keys(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack) {
      if (event is KeyDownEvent) unawaited(_back());
      return KeyEventResult.handled;
    }
    if (!_gestureOptions.enabled(VideoGesture.keyboard)) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.space && _desktopVideo) {
      return _spaceKey(event);
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack) {
      unawaited(_back());
    } else if (session._locked) {
      return KeyEventResult.ignored;
    } else if (session._mpvKey(event) case final String name
        when name.contains('+')) {
      unawaited(_perform(() => session._native.command(['keypress', name])));
    } else if (key == LogicalKeyboardKey.space) {
      unawaited(_perform(session._togglePlayback));
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      _skip(-1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _skip(1);
    } else if (key == LogicalKeyboardKey.keyF && _desktopVideo) {
      unawaited(_perform(_toggleFullscreen));
    } else if (key == LogicalKeyboardKey.keyN ||
        key == LogicalKeyboardKey.keyP) {
      unawaited(
        _perform(() => session._step(key == LogicalKeyboardKey.keyN ? 1 : -1)),
      );
    } else if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      final increment = key == LogicalKeyboardKey.arrowUp ? 5 : -5;
      final max = session._data.volumeBoost ? 130.0 : 100.0;
      final volume = (player.state.volume + increment).clamp(0.0, max);
      _feedbackForLevel(_VideoLevel.volume, volume, max: max);
      unawaited(_perform(() => session._setVideoVolume(volume)));
    } else if (session._mpvKey(event) case final String name) {
      unawaited(_perform(() => session._native.command(['keypress', name])));
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Widget _button(
    String label,
    IconData? icon,
    Future<void> Function()? action, {
    bool selected = false,
    String? value,
    VoidCallback? onLongPress,
  }) {
    final fg = selected ? _chromeAccent : Colors.white;
    final shape = value == null ? const CircleBorder() : const StadiumBorder();
    return Tooltip(
      message: label,
      child: _glassControl(
        shape,
        accent: selected,
        child: InkWell(
          customBorder: shape,
          onTap: action == null ? null : () => unawaited(_perform(action)),
          onLongPress: onLongPress,
          child: value == null
              ? SizedBox.square(
                  dimension: _buttonSize,
                  child: Icon(
                    icon,
                    size: 21,
                    color: action == null ? fg.withValues(alpha: .35) : fg,
                  ),
                )
              : ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: _buttonSize,
                    minHeight: _buttonSize,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: _buttonLabelInset,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      spacing: _buttonLabelSpacing,
                      children: [
                        if (icon != null)
                          Icon(icon, size: _buttonLabelIconSize, color: fg),
                        Text(
                          value,
                          style: _buttonLabelStyle?.copyWith(color: fg),
                        ),
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  TextStyle? get _buttonLabelStyle =>
      Theme.of(context).textTheme.labelMedium
          ?.copyWith(fontWeight: FontWeight.w700);

  Widget _glassControl(
    OutlinedBorder shape, {
    required Widget child,
    bool accent = false,
  }) {
    return Material(
      type: MaterialType.transparency,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: session._data.transparentControls
          ? child
          : Ink(
              decoration: _glassDecoration(shape, accent: accent),
              child: child,
            ),
    );
  }

  ShapeDecoration _glassDecoration(
    OutlinedBorder shape, {
    bool accent = false,
  }) => ShapeDecoration(
    shape: shape.copyWith(
      side: BorderSide(
        color: _chromeAccent.withValues(alpha: accent ? .46 : .24),
      ),
    ),
    gradient: LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        Color.alphaBlend(
          colors.primary.withValues(alpha: accent ? .24 : .07),
          const Color(0xED26232D),
        ),
        const Color(0xED17151E),
      ],
    ),
  );

  Widget? _mediaDetails() {
    final source = session._source;
    final file = source.telegram;
    final filename =
        file?.originalFilename ?? source.uri?.pathSegments.lastOrNull;
    final extension = _containerExtension.firstMatch(filename ?? '')?.group(1);
    final container =
        extension?.toUpperCase() ??
        switch (file?.mime) {
          'video/mp4' => 'MP4',
          'video/webm' => 'WEBM',
          'video/x-matroska' => 'MKV',
          'video/quicktime' => 'MOV',
          _ => null,
        };
    final state = player.state;
    final ready = session._acceptVideoParams && !session._opening;
    final width =
        (ready ? state.videoParams.w ?? state.width : null) ?? file?.videoWidth;
    final height =
        (ready ? state.videoParams.h ?? state.height : null) ??
        file?.videoHeight;
    final resolution = height == null || height <= 0
        ? null
        : width != null && width > 0
        ? math.min(width, height)
        : height;

    String? codecLabel(String? codec) => switch (codec?.toLowerCase()) {
      'h264' => 'H.264',
      'h265' || 'hevc' => 'HEVC',
      'eac3' => 'E-AC-3',
      'ac3' => 'AC-3',
      'unknown' => null,
      final String label when label.isNotEmpty && label.length <= 12 =>
        label.toUpperCase(),
      _ => null,
    };

    final video = state.track.video;
    final audio = state.track.audio;
    final videoCodec = ready && video.id != 'no'
        ? codecLabel(
            video.codec ??
                state.tracks.video
                    .where(
                      (track) => video.id == 'auto'
                          ? track.id != 'auto' &&
                                track.id != 'no' &&
                                track.image != true &&
                                track.albumart != true
                          : track.id == video.id,
                    )
                    .singleOrNull
                    ?.codec,
          )
        : null;
    final hasAudio = ready && audio.id != 'no';
    final audioCodec = hasAudio
        ? codecLabel(
            audio.codec ??
                state.tracks.audio
                    .where(
                      (track) => audio.id == 'auto'
                          ? track.id != 'auto' && track.id != 'no'
                          : track.id == audio.id,
                    )
                    .singleOrNull
                    ?.codec,
          )
        : null;
    final audioLayout = hasAudio ? state.audioParams.channels : null;
    final channels = switch (audioLayout) {
      'mono' => 'Mono',
      'stereo' => '2.0',
      final String layout when layout.startsWith('5.1') => '5.1',
      final String layout when layout.startsWith('7.1') => '7.1',
      _ => switch (hasAudio ? state.audioParams.channelCount : null) {
        final int count when count > 0 => '$count ch',
        _ => null,
      },
    };
    final details = <(IconData?, String)>[
      if (container != null) (Icons.movie_outlined, container),
      if (resolution != null) (null, '${resolution}p'),
      if (videoCodec != null) (null, videoCodec),
      if (audioCodec != null || channels != null)
        (Icons.volume_up_rounded, [?audioCodec, ?channels].join(' · ')),
    ];
    if (details.isEmpty) return null;
    final style = Theme.of(context).textTheme.labelSmall?.copyWith(
      color: _chromeAccent,
      fontWeight: FontWeight.w600,
      fontFeatures: const [ui.FontFeature.tabularFigures()],
    );
    return IgnorePointer(
      child: _glassControl(
        const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(12)),
        ),
        child: Padding(
          key: const ValueKey('video-media-details'),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Wrap(
            spacing: 11,
            runSpacing: 4,
            children: [
              for (final (icon, label) in details)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 4,
                  children: [
                    if (icon != null)
                      Icon(icon, size: 14, color: _chromeAccent),
                    Text(label, style: style),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _titleButton() {
    final theme = Theme.of(context).textTheme;
    const shape = StadiumBorder();
    return Tooltip(
      message: 'Chapters and bookmarks',
      triggerMode: TooltipTriggerMode.manual,
      child: _glassControl(
        shape,
        child: InkWell(
          customBorder: shape,
          onTap: () =>
              unawaited(_perform(() => session._chaptersPanel(context))),
          onLongPress: () =>
              unawaited(_perform(() => session._editBookmark(context))),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 18,
                    color: _chromeAccent,
                  ),
                  Flexible(
                    child: Text(
                      session._displayTitle(session._source),
                      key: const ValueKey('video-player-title'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.titleSmall?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Semantics(
                    label:
                        'Video ${session._index + 1} of ${session._queue.length}',
                    excludeSemantics: true,
                    child: Text(
                      '${session._index + 1}/${session._queue.length}',
                      key: const ValueKey('video-player-queue-position'),
                      style: theme.labelSmall?.copyWith(
                        color: Colors.white70,
                        fontFeatures: const [ui.FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _top(bool wide, {required bool short}) {
    final start = _zone(VideoControlZone.topStart, wide);
    final end = _zone(VideoControlZone.topEnd, wide);
    final details = wide || !short ? _mediaDetails() : null;
    final more = _button(
      'More player controls',
      Icons.more_vert_rounded,
      () => session._morePanel(context, widget.video),
    );
    return Padding(
      key: const ValueKey('video-top-controls'),
      padding: const EdgeInsets.all(4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        spacing: 6,
        children: [
          Row(
            spacing: 6,
            children: [
              _button('Back to videos', Icons.arrow_back_rounded, _back),
              if (wide) ...start,
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: _titleButton(),
                ),
              ),
              if (wide) ...[...end, more],
            ],
          ),
          if (details != null)
            Align(alignment: AlignmentDirectional.centerStart, child: details),
          if (!wide)
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 6,
              runSpacing: 6,
              children: [...start, ...end, more],
            ),
        ],
      ),
    );
  }

  Widget _drawerLauncher({required bool showLabel}) => KeyedSubtree(
    key: const ValueKey('video-drawer-launcher'),
    child: _button(
      'Open controls drawer',
      Icons.tune_rounded,
      () => session._controlsDrawer(context, widget.video),
      value: showLabel ? _drawerLabel : null,
    ),
  );

  Widget _transport() {
    Widget control(
      String label,
      IconData? icon,
      Future<void> Function()? action, {
      bool primary = false,
    }) {
      final highlighted =
          primary &&
          icon != null &&
          action != null &&
          !session._data.transparentControls;
      return IconButton(
        tooltip: label,
        onPressed: action == null ? null : () => unawaited(_perform(action)),
        style: IconButton.styleFrom(
          shape: const CircleBorder(),
          backgroundColor: highlighted ? _chromeAccent : null,
          foregroundColor: highlighted ? const Color(0xFF1C1627) : Colors.white,
          disabledForegroundColor: Colors.white38,
          fixedSize: Size.square(primary ? _playButtonSize : _skipButtonSize),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.standard,
        ),
        icon: icon == null
            ? const SizedBox.shrink()
            : Icon(icon, size: primary ? 30 : 23),
      );
    }

    final canGoNext =
        session._index + 1 < session._queue.length ||
        (session._shuffle && session._queue.length > 1);
    return KeyedSubtree(
      key: const ValueKey('video-transport'),
      child: _glassControl(
        const StadiumBorder(),
        child: Padding(
          padding: const EdgeInsets.all(_transportPadding),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: _transportSpacing,
            children: [
              control(
                'Previous video',
                Icons.skip_previous_rounded,
                session._index > 0 ? () => session._step(-1) : null,
              ),
              control(
                _playing ? 'Pause video' : 'Play video',
                _buffering
                    ? null
                    : _playing
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
                session._loading || session._error != null
                    ? null
                    : session._togglePlayback,
                primary: true,
              ),
              control(
                'Next video',
                Icons.skip_next_rounded,
                canGoNext ? () => session._step(1) : null,
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _zone(VideoControlZone zone, bool wide) => [
    for (final control in session._data.controls(zone, wide: wide))
      if (supportsVideoControl(control)) _control(control),
  ];

  Widget _control(VideoControl control) => switch (control) {
    VideoControl.decoder => _button(
      control.label,
      null,
      () => session._decoderPanel(context),
      value: switch (session._decoder) {
        'no' => 'SW',
        'auto-copy' => 'HW+',
        _ => 'HW',
      },
    ),
    VideoControl.audio => _button(
      control.label,
      Icons.music_note_rounded,
      () => session._audioPanel(context),
    ),
    VideoControl.subtitles => _button(
      control.label,
      Icons.subtitles_rounded,
      () => session._subtitlesPanel(context),
    ),
    VideoControl.lock => _button(
      control.label,
      Icons.lock_open_rounded,
      () async {
        session._locked = true;
        session._changed();
      },
    ),
    VideoControl.orientation => _button(
      control.label,
      Icons.screen_rotation_rounded,
      () => session._orientationPanel(context),
    ),
    VideoControl.speed => _button(
      control.label,
      Icons.speed_rounded,
      () => player.setRate(player.state.rate == 2.0 ? 1.0 : 2.0),
      selected: player.state.rate != 1.0,
      value: player.state.rate == 1.0
          ? null
          : '${_videoSpeedLabel(player.state.rate)}×',
      onLongPress: () =>
          unawaited(_perform(() => session._speedPanel(context))),
    ),
    VideoControl.queue => _button(
      control.label,
      Icons.playlist_play_rounded,
      () => session._queuePanel(context),
    ),
    VideoControl.zoom => _button(
      control.label,
      Icons.fit_screen_rounded,
      () => session._zoomPanel(context, widget.video),
    ),
    VideoControl.screenshot => _button(
      control.label,
      Icons.photo_camera_outlined,
      session._saveFrame,
    ),
    VideoControl.fullscreen => _button(
      _fullscreen ? 'Exit fullscreen' : control.label,
      _fullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
      _toggleFullscreen,
    ),
    VideoControl.pip => _button(
      control.label,
      Icons.picture_in_picture_alt_rounded,
      session._pictureInPicture,
    ),
    VideoControl.skipBack => _button(
      control.label,
      Icons.fast_rewind_rounded,
      () async => _skip(-1),
    ),
    VideoControl.skipForward => _button(
      control.label,
      Icons.fast_forward_rounded,
      () async => _skip(1),
    ),
    VideoControl.stats => _button(
      control.label,
      Icons.monitor_heart_outlined,
      () => session._infoPanel(context),
    ),
    VideoControl.skipSegments => _button(
      control.label,
      Icons.fast_forward_rounded,
      () => session._skipSegmentsPanel(context),
    ),
    VideoControl.customOne ||
    VideoControl.customTwo ||
    VideoControl.customThree => _button(
      videoControlLabel(session._data, control),
      Icons.bolt_rounded,
      () => session._runCustomControl(context, control),
    ),
  };

  Widget _bottom(bool wide) {
    final start = _zone(VideoControlZone.bottomStart, wide);
    final end = _zone(VideoControlZone.bottomEnd, wide);
    Widget group(List<Widget> actions, WrapAlignment alignment) => Wrap(
      alignment: alignment,
      spacing: 7,
      runSpacing: 6,
      children: actions,
    );
    return Padding(
      key: const ValueKey('video-bottom-controls'),
      padding: const EdgeInsets.fromLTRB(6, 1, 6, 5),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          RepaintBoundary(
            child: ListenableBuilder(
              key: const ValueKey('video-live-timeline'),
              listenable: _timelineChanges,
              builder: (context, markers) => _timeline(markers),
              child: _timelineMarkers(),
            ),
          ),
          if (start.isNotEmpty || end.isNotEmpty) ...[
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              spacing: 8,
              children: [
                Expanded(child: group(start, WrapAlignment.start)),
                Expanded(child: group(end, WrapAlignment.end)),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _timeline(Widget? markers) {
    final duration = session._duration;
    final position = _scrub ?? session._position;
    final length = duration.inMilliseconds;
    final value = length <= 0
        ? 0.0
        : (position.inMilliseconds / length).clamp(0.0, 1.0);
    final buffer = length <= 0
        ? 0.0
        : (player.state.buffer.inMilliseconds / length).clamp(0.0, 1.0);
    final shownTime = _remaining && position < duration
        ? '−${clockText(Duration(milliseconds: ((duration - position).inMilliseconds / player.state.rate).round()))}'
        : clockText(duration);
    final accent = _chromeAccent;
    final style = Theme.of(context).textTheme.labelMedium?.copyWith(
      color: Colors.white,
      fontWeight: FontWeight.w600,
      fontFeatures: const [ui.FontFeature.tabularFigures()],
    );
    return Row(
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 5),
          child: Text(clockText(position), style: style),
        ),
        Expanded(
          child: Stack(
            alignment: Alignment.center,
            children: [
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 8,
                  trackShape: const RoundedRectSliderTrackShape(),
                  thumbShape: const HandleThumbShape(),
                  thumbSize: const WidgetStatePropertyAll(Size(6, 16)),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: _seekTrackInset,
                  ),
                ),
                child: Slider(
                  key: const ValueKey('video-seek'),
                  value: value,
                  secondaryTrackValue: math.max(value, buffer),
                  activeColor: accent,
                  secondaryActiveColor: accent.withValues(alpha: .38),
                  inactiveColor: accent.withValues(alpha: .20),
                  semanticFormatterCallback: (value) => clockText(
                    Duration(milliseconds: (value * length).round()),
                  ),
                  onChanged: length <= 0
                      ? null
                      : (value) {
                          _hide?.cancel();
                          _scrub = Duration(
                            milliseconds: (value * length).round(),
                          );
                          _timelineChanges.value++;
                        },
                  onChangeEnd: length <= 0
                      ? null
                      : (value) {
                          _scrub = null;
                          _timelineChanges.value++;
                          unawaited(
                            _perform(
                              () => session._seek(
                                Duration(
                                  milliseconds: (value * length).round(),
                                ),
                              ),
                            ),
                          );
                        },
                ),
              ),
              ?markers,
            ],
          ),
        ),
        InkWell(
          onTap: _gesture(VideoGesture.tapTime)
              ? () {
                  _remaining = !_remaining;
                  _timelineChanges.value++;
                }
              : null,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(3, 12, 6, 12),
            child: Text(shownTime, style: style),
          ),
        ),
      ],
    );
  }

  Widget? _timelineMarkers() {
    final length = session._duration.inMilliseconds;
    if (length <= 0) return null;
    final marks = [
      for (final point in session._chapters) (point.position, false),
      for (final point in session._bookmarks) (point.position, true),
      for (final segment in session._segments) ...[
        (segment.start, true),
        (segment.end, true),
      ],
    ];
    if (marks.isEmpty) return null;
    return Positioned.fill(
      child: IgnorePointer(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: _seekTrackInset),
          child: CustomPaint(
            key: const ValueKey('video-timeline-markers'),
            painter: _VideoMarkers(
              [
                for (final (time, bookmark) in marks)
                  (time.inMilliseconds / length, bookmark),
              ],
              colors.tertiary,
              Colors.white,
              Directionality.of(context) == TextDirection.rtl,
            ),
          ),
        ),
      ),
    );
  }

  Widget _feedbackOverlay(_GestureFeedback feedback, Size viewport) {
    const transportGap = 14.0;
    final height = math.max(
      0.0,
      viewport.height / 2 -
          _playButtonSize / 2 -
          _transportPadding -
          transportGap,
    );
    return Align(
      alignment: Alignment.topCenter,
      child: SizedBox(
        height: height,
        child: Align(
          alignment: Alignment.bottomCenter,
          child: DecoratedBox(
            key: const ValueKey('video-gesture-feedback'),
            decoration: _glassDecoration(const StadiumBorder()),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  Icon(feedback.icon, size: 18, color: _chromeAccent),
                  Flexible(
                    child: Text.rich(
                      TextSpan(
                        text: feedback.text,
                        children: [
                          if (feedback.detail case final detail?)
                            TextSpan(
                              text: '  $detail',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [ui.FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _levelOverlay(Size viewport, EdgeInsets insets, bool showDrawerLabel) {
    final safeArea = MediaQuery.paddingOf(context);
    final verticalInset = math.max(safeArea.top, safeArea.bottom) + 64;
    if (viewport.height - 2 * verticalInset < 28) {
      return const SizedBox.shrink();
    }
    final duration = AuralisMotion.disabledOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 140);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: verticalInset),
      child: IgnorePointer(
        child: RepaintBoundary(
          child: ValueListenableBuilder<_LevelFeedback?>(
            valueListenable: _levelFeedback,
            builder: (context, level, _) => AnimatedSwitcher(
              duration: duration,
              switchInCurve: Curves.easeOut,
              switchOutCurve: Curves.easeIn,
              layoutBuilder: (current, previous) => Stack(
                fit: StackFit.expand,
                children: [
                  for (final child in previous) ExcludeSemantics(child: child),
                  ?current,
                ],
              ),
              child: level == null
                  ? null
                  : _positionLevelMeter(
                      level,
                      viewport,
                      insets,
                      showDrawerLabel,
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _positionLevelMeter(
    _LevelFeedback level,
    Size viewport,
    EdgeInsets insets,
    bool showDrawerLabel,
  ) {
    const gap = 6.0;
    const meterWidth = _levelReadoutWidth + 2 * _levelMeterInset;
    final onLeft = level.kind == _VideoLevel.volume;
    final direction = Directionality.of(context);
    final onDrawerSide = onLeft == (direction == TextDirection.rtl);
    var outerEdge = onLeft ? insets.left : insets.right;
    if (onDrawerSide) {
      final drawerWidth = showDrawerLabel
          ? 2 * _buttonLabelInset +
                _buttonLabelIconSize +
                _buttonLabelSpacing +
                TextPainter.computeWidth(
                  text: TextSpan(text: _drawerLabel, style: _buttonLabelStyle),
                  textDirection: direction,
                  textScaler: MediaQuery.textScalerOf(context),
                ).ceilToDouble()
          : _buttonSize;
      outerEdge += drawerWidth + gap;
    }
    final available =
        viewport.width / 2 - _transportHalfWidth - gap - outerEdge;
    if (available <= 0) return SizedBox.shrink(key: ValueKey(level.kind));
    final width = math.min(meterWidth, available);
    // Prefer the middle of each outer side, leaving room for adjacent buttons.
    final inset =
        outerEdge +
        (viewport.width * .16 - width / 2 - outerEdge).clamp(
          0.0,
          available - width,
        );
    double? height;
    if (onDrawerSide && _visibleSkipPrompt != null) {
      final safeArea = MediaQuery.paddingOf(context);
      final promptArea = Rect.fromLTRB(
        0,
        math.max(safeArea.top, _skipPromptVerticalInset),
        viewport.width,
        viewport.height - math.max(safeArea.bottom, _skipPromptVerticalInset),
      );
      final promptHeight = math.max(
        _skipPromptMinHeight,
        MediaQuery.textScalerOf(context).scale(20) + 16,
      );
      final promptTop = _skipPromptAlignment
          .resolve(direction)
          .inscribe(Size(0, promptHeight), promptArea)
          .top;
      height = math.max(0.0, 2 * (promptTop - viewport.height / 2 - gap));
    }
    return Padding(
      key: ValueKey(level.kind),
      padding: EdgeInsets.only(
        left: onLeft ? inset : 0,
        right: onLeft ? 0 : inset,
      ),
      child: Align(
        alignment: onLeft ? Alignment.centerLeft : Alignment.centerRight,
        child: SizedBox(
          width: width,
          height: height,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: _levelIndicator(
              level,
              compact: height != null && height < 110,
            ),
          ),
        ),
      ),
    );
  }

  Widget _levelIndicator(_LevelFeedback level, {required bool compact}) {
    final kind = level.kind;
    final value = '${level.value.round()}%';
    final accent = kind == _VideoLevel.brightness
        ? colors.tertiary
        : _chromeAccent;
    return Semantics(
      label: kind.label,
      value: value,
      excludeSemantics: true,
      child: DecoratedBox(
        key: ValueKey(('video-level-meter', kind.label)),
        decoration: _glassDecoration(
          const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(18)),
          ),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: _levelMeterInset,
            vertical: compact ? 6 : 10,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: compact ? 4 : 8,
            children: [
              Icon(
                kind == _VideoLevel.volume && level.value == 0
                    ? Icons.volume_off_rounded
                    : kind.icon,
                size: 17,
                color: accent,
              ),
              Directionality(
                textDirection: TextDirection.ltr,
                child: RotatedBox(
                  quarterTurns: -1,
                  child: SizedBox(
                    width: compact ? 22 : 54,
                    child: LinearProgressIndicator(
                      value: level.value / level.max,
                      minHeight: 6,
                      borderRadius: BorderRadius.circular(3),
                      color: accent,
                      backgroundColor: Colors.white12,
                      stopIndicatorRadius: 0,
                      trackGap: 0,
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: _levelReadoutWidth,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    value,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [ui.FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _overlay(bool wide, double horizontalInset, {required bool short}) {
    final shown = _visible && !session._locked && session._error == null;
    final duration = AuralisMotion.disabledOf(context)
        ? Duration.zero
        : session._data.animation == VideoControlAnimation.fade
        ? const Duration(milliseconds: 110)
        : const Duration(milliseconds: 200);
    return IgnorePointer(
      ignoring: !shown,
      child: AnimatedSwitcher(
        // Drop outgoing controls immediately when a new video starts hidden.
        key: ValueKey(session._controlsRevision),
        duration: duration,
        layoutBuilder: (current, previous) => Stack(
          fit: StackFit.expand,
          children: [
            for (final child in previous) IgnorePointer(child: child),
            ?current,
          ],
        ),
        transitionBuilder: (child, animation) {
          final fade = FadeTransition(opacity: animation, child: child);
          return switch (session._data.animation) {
            VideoControlAnimation.standard ||
            VideoControlAnimation.fade => fade,
            VideoControlAnimation.scale => ScaleTransition(
              scale: Tween(begin: .97, end: 1.0).animate(animation),
              child: fade,
            ),
            VideoControlAnimation.elastic => ScaleTransition(
              scale: Tween(begin: .94, end: 1.0).animate(
                CurvedAnimation(parent: animation, curve: Curves.easeOutBack),
              ),
              child: fade,
            ),
            VideoControlAnimation.slide => SlideTransition(
              position: Tween(
                begin: const Offset(0, .035),
                end: Offset.zero,
              ).animate(animation),
              child: fade,
            ),
          };
        },
        child: !shown
            ? const SizedBox.shrink(key: ValueKey(false))
            : Stack(
                key: const ValueKey(true),
                fit: StackFit.expand,
                children: [
                  const IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Color(0xB015121B),
                            Color(0x0015121B),
                            Color(0x0015121B),
                            Color(0xCA15121B),
                          ],
                          stops: [0, .24, .68, 1],
                        ),
                      ),
                    ),
                  ),
                  SafeArea(
                    minimum: EdgeInsets.fromLTRB(
                      horizontalInset,
                      6,
                      horizontalInset,
                      2,
                    ),
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: _top(wide, short: short),
                    ),
                  ),
                  Center(child: _transport()),
                  SafeArea(
                    minimum: EdgeInsets.symmetric(horizontal: horizontalInset),
                    child: Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: _drawerLauncher(showLabel: wide && !short),
                    ),
                  ),
                  SafeArea(
                    minimum: EdgeInsets.fromLTRB(
                      horizontalInset,
                      2,
                      horizontalInset,
                      2,
                    ),
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: _bottom(wide),
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (session._pip) return const SizedBox.expand();
    final segment = _visibleSkipPrompt;
    return PopScope(
      canPop:
          session.widget.minimized ||
          (!session._locked && (_fullscreen || session.widget.onBack == null)),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop &&
            !session.widget.minimized &&
            (session._locked ||
                (!_fullscreen && session.widget.onBack != null))) {
          unawaited(_back());
        }
      },
      child: Focus(
        autofocus: true,
        onKeyEvent: _keys,
        onFocusChange: (focused) {
          if (!focused) _cancelSpaceHold();
        },
        child: MouseRegion(
          onHover: _gestureOptions.enabled(VideoGesture.hoverControls)
              ? (_) => _show()
              : null,
          child: LayoutBuilder(
            builder: (context, box) => Stack(
              fit: StackFit.expand,
              children: [
                if (session._fit == _VideoFit.fit &&
                    session._ambient != _Ambient.off)
                  _AmbientBars(
                    video: session._video!,
                    mode: session._ambient,
                    thermalLimit: session._thermalLimit,
                  ),
                session._openingPreview(),
                GestureDetector(
                  key: const ValueKey('video-gesture-surface'),
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (details) => _tapUp(details, box.maxWidth),
                  onDoubleTapDown: _doubleTapGestures
                      ? (details) => _tap = details.localPosition
                      : null,
                  onDoubleTap: _doubleTapGestures
                      ? () => _doubleTap(box.maxWidth)
                      : null,
                  onLongPressStart: _gesture(VideoGesture.holdSpeed)
                      ? (_) => _startBoost(_BoostInput.pointer)
                      : null,
                  onLongPressMoveUpdate: _gesture(VideoGesture.holdSpeed)
                      ? (details) {
                          final step = (details.offsetFromOrigin.dx / 40)
                              .round();
                          _boostAt(
                            _BoostInput.pointer,
                            (_gestureOptions.boostRate + step * .25).clamp(
                              .5,
                              3.0,
                            ),
                          );
                        }
                      : null,
                  onLongPressEnd: _gesture(VideoGesture.holdSpeed)
                      ? (_) => _stopBoost(_BoostInput.pointer)
                      : null,
                  onLongPressCancel: _gesture(VideoGesture.holdSpeed)
                      ? () => _stopBoost(_BoostInput.pointer)
                      : null,
                  onScaleStart: _dragGestures ? _dragStart : null,
                  onScaleUpdate: _dragGestures
                      ? (details) => _dragUpdate(details, box.biggest)
                      : null,
                  onScaleEnd: _dragGestures ? _dragEnd : null,
                ),
                Builder(
                  builder: (context) {
                    // Controls belong to the full player viewport, including
                    // pillarboxes, not the fitted video image. SafeArea below
                    // applies each device inset independently.
                    const inset = 10.0;
                    final padding = MediaQuery.paddingOf(context);
                    final insets = EdgeInsets.only(
                      left: math.max(inset, padding.left),
                      right: math.max(inset, padding.right),
                    );
                    final wide = box.maxWidth - insets.horizontal >= 640;
                    final short = box.maxHeight < 460;
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        _overlay(
                          wide,
                          inset,
                          // Keep the labeled launcher out of the swipe area
                          // on short landscape screens.
                          short: short,
                        ),
                        if (_feedback case final feedback?)
                          IgnorePointer(
                            child: Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: math.max(insets.left, insets.right),
                              ),
                              child: _feedbackOverlay(feedback, box.biggest),
                            ),
                          ),
                        _levelOverlay(box.biggest, insets, wide && !short),
                      ],
                    );
                  },
                ),
                // This is intentionally outside the hidden/locked controls
                // overlay: lock still blocks ordinary gestures and transport.
                if (segment != null)
                  SafeArea(
                    minimum: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: _skipPromptVerticalInset,
                    ),
                    child: Align(
                      alignment: _skipPromptAlignment,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: math.max(
                            0,
                            math.min(280, box.maxWidth - 32),
                          ),
                        ),
                        child: Tooltip(
                          message: 'Skip to ${clockText(segment.end)}',
                          child: FilledButton.tonalIcon(
                            key: const ValueKey('video-skip-segment'),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, _skipPromptMinHeight),
                            ),
                            onPressed: _skippingSegment
                                ? null
                                : () => unawaited(_skipSegment()),
                            icon: const Icon(Icons.fast_forward_rounded),
                            label: Text(
                              segment.buttonLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (!session._locked &&
                    !_visible &&
                    !_gesture(VideoGesture.tapControls) &&
                    session._error == null)
                  SafeArea(
                    minimum: const EdgeInsets.all(12),
                    child: Align(
                      alignment: AlignmentDirectional.topEnd,
                      child: _button(
                        'Show controls',
                        Icons.touch_app_rounded,
                        () async => _show(fromTap: true),
                      ),
                    ),
                  ),
                if (session._locked && _visible)
                  SafeArea(
                    minimum: const EdgeInsets.all(12),
                    child: Align(
                      alignment: AlignmentDirectional.topEnd,
                      child: _button(
                        'Unlock controls',
                        Icons.lock_rounded,
                        () async {
                          session._locked = false;
                          session._changed();
                          _show();
                        },
                      ),
                    ),
                  ),
                if (_buffering)
                  IgnorePointer(
                    child: Center(
                      child: SizedBox.square(
                        dimension: 28,
                        child: CircularProgressIndicator(
                          color: _visible && !session._locked
                              ? Colors.white
                              : null,
                          strokeWidth: 3,
                          semanticsLabel: 'Loading video',
                        ),
                      ),
                    ),
                  ),
                if (session._error != null)
                  ColoredBox(
                    color: colors.surface.withValues(alpha: .92),
                    child: SafeArea(
                      minimum: const EdgeInsets.all(10),
                      child: Stack(
                        children: [
                          session._failure(),
                          _button(
                            'Back to videos',
                            Icons.arrow_back_rounded,
                            _back,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _VideoMarkers extends CustomPainter {
  const _VideoMarkers(this.marks, this.accent, this.base, this.reverse);
  final List<(double, bool)> marks;
  final Color accent, base;
  final bool reverse;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (fraction, bookmark) in marks) {
      if (fraction < 0 || fraction > 1) continue;
      final x = size.width * (reverse ? 1 - fraction : fraction);
      final radius = bookmark ? 4.0 : 2.0;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(x, size.height / 2),
            width: radius,
            height: radius * 2,
          ),
          const Radius.circular(2),
        ),
        Paint()..color = bookmark ? accent : base.withValues(alpha: .65),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _VideoMarkers oldDelegate) =>
      !listEquals(oldDelegate.marks, marks) ||
      oldDelegate.reverse != reverse ||
      oldDelegate.accent != accent ||
      oldDelegate.base != base;
}
