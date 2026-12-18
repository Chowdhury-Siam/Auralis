import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// The origin stays mounted. Only a small, pre-blurred image is composited
/// over it while the player moves.
class PlayerOriginSnapshot extends StatefulWidget {
  const PlayerOriginSnapshot({
    super.key,
    required this.enabled,
    required this.dismissal,
    required this.child,
  });

  final bool enabled;
  final Animation<double> dismissal;
  final Widget child;

  @override
  State<PlayerOriginSnapshot> createState() => _PlayerOriginSnapshotState();
}

class _PlayerOriginSnapshotState extends State<PlayerOriginSnapshot> {
  final _boundary = GlobalKey();
  ui.Image? _blurred;
  Size? _size;
  bool _requested = false;
  bool _capturing = false;
  int _generation = 0;

  void _reset(Size size) {
    _generation++;
    _requested = false;
    _size = size;
    _blurred?.dispose();
    _blurred = null;
  }

  Future<void> _prepareBlur(int generation, Size size) async {
    if (!mounted || generation != _generation || !widget.enabled) return;
    final boundary = _boundary.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary || !boundary.hasSize) return;
    final scale = math.min(.5, 640 / size.longestSide);
    _capturing = true;
    try {
      final sharp = await boundary.toImage(pixelRatio: scale);
      try {
        if (!mounted || generation != _generation) return;
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.drawImage(
          sharp,
          Offset.zero,
          Paint()
            ..imageFilter = ui.ImageFilter.blur(
              sigmaX: 8 * scale,
              sigmaY: 8 * scale,
              tileMode: ui.TileMode.clamp,
            ),
        );
        final picture = recorder.endRecording();
        try {
          final blurred = await picture.toImage(sharp.width, sharp.height);
          if (!mounted || generation != _generation) {
            blurred.dispose();
            return;
          }
          setState(() => _blurred = blurred);
        } finally {
          picture.dispose();
        }
      } finally {
        sharp.dispose();
      }
    } catch (_) {
      // Keep the retained live page visible if capture is unavailable.
    } finally {
      _capturing = false;
      if (mounted && generation != _generation && widget.enabled) {
        setState(() {});
      }
    }
  }

  @override
  void dispose() {
    _blurred?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => AnimatedBuilder(
      animation: widget.dismissal,
      child: RepaintBoundary(
        key: _boundary,
        child: KeyedSubtree(
          key: const ValueKey('player-origin-live'),
          child: widget.child,
        ),
      ),
      builder: (context, child) {
        final size = constraints.biggest;
        if (_size != size || (!widget.enabled && _requested)) _reset(size);
        final dismissal = widget.dismissal.value;
        // Capture as soon as the live origin is painted on entry. Keep the
        // result until Now Playing closes so the return starts with it ready.
        if (widget.enabled &&
            dismissal > 0 &&
            !_requested &&
            !_capturing &&
            size.isFinite &&
            !size.isEmpty) {
          _requested = true;
          final generation = _generation;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            unawaited(_prepareBlur(generation, size));
          });
        }
        final blurred = widget.enabled && dismissal > 0 && dismissal < 1
            ? _blurred
            : null;
        final amount = blurred == null
            ? 0.0
            : const Interval(
                .025,
                .24,
                curve: Curves.easeOut,
              ).transform(1 - dismissal);
        return Stack(
          fit: StackFit.passthrough,
          children: [
            Opacity(opacity: amount == 1 ? 0 : 1, child: child),
            if (blurred != null && amount > 0)
              Positioned.fill(
                child: IgnorePointer(
                  child: RawImage(
                    key: const ValueKey('player-origin-blurred-image'),
                    image: blurred,
                    fit: BoxFit.fill,
                    opacity: AlwaysStoppedAnimation(amount),
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );
}
