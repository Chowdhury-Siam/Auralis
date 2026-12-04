import 'package:flutter/material.dart';

import 'app_motion.dart';
import 'app_popups.dart';

class PreferenceIcon extends StatelessWidget {
  const PreferenceIcon(this.icon, {super.key});
  final IconData icon;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: colors.primaryContainer.withValues(alpha: .55),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(icon, size: 20, color: colors.primary),
    );
  }
}

class PreferenceCard extends StatelessWidget {
  const PreferenceCard({
    super.key,
    required this.child,
    this.selected = false,
    this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
  });

  final Widget child;
  final bool selected;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Material(
        color: colors.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: selected
                ? colors.primary.withValues(alpha: .48)
                : colors.outlineVariant.withValues(alpha: .55),
          ),
        ),
        animationDuration: AuralisMotion.disabledOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 140),
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

class PreferenceSection extends StatelessWidget {
  const PreferenceSection({super.key, required this.title, this.description});
  final String title;
  final String? description;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(4, 10, 4, 7),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(
              title,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (description != null)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                description!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class PreferenceSwitch extends StatelessWidget {
  const PreferenceSwitch({
    super.key,
    this.controlKey,
    required this.title,
    required this.value,
    required this.onChanged,
    this.icon,
    this.subtitle,
  });

  final Key? controlKey;
  final Widget title;
  final Widget? subtitle;
  final IconData? icon;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => PreferenceCard(
    selected: value,
    padding: EdgeInsets.zero,
    child: SwitchListTile(
      key: controlKey,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      contentPadding: const EdgeInsetsDirectional.fromSTEB(12, 1, 12, 1),
      secondary: icon == null ? null : PreferenceIcon(icon!),
      title: title,
      subtitle: subtitle,
      value: value,
      onChanged: onChanged,
    ),
  );
}

/// Stacks the control below its label when either column would become cramped.
class PreferenceControl extends StatelessWidget {
  const PreferenceControl({
    super.key,
    required this.title,
    required this.control,
    this.icon,
  });

  final String title;
  final IconData? icon;
  final Widget control;

  @override
  Widget build(BuildContext context) {
    final label = Row(
      spacing: 9,
      children: [
        if (icon != null) PreferenceIcon(icon!),
        Expanded(
          child: Text(title, style: Theme.of(context).textTheme.titleSmall),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        final scaledWidth = MediaQuery.textScalerOf(context).scale(14) / 14;
        if (box.maxWidth < 310 * scaledWidth) {
          return Column(
            spacing: 6,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [label, control],
          );
        }
        return Row(
          spacing: 12,
          children: [
            Expanded(flex: 5, child: label),
            Flexible(
              flex: 6,
              fit: FlexFit.tight,
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 340),
                  child: SizedBox(width: double.infinity, child: control),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// An anchored, bounded choice menu shared by Library, Settings and setup.
class ChoiceMenu<T> extends StatelessWidget {
  const ChoiceMenu({
    super.key,
    required this.title,
    required this.value,
    required this.values,
    required this.label,
    required this.onSelected,
    this.tonal = false,
    this.enabled = true,
  });
  final String title;
  final T value;
  final List<T> values;
  final String Function(T) label;
  final ValueChanged<T> onSelected;
  final bool tonal, enabled;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    // Integer menu results keep nullable choices distinct from dismissal.
    return AuralisPopupMenu<int>(
      enabled: enabled,
      tooltip: '$title: ${label(value)}',
      constraints: const BoxConstraints(minWidth: 160, maxWidth: 280),
      onSelected: (index) => onSelected(values[index]),
      itemBuilder: (_) => [
        for (var i = 0; i < values.length; i++)
          PopupMenuItem<int>(
            value: i,
            padding: EdgeInsets.zero,
            child: AuralisMenuRow(
              title: label(values[i]),
              selected: values[i] == value,
            ),
          ),
      ],
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: tonal ? colors.primaryContainer : colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: Text(
                label(value),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: tonal ? colors.onPrimaryContainer : colors.onSurface,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              Icons.expand_more_rounded,
              size: 18,
              color: tonal ? colors.onPrimaryContainer : colors.primary,
            ),
          ],
        ),
      ),
    );
  }
}

class PreferenceChoice<T> extends StatelessWidget {
  const PreferenceChoice({
    super.key,
    required this.title,
    required this.value,
    required this.values,
    required this.label,
    required this.onSelected,
    this.icon,
  });
  final String title;
  final T value;
  final List<T> values;
  final String Function(T) label;
  final ValueChanged<T> onSelected;
  final IconData? icon;
  @override
  Widget build(BuildContext context) => PreferenceCard(
    child: PreferenceControl(
      title: title,
      icon: icon,
      control: ChoiceMenu<T>(
        title: title,
        value: value,
        values: values,
        label: label,
        onSelected: onSelected,
      ),
    ),
  );
}

/// A compact row shared by the Settings directory and Video settings.
class SettingsActionTile extends StatelessWidget {
  const SettingsActionTile({
    super.key,
    this.tileKey,
    required this.icon,
    required this.title,
    this.subtitle,
    this.onTap,
    this.accent = false,
    this.destructive = false,
  });

  final Key? tileKey;
  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final bool accent, destructive;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PreferenceCard(
      selected: accent,
      padding: EdgeInsets.zero,
      child: ListTile(
        key: tileKey,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        minTileHeight: 52,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
        horizontalTitleGap: 10,
        leading: PreferenceIcon(icon),
        trailing: onTap == null
            ? null
            : Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: colors.primary,
              ),
        title: Text(
          title,
          style: Theme.of(context).textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
            color: destructive ? colors.error : colors.onSurface,
          ),
        ),
        subtitle: subtitle == null
            ? null
            : Text(
                subtitle!,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: colors.onSurfaceVariant),
              ),
        onTap: onTap,
      ),
    );
  }
}
