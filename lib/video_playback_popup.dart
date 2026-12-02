part of 'video_playback.dart';

class _VideoPanel extends StatelessWidget {
  const _VideoPanel({
    required this.title,
    required this.content,
    this.icon,
    this.detail,
    this.onBack,
    this.actions = const [],
    this.width = 440,
    this.maxHeight,
    this.scrollable = true,
  });

  final String title;
  final String? detail;
  final IconData? icon;
  final Widget content;
  final VoidCallback? onBack;
  final List<Widget> actions;
  final double width;
  final double? maxHeight;
  final bool scrollable;

  @override
  Widget build(BuildContext context) => AuralisDialog(
    title: AuralisDialogTitle(
      title,
      leading: onBack != null
          ? IconButton(
              onPressed: onBack,
              tooltip: 'Back to player controls',
              icon: const Icon(Icons.arrow_back_rounded, size: 18),
            )
          : icon == null
          ? null
          : AuralisDialogIcon(icon!),
      actions: const [AuralisDialogClose(tooltip: 'Close panel')],
    ),
    description: detail == null ? null : Text(detail!),
    content: content,
    actions: actions,
    width: width,
    maxHeight: maxHeight,
    scrollable: scrollable,
    scrollKey: ValueKey(title),
  );
}

class _VideoMenuRow extends StatelessWidget {
  const _VideoMenuRow({
    required this.label,
    required this.icon,
    required this.onTap,
    this.detail,
    this.selected,
    this.trailing,
  });

  final String label;
  final String? detail;
  final IconData icon;
  final VoidCallback onTap;
  final bool? selected;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => AuralisChoiceTile(
    title: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
    subtitle: detail == null
        ? null
        : Text(detail!, maxLines: 2, overflow: TextOverflow.ellipsis),
    leading: Icon(icon, size: 20),
    selected: selected ?? false,
    trailing:
        trailing ??
        (selected == null
            ? const Icon(Icons.chevron_right_rounded, size: 18)
            : null),
    onTap: onTap,
  );
}

class _VideoSectionLabel extends StatelessWidget {
  const _VideoSectionLabel(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
    child: Semantics(
      header: true,
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
          color: Theme.of(context).colorScheme.primary,
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
  );
}

class _VideoOption<T> {
  const _VideoOption(
    this.value,
    this.label,
    this.icon, {
    this.detail,
    this.selected,
    this.drawerShortcut = false,
  });

  final T value;
  final String label;
  final IconData icon;
  final String? detail;
  final bool? selected;
  final bool drawerShortcut;

  Widget row(ValueChanged<T> select) => _VideoMenuRow(
    label: label,
    icon: icon,
    detail: detail,
    selected: selected,
    onTap: () => select(value),
  );
}

class _VideoMenuGroup {
  const _VideoMenuGroup(this.title, this.detail, this.icon, this.items);

  final String title, detail;
  final IconData icon;
  final List<_VideoOption<_PanelAction>> items;
}
