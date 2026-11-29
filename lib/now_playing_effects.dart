import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

/// Artwork-local navigation: one swipe or one wheel burst changes one song.
class ArtworkTrackSwitcher extends StatefulWidget {
  const ArtworkTrackSwitcher({
    super.key,
    required this.child,
    required this.identity,
    required this.reducedMotion,
    this.paged = false,
    this.onNext,
    this.onPrevious,
  });

  final Widget child;
  final Object identity;
  final bool reducedMotion;
  final bool paged;
  final VoidCallback? onNext, onPrevious;

  @override
  State<ArtworkTrackSwitcher> createState() => _ArtworkTrackSwitcherState();
}

class _ArtworkTrackSwitcherState extends State<ArtworkTrackSwitcher> {
  double _drag = 0, _wheelDistance = 0;
  bool _dragging = false, _wheelHandled = false;
  Duration? _lastWheel;

  void _resetDrag() => setState(() {
    _drag = 0;
    _dragging = false;
  });

  void _scroll(PointerSignalEvent signal) {
    if (signal is! PointerScrollEvent) return;
    final delta = signal.scrollDelta.dx.abs() > signal.scrollDelta.dy.abs()
        ? signal.scrollDelta.dx
        : signal.scrollDelta.dy;
    if (delta == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(signal, (_) {
      final newBurst =
          _lastWheel == null ||
          signal.timeStamp - _lastWheel! > const Duration(milliseconds: 220) ||
          _wheelDistance.sign != delta.sign;
      _lastWheel = signal.timeStamp;
      if (newBurst) {
        _wheelDistance = 0;
        _wheelHandled = false;
      }
      if (_wheelHandled) return;
      _wheelDistance += delta;
      if (_wheelDistance.abs() < 48) return;
      _wheelHandled = true;
      (delta > 0 ? widget.onNext : widget.onPrevious)?.call();
    });
  }

  @override
  Widget build(BuildContext context) {
    final reduced =
        widget.reducedMotion || MediaQuery.disableAnimationsOf(context);
    return LayoutBuilder(
      builder: (context, box) {
        final width = math.max(1.0, box.maxWidth);
        final canDrag = widget.onNext != null || widget.onPrevious != null;
        return Semantics(
          label: 'Album artwork',
          hint: canDrag ? 'Swipe artwork to change songs' : null,
          onIncrease: widget.onNext,
          onDecrease: widget.onPrevious,
          child: Listener(
            onPointerSignal: canDrag ? _scroll : null,
            child: widget.paged
                ? widget.child
                : GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragStart: canDrag
                        ? (_) {
                            setState(() {
                              _drag = 0;
                              _dragging = true;
                            });
                          }
                        : null,
                    onHorizontalDragUpdate: canDrag
                        ? (event) => setState(() {
                            _drag = (_drag + event.delta.dx).clamp(
                              -width * .35,
                              width * .35,
                            );
                          })
                        : null,
                    onHorizontalDragCancel: canDrag ? _resetDrag : null,
                    onHorizontalDragEnd: canDrag
                        ? (event) {
                            final velocity = event.primaryVelocity ?? 0;
                            final committed =
                                _drag.abs() >= math.min(80, width * .18) ||
                                (_drag.abs() >= 12 && velocity.abs() >= 600);
                            final direction = velocity.abs() >= 600
                                ? velocity
                                : _drag;
                            _resetDrag();
                            if (committed) {
                              (direction < 0
                                      ? widget.onNext
                                      : widget.onPrevious)
                                  ?.call();
                            }
                          }
                        : null,
                    child: AnimatedSlide(
                      key: const ValueKey('artwork-drag-feedback'),
                      offset: reduced ? Offset.zero : Offset(_drag / width, 0),
                      duration: Duration(
                        milliseconds: reduced || _dragging ? 0 : 220,
                      ),
                      curve: Curves.easeOutCubic,
                      child: AnimatedSwitcher(
                        duration: Duration(milliseconds: reduced ? 0 : 240),
                        layoutBuilder: (current, previous) => Stack(
                          alignment: Alignment.center,
                          children: [
                            for (final oldChild in previous)
                              IgnorePointer(
                                child: ExcludeSemantics(child: oldChild),
                              ),
                            ?current,
                          ],
                        ),
                        child: KeyedSubtree(
                          key: ValueKey(widget.identity),
                          child: widget.child,
                        ),
                      ),
                    ),
                  ),
          ),
        );
      },
    );
  }
}

/// Full-size covers follow the finger and snap into place using native paging.
class ArtworkPager extends StatefulWidget {
  const ArtworkPager({
    super.key,
    required this.index,
    required this.itemCount,
    required this.itemBuilder,
    this.onSelected,
  });

  final int index, itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final ValueChanged<int>? onSelected;

  @override
  State<ArtworkPager> createState() => _ArtworkPagerState();
}

class _ArtworkPagerState extends State<ArtworkPager> {
  late final _pages = PageController(
    initialPage: widget.index,
    keepPage: false,
  );
  int? _swipedPage;
  bool _jumping = false;

  @override
  void didUpdateWidget(ArtworkPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.index == oldWidget.index) return;
    if (widget.index == _swipedPage) {
      _swipedPage = null;
      return;
    }
    // Transport controls and automatic track changes also update the cover.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pages.hasClients) return;
      _jumping = true;
      _pages.jumpToPage(widget.index);
      _jumping = false;
    });
  }

  bool _scroll(ScrollNotification notification) {
    if (_jumping || notification.depth != 0) return false;
    if (notification is ScrollEndNotification && widget.onSelected != null) {
      final index = _pages.page?.round();
      if (index != null && index != widget.index && index < widget.itemCount) {
        _swipedPage = index;
        widget.onSelected?.call(index);
      }
    }
    return false;
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollNotification>(
        onNotification: _scroll,
        child: PageView.builder(
          key: const ValueKey('artwork-pages'),
          controller: _pages,
          itemCount: widget.itemCount,
          itemBuilder: widget.itemBuilder,
          allowImplicitScrolling: true,
          physics: widget.onSelected == null
              ? const NeverScrollableScrollPhysics()
              : const ClampingScrollPhysics(),
        ),
      );
}

/// A decorative music pulse; only its small canvas repaints, never the backdrop.
class LyricsWaitingIndicator extends StatefulWidget {
  const LyricsWaitingIndicator({
    super.key,
    required this.playing,
    required this.reducedMotion,
    required this.label,
  });
  final bool playing, reducedMotion;
  final String label;

  @override
  State<LyricsWaitingIndicator> createState() => _LyricsWaitingIndicatorState();
}

class _LyricsWaitingIndicatorState extends State<LyricsWaitingIndicator>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }

  void _sync() {
    final animate =
        widget.playing &&
        _foreground &&
        !widget.reducedMotion &&
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (animate && !_motion.isAnimating) _motion.repeat();
    if (!animate && _motion.isAnimating) _motion.stop();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(LyricsWaitingIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _sync();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Semantics(
      label: widget.label,
      child: ExcludeSemantics(
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: SizedBox(
              width: 220,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  RepaintBoundary(
                    child: CustomPaint(
                      key: const ValueKey('lyrics-waiting-pulse'),
                      size: const Size(140, 64),
                      painter: _MusicPulsePainter(
                        _motion,
                        Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    widget.label,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      fontSize: 14,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _MusicPulsePainter extends CustomPainter {
  _MusicPulsePainter(this.motion, this.color) : super(repaint: motion);
  final Animation<double> motion;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color.withValues(alpha: .8);
    for (var bar = 0; bar < 7; bar++) {
      final wave = .5 + .5 * math.sin(motion.value * math.pi * 2 + bar * .85);
      final envelope = 1 - (bar - 3).abs() * .18;
      final height = 8 + 44 * envelope * (.35 + wave * .65);
      final x = size.width / 2 + (bar - 3) * 12;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(x, size.height / 2),
            width: 5,
            height: height,
          ),
          const Radius.circular(3),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_MusicPulsePainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.motion != motion;
}

/// A quiet, artwork-colored backdrop that never intercepts player input.
class NowPlayingBackdrop extends StatefulWidget {
  const NowPlayingBackdrop({
    super.key,
    required this.artwork,
    required this.identity,
    required this.reducedMotion,
    this.lyrics = false,
    this.artworkUpdates,
  });

  final Widget artwork;
  final Object identity;
  final bool reducedMotion;
  final bool lyrics;
  final Listenable? artworkUpdates;

  @override
  State<NowPlayingBackdrop> createState() => _NowPlayingBackdropState();
}

class _NowPlayingBackdropState extends State<NowPlayingBackdrop> {
  Widget? _cachedBackdrop;

  @override
  void initState() {
    super.initState();
    widget.artworkUpdates?.addListener(_invalidate);
  }

  void _invalidate() {
    setState(() => _cachedBackdrop = null);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _cachedBackdrop = null;
  }

  @override
  void didUpdateWidget(NowPlayingBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.artworkUpdates != widget.artworkUpdates) {
      oldWidget.artworkUpdates?.removeListener(_invalidate);
      widget.artworkUpdates?.addListener(_invalidate);
    }
    if (oldWidget.identity != widget.identity ||
        oldWidget.reducedMotion != widget.reducedMotion ||
        oldWidget.lyrics != widget.lyrics ||
        oldWidget.artworkUpdates != widget.artworkUpdates) {
      _cachedBackdrop = null;
    }
  }

  @override
  void dispose() {
    widget.artworkUpdates?.removeListener(_invalidate);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _cachedBackdrop ??= IgnorePointer(
    child: ExcludeSemantics(
      child: ClipRect(
        child: RepaintBoundary(
          child: Stack(
            fit: StackFit.expand,
            children: [
              AnimatedSwitcher(
                duration: Duration(
                  milliseconds:
                      widget.reducedMotion ||
                          MediaQuery.disableAnimationsOf(context)
                      ? 0
                      : 420,
                ),
                // Fade already-blurred covers so the filter does not need to
                // process the composite again on every crossfade frame.
                child: RepaintBoundary(
                  key: ValueKey(widget.identity),
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(
                      sigmaX: 48,
                      sigmaY: 48,
                      tileMode: ui.TileMode.clamp,
                    ),
                    child: SizedBox.expand(
                      child: Transform.scale(
                        scale: 1.16,
                        child: widget.artwork,
                      ),
                    ),
                  ),
                ),
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: widget.lyrics
                      ? LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Theme.of(context).colorScheme.primaryContainer
                                .withValues(alpha: .72),
                            Theme.of(context).colorScheme.surface
                                .withValues(alpha: .77),
                            Theme.of(context).colorScheme.surface
                                .withValues(alpha: .98),
                          ],
                          stops: const [0, .64, 1],
                        )
                      : LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            Theme.of(context).colorScheme.surface
                                .withValues(alpha: .60),
                            Theme.of(context).colorScheme.surface
                                .withValues(alpha: .70),
                            Theme.of(context).colorScheme.surface
                                .withValues(alpha: .92),
                          ],
                          stops: [0, .55, 1],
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

/// Pointer-following depth applied outside the carousel viewport.
/// Its rounded cover and clipping viewport must transform together.
class ArtworkMotion extends StatefulWidget {
  const ArtworkMotion({
    super.key,
    required this.child,
    required this.reducedMotion,
  });

  final Widget child;
  final bool reducedMotion;

  @override
  State<ArtworkMotion> createState() => _ArtworkMotionState();
}

class _ArtworkMotionState extends State<ArtworkMotion> {
  bool _hovered = false;
  Offset _pointer = Offset.zero;

  @override
  Widget build(BuildContext context) {
    final reduced =
        widget.reducedMotion || MediaQuery.disableAnimationsOf(context);
    final active = _hovered && !reduced;
    final duration = Duration(milliseconds: reduced ? 0 : 240);
    return LayoutBuilder(
      builder: (context, box) {
        void follow(Offset position) {
          if (reduced || box.maxWidth <= 0 || box.maxHeight <= 0) return;
          setState(() {
            _hovered = true;
            _pointer = Offset(
              (position.dx / box.maxWidth * 2 - 1).clamp(-1.0, 1.0),
              (position.dy / box.maxHeight * 2 - 1).clamp(-1.0, 1.0),
            );
          });
        }

        return MouseRegion(
          onEnter: (event) => follow(event.localPosition),
          onHover: (event) => follow(event.localPosition),
          onExit: (_) => setState(() {
            _hovered = false;
            _pointer = Offset.zero;
          }),
          child: AnimatedScale(
            key: const ValueKey('artwork-hover-scale'),
            scale: active ? 1.025 : 1,
            duration: duration,
            curve: Curves.easeOutCubic,
            child: AnimatedSlide(
              offset: active ? const Offset(0, -.012) : Offset.zero,
              duration: duration,
              curve: Curves.easeOutCubic,
              child: TweenAnimationBuilder<Offset>(
                tween: Tween<Offset>(
                  begin: Offset.zero,
                  end: active ? _pointer : Offset.zero,
                ),
                duration: duration,
                curve: Curves.easeOutCubic,
                builder: (context, pointer, child) => Transform(
                  key: const ValueKey('artwork-hover-tilt'),
                  alignment: Alignment.center,
                  transform: Matrix4.identity()
                    ..setEntry(3, 2, .001)
                    ..rotateX(-pointer.dy * .035)
                    ..rotateY(pointer.dx * .035),
                  child: child,
                ),
                child: RepaintBoundary(child: widget.child),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The mini-player follows a sideways drag and dismisses on a committed swipe.
/// Seeking and buttons retain their own gesture recognizers inside the card.
class PlayerDockMotion extends StatefulWidget {
  const PlayerDockMotion({
    super.key,
    required this.child,
    required this.identity,
    required this.reducedMotion,
    required this.enabled,
    required this.onDismiss,
    required this.onExpandStart,
    required this.onExpandUpdate,
    required this.onExpandEnd,
    required this.onExpandCancel,
  });
  final Widget child;
  final Object identity;
  final bool reducedMotion, enabled;
  final Future<void> Function() onDismiss;
  final GestureDragStartCallback onExpandStart;
  final GestureDragUpdateCallback onExpandUpdate;
  final GestureDragEndCallback onExpandEnd;
  final GestureDragCancelCallback onExpandCancel;
  @override
  State<PlayerDockMotion> createState() => _PlayerDockMotionState();
}

class _PlayerDockMotionState extends State<PlayerDockMotion>
    with SingleTickerProviderStateMixin {
  late final _offset = AnimationController.unbounded(vsync: this);
  double _distance = 0;
  bool _dismissing = false;

  void _returnToRest([double velocity = 0]) {
    if (widget.reducedMotion) {
      _offset.value = 0;
    } else {
      _offset.animateWith(
        SpringSimulation(
          const SpringDescription(mass: 1, stiffness: 280, damping: 28),
          _offset.value,
          0,
          velocity.clamp(-1800.0, 1800.0),
        ),
      );
    }
  }

  void _settleSwipe(DragEndDetails details, double width) {
    final velocity = details.primaryVelocity ?? 0;
    final fling =
        _distance.abs() >= math.min(48, width * .14) &&
        velocity.abs() >= 900 &&
        velocity.sign == _distance.sign;
    if (_distance.abs() >= width * .52 || fling) {
      unawaited(_dismiss(_distance.sign, width));
    } else {
      _returnToRest(velocity);
    }
  }

  Future<void> _dismiss(double direction, double width) async {
    if (_dismissing) return;
    final identity = widget.identity;
    final target =
        direction * ((MediaQuery.sizeOf(context).width + width) / 2 + 12);
    setState(() => _dismissing = true);
    try {
      if (widget.reducedMotion) {
        _offset.value = target;
      } else {
        await _offset
            .animateTo(
              target,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
            )
            .orCancel;
      }
      if (mounted && widget.enabled && widget.identity == identity) {
        await widget.onDismiss();
      }
    } on TickerCanceled {
      // The dock was replaced or the gesture became unavailable.
    } finally {
      if (mounted) {
        _offset.value = 0;
        setState(() => _dismissing = false);
      }
    }
  }

  @override
  void didUpdateWidget(PlayerDockMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled ||
        widget.identity != oldWidget.identity ||
        widget.reducedMotion != oldWidget.reducedMotion) {
      _offset.stop();
      _offset.value = 0;
      _distance = 0;
    }
  }

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final enabled = widget.enabled && !_dismissing;
      return Semantics(
        container: true,
        explicitChildNodes: true,
        customSemanticsActions: enabled
            ? {
                const CustomSemanticsAction(
                  label: 'Dismiss playback queue',
                ): () =>
                    unawaited(_dismiss(1, box.maxWidth)),
              }
            : null,
        child: IgnorePointer(
          ignoring: _dismissing,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            dragStartBehavior: DragStartBehavior.down,
            onHorizontalDragStart: enabled
                ? (_) {
                    _offset.stop();
                    _distance = 0;
                  }
                : null,
            onHorizontalDragUpdate: enabled
                ? (details) {
                    _distance += details.delta.dx;
                    _offset.value = (_offset.value + details.delta.dx).clamp(
                      -box.maxWidth * .92,
                      box.maxWidth * .92,
                    );
                  }
                : null,
            onHorizontalDragEnd: enabled
                ? (details) => _settleSwipe(details, box.maxWidth)
                : null,
            onHorizontalDragCancel: enabled ? _returnToRest : null,
            onVerticalDragStart: enabled ? widget.onExpandStart : null,
            onVerticalDragUpdate: enabled ? widget.onExpandUpdate : null,
            onVerticalDragEnd: enabled ? widget.onExpandEnd : null,
            onVerticalDragCancel: enabled ? widget.onExpandCancel : null,
            child: AnimatedBuilder(
              animation: _offset,
              child: widget.child,
              builder: (context, child) => Transform.translate(
                key: const ValueKey('mini-player-drag'),
                offset: Offset(_offset.value, 0),
                child: child,
              ),
            ),
          ),
        ),
      );
    },
  );
}
