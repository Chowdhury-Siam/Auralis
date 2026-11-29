import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';

import 'app_popups.dart';
import 'models.dart';

class LibraryRefresh extends StatefulWidget {
  const LibraryRefresh({
    super.key,
    required this.onRefresh,
    required this.child,
  });

  final Future<void> Function() onRefresh;
  final Widget child;

  @override
  State<LibraryRefresh> createState() => _LibraryRefreshState();
}

class _LibraryRefreshState extends State<LibraryRefresh> {
  ScrollPhysics? _basePhysics;
  late ScrollPhysics _refreshPhysics;

  @override
  Widget build(BuildContext context) {
    final behavior = ScrollConfiguration.of(context);
    final physics = behavior.getScrollPhysics(context);
    // A different physics instance makes Scrollable replace its position.
    // Keep it stable when rows, dock padding or refresh state change.
    if (!identical(_basePhysics, physics)) {
      _basePhysics = physics;
      _refreshPhysics = const AlwaysScrollableScrollPhysics().applyTo(physics);
    }
    return ScrollConfiguration(
      behavior: behavior.copyWith(
        physics: _refreshPhysics,
        dragDevices: {...behavior.dragDevices, PointerDeviceKind.mouse},
      ),
      child: RefreshIndicator(
        notificationPredicate: (notification) =>
            notification.depth == 0 &&
            notification.metrics.axis == Axis.vertical,
        onRefresh: widget.onRefresh,
        child: widget.child,
      ),
    );
  }
}

class LibraryLayout extends StatelessWidget {
  const LibraryLayout({
    super.key,
    required this.collections,
    required this.index,
    required this.onSelected,
    required this.body,
    this.collectionAction,
    this.searchButton,
    this.onSettings,
    this.menuKey,
    this.titleKey,
    this.indicatorKey,
    this.reducedMotion = false,
    this.keyboardOpen = false,
  });

  final List<(String, IconData)> collections;
  final int index;
  final ValueChanged<int> onSelected;
  final Widget body;
  final Widget? collectionAction, searchButton;
  final VoidCallback? onSettings;
  final Key? menuKey, titleKey, indicatorKey;
  final bool reducedMotion, keyboardOpen;

  @override
  Widget build(BuildContext context) {
    final (label, icon) = collections[index];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!keyboardOpen && MediaQuery.viewInsetsOf(context).bottom == 0) ...[
          _LibraryHeader(
            toolbar: LibraryToolbar(
              collection: LibraryCollectionMenu<int>(
                key: menuKey,
                titleKey: titleKey,
                title: label,
                icon: icon,
                tooltip: 'Library collection: $label',
                onSelected: onSelected,
                itemBuilder: (_) => [
                  for (final (i, (name, symbol)) in collections.indexed)
                    PopupMenuItem<int>(
                      value: i,
                      padding: EdgeInsets.zero,
                      child: AuralisMenuRow(
                        title: name,
                        icon: symbol,
                        selected: i == index,
                      ),
                    ),
                ],
              ),
              actions: [
                ?collectionAction,
                ?searchButton,
                if (onSettings != null)
                  IconButton(
                    tooltip: 'Settings',
                    onPressed: onSettings,
                    icon: const Icon(Icons.settings_outlined, size: 20),
                  ),
              ],
            ),
            tabs: _LibraryCollectionTabs(
              key: indicatorKey,
              collections: collections,
              index: index,
              onSelected: onSelected,
              reducedMotion: reducedMotion,
            ),
          ),
          const SizedBox(height: 8),
        ],
        Expanded(child: body),
      ],
    );
  }
}

class _LibraryHeader extends StatelessWidget {
  const _LibraryHeader({required this.toolbar, required this.tabs});

  final Widget toolbar, tabs;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(24);
    return ClipRRect(
      borderRadius: radius,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(color: colors.outlineVariant),
          gradient: LinearGradient(
            begin: AlignmentDirectional.topStart,
            end: AlignmentDirectional.bottomEnd,
            colors: [
              Color.lerp(
                colors.surfaceContainer,
                colors.primaryContainer,
                .55,
              )!,
              colors.surfaceContainerLow,
            ],
          ),
        ),
        child: Stack(
          children: [
            PositionedDirectional(
              top: -70,
              end: -42,
              width: 228,
              height: 228,
              child: IgnorePointer(
                child: CustomPaint(
                  painter: _LibraryRecordGrooves(
                    colors.primary.withValues(alpha: .13),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 5),
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [toolbar, const SizedBox(height: 4), tabs],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class LibraryToolbar extends StatelessWidget {
  const LibraryToolbar({
    super.key,
    required this.collection,
    required this.actions,
  });

  final Widget collection;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: collection,
          ),
        ),
        if (actions.isNotEmpty) ...[
          const SizedBox(width: 4),
          Material(
            color: colors.surfaceContainerLowest.withValues(alpha: .65),
            borderRadius: BorderRadius.circular(24),
            child: Row(mainAxisSize: MainAxisSize.min, children: actions),
          ),
        ],
      ],
    );
  }
}

class _LibraryRecordGrooves extends CustomPainter {
  const _LibraryRecordGrooves(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final groove = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (var radius = 26.0; radius <= size.shortestSide / 2; radius += 11) {
      canvas.drawCircle(center, radius, groove);
    }
    canvas.drawCircle(center, 5, groove);
  }

  @override
  bool shouldRepaint(_LibraryRecordGrooves oldDelegate) =>
      color != oldDelegate.color;
}

class _LibraryCollectionTabs extends StatelessWidget {
  const _LibraryCollectionTabs({
    super.key,
    required this.collections,
    required this.index,
    required this.onSelected,
    required this.reducedMotion,
  });

  final List<(String, IconData)> collections;
  final int index;
  final ValueChanged<int> onSelected;
  final bool reducedMotion;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final duration = reducedMotion || MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Material(
          color: colors.surfaceContainerLowest.withValues(alpha: .36),
          borderRadius: BorderRadius.circular(18),
          child: Row(
            children: [
              for (final (page, (label, icon)) in collections.indexed)
                Expanded(
                  child: Tooltip(
                    message: 'Show $label',
                    excludeFromSemantics: true,
                    child: Semantics(
                      button: true,
                      selected: index == page,
                      label: label,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(18),
                        onTap: () => onSelected(page),
                        child: SizedBox(
                          height: 44,
                          child: Center(
                            child: AnimatedContainer(
                              duration: duration,
                              width: index == page ? 50 : 34,
                              height: 32,
                              decoration: BoxDecoration(
                                color: index == page
                                    ? colors.primaryContainer
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: Icon(
                                icon,
                                size: 19,
                                color: index == page
                                    ? colors.onPrimaryContainer
                                    : colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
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
}

class LibraryPanel extends StatelessWidget {
  const LibraryPanel({super.key, this.panelKey, required this.child});

  final Key? panelKey;
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    key: panelKey,
    color: Theme.of(context).colorScheme.surfaceContainerLowest,
    borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
      child: child,
    ),
  );
}

class LibraryContentPanel extends StatelessWidget {
  const LibraryContentPanel({
    super.key,
    this.panelKey,
    this.search,
    this.details = const [],
    this.loading = false,
    required this.body,
  });

  final Key? panelKey;
  final Widget? search;
  final List<Widget> details;
  final bool loading;
  final Widget body;

  @override
  Widget build(BuildContext context) => LibraryPanel(
    panelKey: panelKey,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?search,
        ...details,
        if (search != null || details.isNotEmpty) const SizedBox(height: 8),
        if (loading) const LinearProgressIndicator(minHeight: 2),
        Expanded(child: body),
      ],
    ),
  );
}

class LibrarySortMenu extends StatelessWidget {
  const LibrarySortMenu({
    super.key,
    required this.selected,
    required this.options,
    required this.onSelected,
  });

  final LibrarySort selected;
  final Iterable<LibrarySort> options;
  final ValueChanged<LibrarySort> onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AuralisPopupMenu<LibrarySort>(
      tooltip: 'Sort Library',
      itemBuilder: (_) => [
        for (final sort in options)
          PopupMenuItem<LibrarySort>(
            value: sort,
            padding: EdgeInsets.zero,
            child: AuralisMenuRow(
              title: sort.label,
              selected: selected == sort,
            ),
          ),
      ],
      onSelected: onSelected,
      child: SizedBox.square(
        dimension: 48,
        child: Icon(
          Icons.sort_rounded,
          color: colors.onSurfaceVariant,
          size: 20,
        ),
      ),
    );
  }
}

class LibrarySortButton extends StatelessWidget {
  const LibrarySortButton({
    super.key,
    required this.selected,
    required this.options,
    required this.onSelected,
  });

  final LibrarySort selected;
  final Iterable<LibrarySort> options;
  final ValueChanged<LibrarySort> onSelected;

  Future<void> choose(BuildContext context) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final sort = await showAuralisDialog<LibrarySort>(
      context: context,
      builder: (context) => AuralisDialog(
        title: const Text('Library sort order'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final option in options)
              AuralisChoiceTile(
                selected: option == selected,
                title: Text(option.label),
                onTap: () => Navigator.pop(context, option),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (context.mounted && sort != null && sort != selected) onSelected(sort);
  }

  @override
  Widget build(BuildContext context) => IconButton.filledTonal(
    tooltip: 'Sort Library',
    onPressed: () => choose(context),
    icon: const Icon(Icons.sort_rounded, size: 20),
  );
}

class MusicLibraryRow extends StatelessWidget {
  const MusicLibraryRow({
    super.key,
    required this.title,
    required this.subtitle,
    required this.artwork,
    required this.onTap,
    this.titleKey,
    this.trailing,
    this.active = false,
  });

  final String title, subtitle;
  final Widget artwork;
  final VoidCallback onTap;
  final Key? titleKey;
  final Widget? trailing;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: active ? colors.surfaceContainerHigh : Colors.transparent,
      borderRadius: BorderRadius.circular(16),
      child: ListTile(
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        onTap: onTap,
        leading: SizedBox.square(dimension: 42, child: artwork),
        title: Text(
          title,
          key: titleKey,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: active ? colors.primary : null,
          ),
        ),
        subtitle: Text(
          subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
        ),
        trailing: trailing,
      ),
    );
  }
}

/// Shared paging behavior for the existing Music and Video collections.
class LibraryCollectionPager extends StatefulWidget {
  const LibraryCollectionPager({
    super.key,
    required this.index,
    required this.count,
    required this.onChanged,
    required this.itemBuilder,
    this.reducedMotion = false,
  });

  final int index, count;
  final ValueChanged<int> onChanged;
  final IndexedWidgetBuilder itemBuilder;
  final bool reducedMotion;

  @override
  State<LibraryCollectionPager> createState() => _LibraryCollectionPagerState();
}

class _LibraryCollectionPagerState extends State<LibraryCollectionPager> {
  late final _controller = PageController(initialPage: widget.index);
  int? _target;
  int? _reported;

  @override
  void didUpdateWidget(covariant LibraryCollectionPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.index == oldWidget.index) return;
    if (_reported == widget.index) {
      _reported = null;
      return;
    }
    final target = widget.index;
    _target = target;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_controller.hasClients ||
          widget.index != target ||
          _target != target) {
        return;
      }
      if (widget.reducedMotion || MediaQuery.disableAnimationsOf(context)) {
        _controller.jumpToPage(target);
      } else {
        _controller.animateToPage(
          target,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollStartNotification>(
        onNotification: (notification) {
          if (notification.depth == 0 && notification.dragDetails != null) {
            _target = null;
          }
          return false;
        },
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(
            dragDevices: {
              PointerDeviceKind.touch,
              PointerDeviceKind.mouse,
              PointerDeviceKind.trackpad,
              PointerDeviceKind.stylus,
              PointerDeviceKind.invertedStylus,
            },
          ),
          child: PageView.builder(
            controller: _controller,
            itemCount: widget.count,
            onPageChanged: (index) {
              if (_target != null) {
                if (_target == index) _target = null;
                return;
              }
              if (widget.index != index) {
                _reported = index;
                widget.onChanged(index);
              }
            },
            itemBuilder: (context, index) => _LibraryCollectionPage(
              child: _LibraryPageVisibility(
                controller: _controller,
                index: index,
                fallback: widget.index,
                child: widget.itemBuilder(context, index),
              ),
            ),
          ),
        ),
      );
}

/// Only the visible/offstage crossing changes widgets, not every scroll pixel.
/// PageView still lays out and animates each frame with the original timing.
class _LibraryPageVisibility extends StatefulWidget {
  const _LibraryPageVisibility({
    required this.controller,
    required this.index,
    required this.fallback,
    required this.child,
  });
  final PageController controller;
  final int index, fallback;
  final Widget child;

  @override
  State<_LibraryPageVisibility> createState() => _LibraryPageVisibilityState();
}

class _LibraryPageVisibilityState extends State<_LibraryPageVisibility> {
  late bool _visible;
  bool get _isVisible {
    final controller = widget.controller;
    final page =
        controller.hasClients && controller.position.hasContentDimensions
        ? controller.page ?? widget.fallback.toDouble()
        : widget.fallback.toDouble();
    return (page - widget.index).abs() < .9999;
  }

  @override
  void initState() {
    super.initState();
    _visible = _isVisible;
    widget.controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(_LibraryPageVisibility oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
    _visible = _isVisible;
  }

  void _changed() {
    final visible = _isVisible;
    if (_visible != visible) setState(() => _visible = visible);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Offstage(
    offstage: !_visible,
    child: TickerMode(enabled: _visible, child: widget.child),
  );
}

class _LibraryCollectionPage extends StatefulWidget {
  const _LibraryCollectionPage({required this.child});
  final Widget child;

  @override
  State<_LibraryCollectionPage> createState() => _LibraryCollectionPageState();
}

class _LibraryCollectionPageState extends State<_LibraryCollectionPage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

class LibraryPageIndicator extends StatelessWidget {
  const LibraryPageIndicator({
    super.key,
    required this.labels,
    required this.index,
    required this.onSelected,
    this.reducedMotion = false,
    this.compact = false,
  });

  final List<String> labels;
  final int index;
  final ValueChanged<int> onSelected;
  final bool reducedMotion;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (final (page, label) in labels.indexed)
          Tooltip(
            message: 'Show $label',
            child: Semantics(
              button: true,
              selected: index == page,
              label: '$label, collection ${page + 1} of ${labels.length}',
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () => onSelected(page),
                child: SizedBox(
                  width: 32,
                  height: compact ? 18 : 28,
                  child: Center(
                    child: AnimatedContainer(
                      duration:
                          reducedMotion ||
                              MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : const Duration(milliseconds: 180),
                      width: index == page ? 22 : 8,
                      height: 4,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(4),
                        color: index == page
                            ? colors.primary
                            : colors.outlineVariant,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// The Music Library collection selector.
class LibraryCollectionMenu<T> extends StatelessWidget {
  const LibraryCollectionMenu({
    super.key,
    required this.title,
    required this.icon,
    required this.tooltip,
    required this.itemBuilder,
    required this.onSelected,
    this.titleKey,
  });

  final String title, tooltip;
  final IconData icon;
  final PopupMenuItemBuilder<T> itemBuilder;
  final ValueChanged<T> onSelected;
  final Key? titleKey;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 245;
        final showIcon = constraints.maxWidth >= 170;
        return AuralisPopupMenu<T>(
          tooltip: tooltip,
          constraints: const BoxConstraints(minWidth: 160, maxWidth: 280),
          itemBuilder: itemBuilder,
          onSelected: onSelected,
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsetsDirectional.fromSTEB(5, 5, 3, 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (showIcon) ...[
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: colors.primaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      icon,
                      size: 20,
                      color: colors.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Flexible(
                  child: Text(
                    title,
                    key: titleKey,
                    style: TextStyle(
                      color: colors.onSurface,
                      fontSize: compact ? 21 : 26,
                      height: 1.12,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -.6,
                    ),
                  ),
                ),
                const SizedBox(width: 3),
                Icon(
                  Icons.expand_more_rounded,
                  color: colors.primary,
                  size: 20,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
