import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_motion.dart';
import 'app_theme.dart';

Future<T?> showAuralisDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  final theme = Theme.of(context);
  return showDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierColor:
        theme.dialogTheme.barrierColor ??
        auralisDialogTheme(theme.colorScheme).barrierColor,
    animationStyle: AuralisMotion.disabledOf(context)
        ? AnimationStyle.noAnimation
        : null,
    builder: builder,
  );
}

/// The common layout for messages, confirmations, forms and compact lists.
class AuralisDialog extends StatelessWidget {
  const AuralisDialog({
    super.key,
    required this.title,
    required this.content,
    this.actions = const [],
    this.width = 440,
    this.maxWidth,
    this.scrollable = true,
  });

  final Widget title, content;
  final List<Widget> actions;
  final double width;
  final double? maxWidth;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final compact =
        MediaQuery.sizeOf(context).height -
            MediaQuery.viewInsetsOf(context).vertical <
        360;
    return DialogTheme(
      data: theme.dialogTheme.shape != null
          ? theme.dialogTheme
          : auralisDialogTheme(theme.colorScheme),
      child: AlertDialog(
        clipBehavior: Clip.antiAlias,
        insetPadding: compact
            ? const EdgeInsets.symmetric(horizontal: 16, vertical: 8)
            : null,
        constraints: maxWidth == null
            ? null
            : BoxConstraints(maxWidth: maxWidth!),
        title: title,
        titleTextStyle: theme.textTheme.titleLarge?.copyWith(
          color: theme.colorScheme.onSurface,
          fontWeight: FontWeight.w700,
        ),
        titlePadding: EdgeInsets.fromLTRB(
          20,
          compact ? 8 : 18,
          20,
          compact ? 4 : 12,
        ),
        content: SizedBox(width: width, child: content),
        contentPadding: EdgeInsets.fromLTRB(
          20,
          0,
          20,
          compact
              ? 8
              : actions.isEmpty
              ? 20
              : 12,
        ),
        actions: actions,
        actionsPadding: EdgeInsets.fromLTRB(16, 0, 16, compact ? 8 : 16),
        actionsOverflowButtonSpacing: 6,
        scrollable: scrollable,
      ),
    );
  }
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
      Expanded(child: Text(text)),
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

/// The inline version of an option card for compact, persistent selectors.
class AuralisChoiceChip extends StatelessWidget {
  const AuralisChoiceChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
  });

  final String label;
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
      label: Text(label),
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
  });

  final Widget title;
  final Widget? subtitle, leading, trailing;
  final VoidCallback? onTap;
  final bool selected, enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final shape = auralisOptionShape(colors, selected: selected);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: auralisOptionColor(colors, selected: selected),
        shape: shape,
        child: ListTile(
          shape: shape.copyWith(side: BorderSide.none),
          minTileHeight: 48,
          minVerticalPadding: 5,
          minLeadingWidth: 22,
          horizontalTitleGap: 8,
          contentPadding: const EdgeInsetsDirectional.symmetric(horizontal: 10),
          tileColor: Colors.transparent,
          selectedTileColor: Colors.transparent,
          textColor: colors.onSurface,
          iconColor: colors.onSurfaceVariant,
          titleTextStyle: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
          subtitleTextStyle: theme.textTheme.bodySmall,
          selected: selected,
          selectedColor: colors.onPrimaryContainer,
          enabled: enabled,
          leading: leading,
          title: title,
          subtitle: subtitle,
          trailing: trailing ?? (selected ? const _AuralisOptionCheck() : null),
          onTap: onTap,
        ),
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
    if (itemCount <= 6) {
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
        340.0,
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
          onPressed: () => Navigator.pop(context, false),
          child: Text(cancelLabel),
        ),
        FilledButton(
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
          : const AnimationStyle(duration: Duration(milliseconds: 170)),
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
