import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_motion.dart';
import 'app_theme.dart';

const _popupDuration = Duration(milliseconds: 180);
const _popupExitDuration = Duration(milliseconds: 140);
const _popupCurve = Curves.easeOutCubic;

final _openDialogs = Expando<_AuralisDialogRoute<Object?>>('Auralis dialogs');
final _popupFade = CurveTween(curve: _popupCurve);
final _popupScale = Tween<double>(begin: .975, end: 1).chain(_popupFade);

/// Bounds transient feedback on desktop and leaves room for floating controls.
void showAuralisNotice(
  BuildContext context,
  String message, {
  double bottomPadding = 12,
  bool replace = false,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  if (replace) messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      backgroundColor: Colors.transparent,
      elevation: 0,
      padding: EdgeInsets.zero,
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      behavior: SnackBarBehavior.floating,
      content: Builder(
        builder: (context) {
          final media = MediaQuery.of(context);
          final colors = Theme.of(context).colorScheme;
          final height = media.size.height - media.viewInsets.bottom;
          final inset = math.min(bottomPadding, math.max(0.0, height * .30));
          return Padding(
            padding: EdgeInsets.only(bottom: inset),
            child: Center(
              heightFactor: 1,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Material(
                  color: colors.surfaceContainerHigh,
                  shape: auralisSurfaceShape(colors, radius: 16),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: Text(
                      message,
                      style: Theme.of(context).textTheme.bodyMedium
                          ?.copyWith(color: colors.onSurface),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
}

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
            child: ScaleTransition(
              scale: animation.drive(_popupScale),
              child: child,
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
    this.actions = const [],
    this.width = 440,
    this.maxWidth,
    this.maxHeight,
    this.scrollable = true,
    this.scrollKey,
  });

  final Widget title, content;
  final Widget? description;
  final List<Widget> actions;
  final double width;
  final double? maxWidth, maxHeight;
  // Large lists supply their own bounded scroll view.
  final bool scrollable;
  final Key? scrollKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final motion = !AuralisMotion.disabledOf(context);
    final media = MediaQuery.of(context);
    final compact =
        media.size.height - media.viewInsets.vertical - media.padding.vertical <
        420;
    final surface = auralisDialogTheme(colors);
    const buttonSize = Size(64, 40);
    const buttonPadding = EdgeInsets.symmetric(horizontal: 14, vertical: 8);
    ButtonStyle compactButton(ButtonStyle? base) =>
        (base ?? const ButtonStyle()).copyWith(
          minimumSize: const WidgetStatePropertyAll(buttonSize),
          padding: const WidgetStatePropertyAll(buttonPadding),
        );
    final popupTheme = theme.copyWith(
      filledButtonTheme: FilledButtonThemeData(
        style: compactButton(theme.filledButtonTheme.style),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: compactButton(theme.outlinedButtonTheme.style),
      ),
      textButtonTheme: TextButtonThemeData(
        style: compactButton(theme.textButtonTheme.style),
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
                final gutter = box.maxWidth < 360 ? 12.0 : 18.0;
                final header = Padding(
                  padding: EdgeInsets.fromLTRB(
                    gutter,
                    compact ? 8 : 14,
                    gutter,
                    compact ? 6 : 10,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Semantics(
                        namesRoute: true,
                        container: true,
                        header: true,
                        child: DefaultTextStyle(
                          style: theme.textTheme.titleLarge!.copyWith(
                            color: colors.onSurface,
                            fontWeight: FontWeight.w700,
                            height: 1.18,
                          ),
                          child: title,
                        ),
                      ),
                      if (description case final detail?) ...[
                        const SizedBox(height: 4),
                        DefaultTextStyle(
                          style: theme.textTheme.bodyMedium!.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                          child: detail,
                        ),
                      ],
                    ],
                  ),
                );
                final body = Padding(
                  padding: EdgeInsets.fromLTRB(
                    gutter,
                    0,
                    gutter,
                    actions.isEmpty ? (compact ? 10 : 16) : 6,
                  ),
                  child: DefaultTextStyle(
                    style: theme.textTheme.bodyMedium!.copyWith(
                      color: colors.onSurface,
                    ),
                    child: content,
                  ),
                );
                final footer = Padding(
                  padding: EdgeInsets.fromLTRB(
                    gutter,
                    2,
                    gutter,
                    compact ? 6 : 10,
                  ),
                  child: OverflowBar(
                    alignment: MainAxisAlignment.end,
                    overflowAlignment: OverflowBarAlignment.end,
                    spacing: 8,
                    overflowSpacing: 4,
                    children: actions,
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
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!scrollable) header,
                    Flexible(
                      child: scrollable
                          ? SingleChildScrollView(
                              key: scrollKey,
                              primary: false,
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
                            )
                          : body,
                    ),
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
  const AuralisDialogIcon(this.icon, {super.key});

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: 34,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.primaryContainer,
          borderRadius: const BorderRadius.all(Radius.circular(10)),
        ),
        child: Icon(icon, size: 18, color: colors.onPrimaryContainer),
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

const _optionRadius = BorderRadius.all(Radius.circular(12));

RoundedRectangleBorder auralisOptionShape(
  ColorScheme colors, {
  bool selected = false,
}) => RoundedRectangleBorder(
  borderRadius: _optionRadius,
  side: BorderSide(
    color: selected
        ? colors.primary.withValues(alpha: .65)
        : colors.outlineVariant.withValues(alpha: .65),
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
) {
  final items = editableText.contextMenuButtonItems;
  if (items.isEmpty) return const SizedBox.shrink();
  final anchors = editableText.contextMenuAnchors;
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

Widget _textToolbarSurface(BuildContext context, Widget child) {
  final theme = auralisPopupMenuTheme(Theme.of(context).colorScheme);
  return TweenAnimationBuilder<double>(
    duration: AuralisMotion.disabledOf(context)
        ? Duration.zero
        : _popupDuration,
    curve: _popupCurve,
    tween: Tween(begin: 0, end: 1),
    builder: (_, opacity, child) => Opacity(opacity: opacity, child: child),
    child: Material(
      color: theme.color,
      shape: theme.shape,
      shadowColor: theme.shadowColor,
      elevation: theme.elevation!,
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: const EdgeInsets.all(4), child: child),
    ),
  );
}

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
      offset: const Offset(0, 6),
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
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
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
