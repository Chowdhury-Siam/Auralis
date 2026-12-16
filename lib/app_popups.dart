import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_motion.dart';
import 'app_theme.dart';

const _popupDuration = Duration(milliseconds: 200);
const _popupExitDuration = Duration(milliseconds: 150);
const _popupCurve = Curves.easeOutQuart;

final _openDialogs = Expando<_AuralisDialogRoute<Object?>>('Auralis dialogs');
final _notices = Expando<_NoticeQueue>('Auralis notices');
final _popupFade = CurveTween(curve: _popupCurve);
final _dialogSlide = Tween<Offset>(
  begin: const Offset(0, -.055),
  end: Offset.zero,
).chain(_popupFade);
final _dialogScale = Tween(begin: .97, end: 1.0).chain(_popupFade);

AuralisNotice? showAuralisNotice(
  BuildContext context,
  String message, {
  bool replace = false,
  Duration duration = const Duration(seconds: 4),
  String? actionLabel,
  VoidCallback? onAction,
}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return null;
  final queue = _notices[overlay] ??= _NoticeQueue(overlay);
  final themes = InheritedTheme.capture(from: context, to: overlay.context);
  final motion = !AuralisMotion.disabledOf(context);
  late final AuralisNotice notice;
  notice = AuralisNotice._(
    queue,
    () => themes.wrap(
      _NoticePopup(
        key: ObjectKey(notice),
        message: message,
        duration: duration,
        motion: motion,
        actionLabel: actionLabel,
        onAction: onAction == null
            ? null
            : () {
                if (notice._done.isCompleted) return;
                notice.close();
                onAction();
              },
        close: notice.close,
      ),
    ),
  );
  queue.add(notice, replace: replace);
  return notice;
}

class AuralisNotice {
  AuralisNotice._(this._queue, this._build);

  final _NoticeQueue _queue;
  final Widget Function() _build;
  final _done = Completer<void>();

  Future<void> get closed => _done.future;
  void close() => _queue.remove(this);
}

class _NoticeQueue {
  _NoticeQueue(this.overlay);

  final OverlayState overlay;
  final _pending = <AuralisNotice>[];
  OverlayEntry? _entry;

  void add(AuralisNotice notice, {required bool replace}) {
    if (replace && _pending.isNotEmpty) {
      _pending.removeAt(0)._done.complete();
      _pending.insert(0, notice);
    } else {
      _pending.add(notice);
    }
    if (_entry case final entry?) {
      entry.markNeedsBuild();
    } else {
      final entry = _entry = OverlayEntry(
        builder: (_) => _pending.isEmpty
            ? const SizedBox.shrink()
            : _pending.first._build(),
      );
      overlay.insert(entry);
    }
  }

  void remove(AuralisNotice notice) {
    if (!_pending.remove(notice)) return;
    notice._done.complete();
    if (!overlay.mounted) return;
    if (_pending.isNotEmpty) {
      _entry?.markNeedsBuild();
    } else if (_entry case final entry?) {
      _entry = null;
      entry.remove();
      entry.dispose();
    }
  }
}

class _NoticePopup extends StatefulWidget {
  const _NoticePopup({
    super.key,
    required this.message,
    required this.duration,
    required this.motion,
    required this.actionLabel,
    required this.onAction,
    required this.close,
  });

  final String message;
  final Duration duration;
  final bool motion;
  final String? actionLabel;
  final VoidCallback? onAction;
  final VoidCallback close;

  @override
  State<_NoticePopup> createState() => _NoticePopupState();
}

class _NoticePopupState extends State<_NoticePopup> {
  Timer? _timer;
  bool _closing = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_closing) return;
    if (widget.onAction != null && MediaQuery.accessibleNavigationOf(context)) {
      _timer?.cancel();
      _timer = null;
    } else {
      _timer ??= Timer(widget.duration, _dismiss);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _dismiss() {
    if (_closing) return;
    _timer?.cancel();
    if (!widget.motion) {
      widget.close();
      return;
    }
    setState(() => _closing = true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final message = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 10,
      children: [
        const ExcludeSemantics(
          child: AuralisDialogIcon(Icons.info_outline_rounded, size: 30),
        ),
        Flexible(
          child: Semantics(
            liveRegion: true,
            child: Text(
              widget.message,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurface,
                height: 1.35,
              ),
            ),
          ),
        ),
      ],
    );
    final label = widget.actionLabel;
    final actions = label == null
        ? null
        : Wrap(
            spacing: 2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.tonal(
                onPressed: widget.onAction,
                style: FilledButton.styleFrom(minimumSize: const Size(48, 36)),
                child: Text(label),
              ),
              IconButton(
                tooltip: 'Dismiss notice',
                onPressed: _dismiss,
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            ],
          );
    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: TweenAnimationBuilder<double>(
            duration: widget.motion
                ? (_closing ? _popupExitDuration : _popupDuration)
                : Duration.zero,
            tween: Tween(begin: 0, end: _closing ? 0 : 1),
            curve: _popupCurve,
            onEnd: _closing ? widget.close : null,
            builder: (_, progress, child) => IgnorePointer(
              ignoring: _closing,
              child: Opacity(
                opacity: progress,
                child: Transform.translate(
                  offset: Offset(0, -22 * (1 - progress)),
                  child: child,
                ),
              ),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: AuralisOverlayCard(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: actions == null
                    ? message
                    : LayoutBuilder(
                        builder: (context, box) {
                          final textScale =
                              MediaQuery.textScalerOf(context).scale(14) / 14;
                          return box.maxWidth >= 400 * textScale
                              ? Row(
                                  mainAxisSize: MainAxisSize.min,
                                  spacing: 12,
                                  children: [
                                    Flexible(child: message),
                                    actions,
                                  ],
                                )
                              : Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  spacing: 4,
                                  children: [
                                    message,
                                    Align(
                                      alignment: AlignmentDirectional.centerEnd,
                                      child: actions,
                                    ),
                                  ],
                                );
                        },
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A small foreground surface used by banners and playback feedback.
class AuralisOverlayCard extends StatelessWidget {
  const AuralisOverlayCard({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.radius = 20,
    this.video = false,
    this.animateEntrance = false,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final bool video, animateEntrance;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final surface = Material(
      color: video
          ? Color.alphaBlend(
              colors.primary.withValues(alpha: .05),
              const Color(0xE61B1920),
            )
          : colors.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      elevation: 6,
      shadowColor: colors.shadow.withValues(alpha: .58),
      shape: auralisPopupShape(colors, radius: radius),
      clipBehavior: Clip.antiAlias,
      child: Ink(
        decoration: BoxDecoration(gradient: _popupLighting(colors)),
        child: Padding(padding: padding, child: child),
      ),
    );
    if (!animateEntrance || AuralisMotion.disabledOf(context)) return surface;
    return TweenAnimationBuilder<double>(
      duration: _popupDuration,
      curve: _popupCurve,
      tween: Tween(begin: 0, end: 1),
      builder: (_, progress, child) => Opacity(
        opacity: progress,
        child: Transform.translate(
          offset: Offset(0, -9 * (1 - progress)),
          child: child,
        ),
      ),
      child: surface,
    );
  }
}

LinearGradient _popupLighting(ColorScheme colors) => LinearGradient(
  begin: AlignmentDirectional.topStart,
  end: AlignmentDirectional.bottomEnd,
  colors: [colors.primary.withValues(alpha: .09), Colors.transparent],
);

Future<T?> showAuralisDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  bool waitForExit = false,
}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final navigatorContext = navigator.context;
  final source = ModalRoute.of(context);
  var previous = _openDialogs[navigator];
  // Follow-up routes wait for the current surface to leave. Other work can
  // begin as soon as the user chooses an action.
  while (previous?.closing == true) {
    if (source?.isCurrent != true) return null;
    await previous!.completed;
    previous = _openDialogs[navigator];
  }
  if (!context.mounted || (previous != null && source?.isCurrent != true)) {
    return null;
  }
  if (!navigatorContext.mounted) return null;
  final parent = previous;
  final themes = InheritedTheme.capture(from: context, to: navigatorContext);
  final colors = Theme.of(context).colorScheme;
  final motion = !AuralisMotion.disabledOf(context);
  final route = _AuralisDialogRoute<T>(
    motion: motion,
    barrierDismissible: barrierDismissible,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: parent != null && source == parent
        ? Colors.transparent
        : auralisDialogTheme(colors).barrierColor,
    pageBuilder: (_, _, _) =>
        SafeArea(child: themes.wrap(Builder(builder: builder))),
  );
  _openDialogs[navigator] = route;
  final result = navigator.push(route);
  final exited = route.completed.then<void>((_) {
    if (identical(_openDialogs[navigator], route)) {
      _openDialogs[navigator] = parent?.isActive == true ? parent : null;
    }
  });
  if (waitForExit) {
    final value = await result;
    await exited;
    return value;
  }
  unawaited(exited);
  return result;
}

class _AuralisDialogRoute<T> extends RawDialogRoute<T> {
  _AuralisDialogRoute({
    required this.motion,
    required super.barrierDismissible,
    required super.barrierLabel,
    required super.barrierColor,
    required super.pageBuilder,
  }) : super(
         requestFocus: true,
         traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
         transitionDuration: motion ? _popupDuration : Duration.zero,
       );

  final bool motion;
  bool closing = false;

  @override
  void didComplete(T? result) {
    closing = true;
    super.didComplete(result);
  }

  @override
  Duration get reverseTransitionDuration =>
      motion ? _popupExitDuration : Duration.zero;

  @override
  bool canTransitionTo(TransitionRoute<dynamic> nextRoute) =>
      nextRoute is _AuralisDialogRoute;

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => AnimatedBuilder(
    animation: secondaryAnimation,
    child: motion
        ? FadeTransition(
            opacity: animation.drive(_popupFade),
            child: SlideTransition(
              position: animation.drive(_dialogSlide),
              child: ScaleTransition(
                scale: animation.drive(_dialogScale),
                child: child,
              ),
            ),
          )
        : child,
    builder: (_, child) =>
        Offstage(offstage: !secondaryAnimation.isDismissed, child: child),
  );
}

/// Shared surface and layout for messages, forms and selection lists.
class AuralisDialog extends StatelessWidget {
  const AuralisDialog({
    super.key,
    required this.title,
    required this.content,
    this.description,
    this.icon,
    this.destructive = false,
    this.actions = const [],
    this.width = 440,
    this.maxWidth,
    this.maxHeight,
    this.scrollable = true,
    this.scrollKey,
    this.clampScroll = false,
  });

  final Widget title, content;
  final Widget? description;
  final IconData? icon;
  final bool destructive;
  final List<Widget> actions;
  final double width;
  final double? maxWidth, maxHeight;
  // Large lists supply their own bounded scroll view.
  final bool scrollable;
  final Key? scrollKey;
  final bool clampScroll;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final motion = !AuralisMotion.disabledOf(context);
    final media = MediaQuery.of(context);
    final availableHeight =
        media.size.height - media.viewInsets.vertical - media.padding.vertical;
    final textScale = media.textScaler.scale(14) / 14;
    final compact = availableHeight < 420 * math.max(1, textScale);
    final surface = auralisDialogTheme(colors);
    final accent = auralisPopupAccent(colors, destructive: destructive);
    const buttonSize = Size(64, 40);
    const buttonPadding = EdgeInsets.symmetric(horizontal: 17, vertical: 9);
    ButtonStyle popupButton(ButtonStyle? base, {bool filled = false}) =>
        (base ?? const ButtonStyle()).copyWith(
          minimumSize: const WidgetStatePropertyAll(buttonSize),
          padding: const WidgetStatePropertyAll(buttonPadding),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(filled ? 20 : 14),
            ),
          ),
          textStyle: WidgetStatePropertyAll(
            theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700),
          ),
          side: filled
              ? const WidgetStatePropertyAll(BorderSide.none)
              : base?.side,
        );
    final dimOutline = colors.outlineVariant.withValues(alpha: .8);
    final popupTheme = theme.copyWith(
      filledButtonTheme: FilledButtonThemeData(
        style: popupButton(theme.filledButtonTheme.style, filled: true),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: popupButton(theme.outlinedButtonTheme.style).copyWith(
          side: WidgetStateProperty.resolveWith(
            (states) => BorderSide(
              color: states.contains(WidgetState.disabled)
                  ? colors.outlineVariant.withValues(alpha: .45)
                  : dimOutline,
            ),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: popupButton(theme.textButtonTheme.style),
      ),
      inputDecorationTheme: theme.inputDecorationTheme.copyWith(
        filled: true,
        fillColor: WidgetStateColor.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return colors.surfaceContainerHighest.withValues(alpha: .30);
          }
          return states.contains(WidgetState.hovered)
              ? colors.surfaceContainer
              : colors.surfaceContainerLow;
        }),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 13,
        ),
        enabledBorder: auralisFieldBorder(
          radius: 13,
          side: BorderSide(color: dimOutline),
        ),
        focusedBorder: auralisFieldBorder(
          radius: 13,
          side: BorderSide(color: accent, width: 1.5),
        ),
        disabledBorder: auralisFieldBorder(
          radius: 13,
          side: BorderSide(color: colors.outlineVariant.withValues(alpha: .35)),
        ),
        errorBorder: auralisFieldBorder(
          radius: 13,
          side: BorderSide(color: colors.error),
        ),
        focusedErrorBorder: auralisFieldBorder(
          radius: 13,
          side: BorderSide(color: colors.error, width: 1.5),
        ),
        labelStyle: TextStyle(color: colors.onSurfaceVariant),
        floatingLabelStyle: TextStyle(
          color: accent,
          fontWeight: FontWeight.w600,
        ),
        hintStyle: TextStyle(
          color: colors.onSurfaceVariant.withValues(alpha: .82),
        ),
        prefixIconColor: colors.onSurfaceVariant,
        suffixIconColor: colors.onSurfaceVariant,
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: accent,
        selectionColor: accent.withValues(alpha: .27),
        selectionHandleColor: accent,
      ),
    );
    return DialogTheme(
      data: surface,
      child: Dialog(
        alignment: Alignment.center,
        clipBehavior: Clip.antiAlias,
        insetAnimationDuration: motion
            ? const Duration(milliseconds: 120)
            : Duration.zero,
        insetAnimationCurve: _popupCurve,
        insetPadding: EdgeInsets.symmetric(
          horizontal: compact ? 12 : 20,
          vertical: compact ? 8 : 20,
        ),
        constraints: BoxConstraints(
          maxWidth: maxWidth ?? width,
          maxHeight: maxHeight ?? 680,
        ),
        child: Theme(
          data: popupTheme,
          child: SizedBox(
            width: width,
            child: LayoutBuilder(
              builder: (context, box) {
                final gutter = box.maxWidth < 360 ? 14.0 : 22.0;
                final titleStyle =
                    (compact
                            ? theme.textTheme.titleMedium!
                            : theme.textTheme.titleLarge!)
                        .copyWith(
                          color: colors.onSurface,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -.35,
                          height: 1.16,
                        );
                final heading = Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  spacing: 4,
                  children: [
                    Semantics(
                      namesRoute: true,
                      container: true,
                      header: true,
                      child: DefaultTextStyle(style: titleStyle, child: title),
                    ),
                    if (description case final detail?)
                      DefaultTextStyle(
                        style: theme.textTheme.bodyMedium!.copyWith(
                          color: colors.onSurfaceVariant,
                          height: 1.3,
                        ),
                        child: detail,
                      ),
                  ],
                );
                final header = DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        accent.withValues(alpha: .115),
                        Colors.transparent,
                      ],
                    ),
                  ),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      gutter,
                      compact ? 11 : 18,
                      gutter,
                      compact ? 9 : 14,
                    ),
                    child: icon == null
                        ? heading
                        : Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            spacing: 11,
                            children: [
                              ExcludeSemantics(
                                child: AuralisDialogIcon(
                                  icon!,
                                  destructive: destructive,
                                  size: compact ? 34 : 42,
                                ),
                              ),
                              Expanded(child: heading),
                            ],
                          ),
                  ),
                );
                final body = Padding(
                  padding: EdgeInsets.fromLTRB(
                    gutter,
                    0,
                    gutter,
                    actions.isEmpty ? (compact ? 12 : 20) : (compact ? 8 : 14),
                  ),
                  child: DefaultTextStyle(
                    style: theme.textTheme.bodyMedium!.copyWith(
                      color: colors.onSurface,
                      height: 1.4,
                    ),
                    child: content,
                  ),
                );
                final footer = DecoratedBox(
                  decoration: BoxDecoration(
                    color: Color.alphaBlend(
                      accent.withValues(alpha: .035),
                      colors.surfaceContainerLow,
                    ),
                    border: Border(top: BorderSide(color: dimOutline)),
                  ),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      gutter,
                      compact ? 4 : 8,
                      gutter,
                      compact ? 4 : 9,
                    ),
                    child: OverflowBar(
                      alignment: MainAxisAlignment.end,
                      overflowAlignment: OverflowBarAlignment.end,
                      spacing: 8,
                      overflowSpacing: 4,
                      children: actions,
                    ),
                  ),
                );
                final actionHeight = math.max(
                  52,
                  media.textScaler.scale(20) + 28,
                );
                final pinActions =
                    !scrollable ||
                    box.maxHeight >=
                        math.max(176, actions.length * actionHeight + 64);
                Widget scrollBody() {
                  final view = SingleChildScrollView(
                    key: scrollKey,
                    primary: false,
                    physics: clampScroll ? const ClampingScrollPhysics() : null,
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        header,
                        body,
                        if (actions.isNotEmpty && !pinActions) footer,
                      ],
                    ),
                  );
                  return clampScroll
                      ? ScrollConfiguration(
                          behavior: ScrollConfiguration.of(context)
                              .copyWith(overscroll: false),
                          child: view,
                        )
                      : view;
                }

                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!scrollable) header,
                    Flexible(child: scrollable ? scrollBody() : body),
                    if (actions.isNotEmpty && pinActions) footer,
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class AuralisDialogIcon extends StatelessWidget {
  const AuralisDialogIcon(
    this.icon, {
    super.key,
    this.destructive = false,
    this.size = 40,
  });

  final IconData icon;
  final bool destructive;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fill = destructive ? colors.errorContainer : colors.primaryContainer;
    final foreground = destructive
        ? colors.onErrorContainer
        : colors.onPrimaryContainer;
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: fill,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color.alphaBlend(colors.onSurface.withValues(alpha: .09), fill),
              fill,
            ],
          ),
          border: Border.all(color: foreground.withValues(alpha: .15)),
          borderRadius: BorderRadius.circular(size * .34),
        ),
        child: Icon(icon, size: size * .52, color: foreground),
      ),
    );
  }
}

class AuralisDialogClose extends StatelessWidget {
  const AuralisDialogClose({super.key, this.tooltip = 'Close dialog'});

  final String tooltip;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    style: IconButton.styleFrom(
      backgroundColor: Theme.of(context).colorScheme.onSurface
          .withValues(alpha: .065),
      minimumSize: const Size.square(36),
      padding: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
    ),
    icon: const Icon(Icons.close_rounded, size: 18),
    onPressed: () => Navigator.maybePop(context),
  );
}

class AuralisDialogTitle extends StatelessWidget {
  const AuralisDialogTitle(
    this.text, {
    super.key,
    this.leading,
    this.actions = const [],
  });

  final String text;
  final Widget? leading;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      if (leading case final icon?) ...[icon, const SizedBox(width: 10)],
      Expanded(child: Text(text, maxLines: 3, overflow: TextOverflow.ellipsis)),
      ...actions,
    ],
  );
}

const _optionRadius = BorderRadius.all(Radius.circular(14));

RoundedRectangleBorder auralisOptionShape(
  ColorScheme colors, {
  bool selected = false,
}) => RoundedRectangleBorder(
  borderRadius: _optionRadius,
  side: BorderSide(
    color: selected
        ? colors.primary.withValues(alpha: .65)
        : colors.outlineVariant.withValues(alpha: .55),
  ),
);

Color auralisOptionColor(ColorScheme colors, {bool selected = false}) =>
    selected ? colors.primaryContainer : colors.surfaceContainer;

class AuralisOptionCard extends StatelessWidget {
  const AuralisOptionCard({
    super.key,
    required this.child,
    this.selected = false,
    this.destructive = false,
  });

  final Widget child;
  final bool selected, destructive;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: destructive
            ? Color.alphaBlend(
                colors.errorContainer.withValues(alpha: .36),
                colors.surfaceContainer,
              )
            : auralisOptionColor(colors, selected: selected),
        shape: auralisOptionShape(colors, selected: selected),
        animationDuration: AuralisMotion.disabledOf(context)
            ? Duration.zero
            : _popupExitDuration,
        clipBehavior: Clip.antiAlias,
        child: child,
      ),
    );
  }
}

class AuralisSwitchTile extends StatelessWidget {
  const AuralisSwitchTile({
    super.key,
    this.controlKey,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
  });

  final Key? controlKey;
  final Widget title;
  final Widget? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => AuralisOptionCard(
    selected: value,
    child: SwitchListTile(
      key: controlKey,
      contentPadding: const EdgeInsetsDirectional.symmetric(horizontal: 10),
      title: title,
      subtitle: subtitle,
      value: value,
      onChanged: onChanged,
    ),
  );
}

/// The inline version of an option card for compact, persistent selectors.
class AuralisChoiceChip extends StatelessWidget {
  const AuralisChoiceChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
    this.icon,
    this.showCheckmark = true,
  });

  final String label;
  final IconData? icon;
  final bool showCheckmark;
  final bool selected;
  final VoidCallback onSelected;

  static final _noAnimation = ChipAnimationStyle(
    selectAnimation: AnimationStyle.noAnimation,
    avatarDrawerAnimation: AnimationStyle.noAnimation,
  );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final shape = auralisOptionShape(colors, selected: selected);
    final foreground = selected ? colors.onPrimaryContainer : colors.onSurface;
    return ChoiceChip(
      label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      avatar: icon == null ? null : Icon(icon, size: 16, color: foreground),
      showCheckmark: showCheckmark,
      selected: selected,
      onSelected: (_) => onSelected(),
      shape: shape,
      side: shape.side,
      backgroundColor: auralisOptionColor(colors),
      selectedColor: auralisOptionColor(colors, selected: true),
      checkmarkColor: foreground,
      labelStyle: TextStyle(color: foreground),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      chipAnimationStyle: AuralisMotion.disabledOf(context)
          ? _noAnimation
          : null,
    );
  }
}

class AuralisChoiceTile extends StatelessWidget {
  const AuralisChoiceTile({
    super.key,
    required this.title,
    required this.onTap,
    this.subtitle,
    this.leading,
    this.trailing,
    this.selected = false,
    this.enabled = true,
    this.emphasized = false,
    this.destructive = false,
  });

  final Widget title;
  final Widget? subtitle, leading, trailing;
  final VoidCallback? onTap;
  final bool selected, enabled, emphasized, destructive;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final highlighted = selected || emphasized;
    final foreground = destructive
        ? colors.error
        : highlighted
        ? colors.onPrimaryContainer
        : colors.onSurface;
    return AuralisOptionCard(
      selected: highlighted,
      destructive: destructive,
      child: ListTile(
        minTileHeight: 48,
        minVerticalPadding: 5,
        minLeadingWidth: 20,
        horizontalTitleGap: 8,
        contentPadding: const EdgeInsetsDirectional.symmetric(horizontal: 10),
        tileColor: Colors.transparent,
        selectedTileColor: Colors.transparent,
        textColor: foreground,
        iconColor: highlighted || destructive
            ? foreground
            : colors.onSurfaceVariant,
        titleTextStyle: theme.textTheme.bodyMedium?.copyWith(
          fontWeight: highlighted ? FontWeight.w700 : FontWeight.w500,
        ),
        subtitleTextStyle: theme.textTheme.bodySmall,
        selected: selected,
        selectedColor: foreground,
        enabled: enabled,
        leading: leading,
        title: title,
        subtitle: subtitle,
        trailing: trailing ?? (selected ? const _AuralisOptionCheck() : null),
        onTap: onTap,
      ),
    );
  }
}

/// Short pickers size to their contents. Longer pickers lay out visible rows.
class AuralisChoiceList extends StatelessWidget {
  const AuralisChoiceList({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) {
    if (itemCount <= 8) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [for (var i = 0; i < itemCount; i++) itemBuilder(context, i)],
      );
    }
    final media = MediaQuery.of(context);
    return SizedBox(
      height: ((media.size.height - media.viewInsets.vertical) * .5).clamp(
        90.0,
        420.0,
      ),
      child: ListView.builder(
        primary: false,
        padding: EdgeInsets.zero,
        itemCount: itemCount,
        itemBuilder: itemBuilder,
      ),
    );
  }
}

class _AuralisOptionCheck extends StatelessWidget {
  const _AuralisOptionCheck();

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Icon(
      Icons.check_rounded,
      size: 18,
      color: Theme.of(context).colorScheme.onPrimaryContainer,
    ),
  );
}

Future<bool?> confirmAuralisAction(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  String cancelLabel = 'Cancel',
  bool destructive = false,
}) => showAuralisDialog<bool>(
  context: context,
  builder: (context) {
    final colors = Theme.of(context).colorScheme;
    return AuralisDialog(
      title: Text(title),
      icon: destructive ? Icons.warning_amber_rounded : Icons.task_alt_rounded,
      destructive: destructive,
      content: Text(message),
      actions: [
        TextButton(
          autofocus: destructive,
          onPressed: () => Navigator.pop(context, false),
          child: Text(cancelLabel),
        ),
        FilledButton(
          autofocus: !destructive,
          style: destructive
              ? FilledButton.styleFrom(
                  backgroundColor: colors.error,
                  foregroundColor: colors.onError,
                )
              : null,
          onPressed: () => Navigator.pop(context, true),
          child: Text(confirmLabel),
        ),
      ],
    );
  },
);

/// Uses Flutter's editing actions and selection anchors with the app's cards.
Widget auralisTextContextMenu(
  BuildContext context,
  EditableTextState editableText,
) => _selectionToolbar(
  context,
  editableText.contextMenuButtonItems,
  editableText.contextMenuAnchors,
);

Widget auralisSelectionContextMenu(
  BuildContext context,
  SelectableRegionState selection,
) => _selectionToolbar(
  context,
  selection.contextMenuButtonItems,
  selection.contextMenuAnchors,
);

Widget _selectionToolbar(
  BuildContext context,
  List<ContextMenuButtonItem> items,
  TextSelectionToolbarAnchors anchors,
) {
  if (items.isEmpty) return const SizedBox.shrink();
  final platform = Theme.of(context).platform;
  final desktop =
      platform == TargetPlatform.windows ||
      platform == TargetPlatform.linux ||
      platform == TargetPlatform.macOS;
  final buttons = [
    for (final item in items)
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: AuralisOptionCard(
          child: TextButton(
            onPressed: item.onPressed,
            style: TextButton.styleFrom(
              alignment: desktop ? AlignmentDirectional.centerStart : null,
              minimumSize: const Size(48, 40),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              shape: auralisOptionShape(Theme.of(context).colorScheme),
            ),
            child: Text(
              AdaptiveTextSelectionToolbar.getButtonLabel(context, item),
            ),
          ),
        ),
      ),
  ];
  if (!desktop) {
    return TextSelectionToolbar(
      anchorAbove: anchors.primaryAnchor,
      anchorBelow: anchors.secondaryAnchor ?? anchors.primaryAnchor,
      toolbarBuilder: _textToolbarSurface,
      children: buttons,
    );
  }
  final top = MediaQuery.paddingOf(context).top + 8;
  return Padding(
    padding: EdgeInsets.fromLTRB(8, top, 8, 8),
    child: CustomSingleChildLayout(
      delegate: DesktopTextSelectionToolbarLayoutDelegate(
        anchor: anchors.primaryAnchor - Offset(8, top),
      ),
      child: _textToolbarSurface(
        context,
        SizedBox(
          width: 168,
          child: SingleChildScrollView(
            primary: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: buttons,
            ),
          ),
        ),
      ),
    ),
  );
}

Widget _textToolbarSurface(BuildContext context, Widget child) =>
    TweenAnimationBuilder<double>(
      duration: AuralisMotion.disabledOf(context)
          ? Duration.zero
          : _popupDuration,
      curve: _popupCurve,
      tween: Tween(begin: 0, end: 1),
      builder: (_, opacity, child) => Opacity(opacity: opacity, child: child),
      child: AuralisOverlayCard(padding: const EdgeInsets.all(5), child: child),
    );

class AuralisPopupMenu<T> extends StatelessWidget {
  const AuralisPopupMenu({
    super.key,
    required this.tooltip,
    required this.itemBuilder,
    required this.onSelected,
    this.constraints = const BoxConstraints(minWidth: 180, maxWidth: 300),
    this.icon,
    this.child,
    this.enabled = true,
  });

  final String tooltip;
  final PopupMenuItemBuilder<T> itemBuilder;
  final PopupMenuItemSelected<T> onSelected;
  final BoxConstraints constraints;
  final Widget? icon, child;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final popup = auralisPopupMenuTheme(theme.colorScheme);
    return PopupMenuButton<T>(
      tooltip: tooltip,
      itemBuilder: (context) {
        final items = itemBuilder(context);
        return items.length > 12
            ? [_AuralisLongMenu<T>(items, width: constraints.maxWidth)]
            : items;
      },
      onSelected: onSelected,
      enabled: enabled,
      constraints: constraints,
      color: popup.color,
      shape: popup.shape,
      elevation: popup.elevation,
      shadowColor: popup.shadowColor,
      surfaceTintColor: popup.surfaceTintColor,
      menuPadding: popup.menuPadding,
      requestFocus: true,
      popUpAnimationStyle: AuralisMotion.disabledOf(context)
          ? AnimationStyle.noAnimation
          : const AnimationStyle(
              duration: _popupDuration,
              reverseDuration: _popupExitDuration,
              curve: _popupCurve,
              reverseCurve: _popupCurve,
            ),
      position: PopupMenuPosition.under,
      offset: const Offset(0, 7),
      clipBehavior: Clip.antiAlias,
      icon: icon,
      child: child,
    );
  }
}

// Flutter measures each PopupMenuEntry. Give long menus one bounded,
// lazily-built viewport while keeping the native anchor and route behavior.
class _AuralisLongMenu<T> extends PopupMenuEntry<T> {
  const _AuralisLongMenu(this.items, {required this.width});

  final List<PopupMenuEntry<T>> items;
  final double width;

  @override
  double get height => 384;

  @override
  bool represents(T? value) => false;

  @override
  State<_AuralisLongMenu<T>> createState() => _AuralisLongMenuState<T>();
}

class _AuralisLongMenuState<T> extends State<_AuralisLongMenu<T>> {
  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final availableHeight =
        media.size.height -
        math.max(media.viewPadding.top, media.viewInsets.top) -
        math.max(media.viewPadding.bottom, media.viewInsets.bottom) -
        28;
    return SizedBox(
      width: widget.width,
      height: availableHeight.clamp(0.0, widget.height),
      child: ListView.builder(
        primary: false,
        padding: EdgeInsets.zero,
        itemCount: widget.items.length,
        itemBuilder: (context, index) => Material(
          type: MaterialType.transparency,
          child: widget.items[index],
        ),
      ),
    );
  }
}

/// Shared content for command and choice rows in anchored menus.
class AuralisMenuRow extends StatelessWidget {
  const AuralisMenuRow({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.trailing,
    this.selected,
    this.enabled = true,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final Widget? trailing;
  final bool? selected;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final active = selected == true;
    final foreground = !enabled
        ? colors.onSurface.withValues(alpha: .45)
        : active
        ? colors.onPrimaryContainer
        : colors.onSurface;
    return Semantics(
      selected: selected,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Ink(
            decoration: ShapeDecoration(
              color: auralisOptionColor(colors, selected: active),
              shape: auralisOptionShape(colors, selected: active),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 42),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 3,
                ),
                child: Row(
                  children: [
                    if (icon != null) ...[
                      Icon(
                        icon,
                        size: 18,
                        color: enabled && !active
                            ? colors.onSurfaceVariant
                            : foreground,
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: foreground,
                              fontWeight: active
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              height: 1.2,
                            ),
                          ),
                          if (subtitle case final text?) ...[
                            const SizedBox(height: 1),
                            Text(
                              text,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: enabled && !active
                                    ? colors.onSurfaceVariant
                                    : foreground,
                                height: 1.2,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (selected != null) ...[
                      const SizedBox(width: 6),
                      SizedBox.square(
                        dimension: 18,
                        child: active ? const _AuralisOptionCheck() : null,
                      ),
                    ],
                    ?trailing,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
