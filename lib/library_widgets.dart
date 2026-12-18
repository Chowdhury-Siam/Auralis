import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;

import 'app_popups.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'models.dart';

int libraryRowColumns(BuildContext context, double width, int itemCount) =>
    width >= 960 &&
        itemCount > 1 &&
        MediaQuery.textScalerOf(context).scale(16) <= 24
    ? 2
    : 1;

/// A lazy list row can hold two items without giving either a fixed height.
Widget libraryRowGroup({
  required int row,
  required int columns,
  required int itemCount,
  required Widget Function(int) itemBuilder,
}) {
  if (columns == 1) return itemBuilder(row);
  final first = row * columns;
  return Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 12,
    children: [
      for (var column = 0; column < columns; column++)
        Expanded(
          child: first + column < itemCount
              ? itemBuilder(first + column)
              : const SizedBox.shrink(),
        ),
    ],
  );
}

class LibraryRefresh extends StatefulWidget {
  const LibraryRefresh({
    super.key,
    this.onRefresh,
    required this.child,
    this.jumpButton = false,
    this.horizontal = false,
    this.bottomInset = 8,
  });

  final Future<void> Function()? onRefresh;
  final Widget child;
  final bool jumpButton, horizontal;
  final double bottomInset;

  @override
  State<LibraryRefresh> createState() => _LibraryRefreshState();
}

class _LibraryRefreshState extends State<LibraryRefresh> {
  ScrollPhysics? _basePhysics;
  late ScrollPhysics _refreshPhysics;
  ScrollPosition? _position;
  Timer? _idle;
  double _distance = 0;
  bool? _jumpToStart;
  bool _jumping = false;

  @override
  void didUpdateWidget(covariant LibraryRefresh oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.horizontal != oldWidget.horizontal) {
      _position = null;
      _jumpToStart = null;
      _distance = 0;
    }
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0 ||
        _jumping ||
        notification is! ScrollUpdateNotification) {
      return false;
    }
    final source = notification.context;
    final position = source == null
        ? null
        : Scrollable.maybeOf(source)?.position;
    if (position == null || notification.scrollDelta == null) return false;
    if (!identical(position, _position)) {
      _position = position;
      _distance = 0;
      _jumpToStart = null;
    }
    final delta = notification.scrollDelta!;
    if (delta.sign != _distance.sign) _distance = 0;
    _distance += delta;
    _idle?.cancel();
    _idle = Timer(const Duration(milliseconds: 300), () => _distance = 0);
    bool? target = _jumpToStart;
    if (_distance.abs() >=
        math.max(180, notification.metrics.viewportDimension * .65)) {
      target = _distance > 0;
    }
    if ((target == true && notification.metrics.extentBefore < 40) ||
        (target == false && notification.metrics.extentAfter < 40)) {
      target = null;
    }
    if (target != _jumpToStart) setState(() => _jumpToStart = target);
    return false;
  }

  Future<void> _jump() async {
    final position = _position;
    final toStart = _jumpToStart;
    if (position == null || toStart == null || !position.hasContentDimensions) {
      return;
    }
    setState(() => _jumpToStart = null);
    _distance = 0;
    _jumping = true;
    final target = toStart
        ? position.minScrollExtent
        : position.maxScrollExtent;
    try {
      if (AuralisMotion.disabledOf(context)) {
        position.jumpTo(target);
      } else {
        await position.animateTo(
          target,
          duration: const Duration(milliseconds: 320),
          curve: Curves.easeOutCubic,
        );
      }
      if (!toStart &&
          mounted &&
          identical(position, _position) &&
          position.pixels >= target - 1 &&
          position.extentAfter > 1) {
        position.jumpTo(position.maxScrollExtent);
      }
    } finally {
      _jumping = false;
    }
  }

  @override
  void dispose() {
    _idle?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final behavior = ScrollConfiguration.of(context);
    final onRefresh = widget.onRefresh;
    final physics = behavior.getScrollPhysics(context);
    // A different physics instance makes Scrollable replace its position.
    // Keep it stable when rows, dock padding or refresh state change.
    if (!identical(_basePhysics, physics)) {
      _basePhysics = physics;
      _refreshPhysics = const AlwaysScrollableScrollPhysics().applyTo(physics);
    }
    final scroll = ScrollConfiguration(
      behavior: behavior.copyWith(
        physics: _refreshPhysics,
        dragDevices: {...behavior.dragDevices, PointerDeviceKind.mouse},
      ),
      child: widget.horizontal || onRefresh == null
          ? widget.child
          : RefreshIndicator(
              notificationPredicate: (notification) =>
                  notification.depth == 0 &&
                  notification.metrics.axis == Axis.vertical,
              onRefresh: onRefresh,
              child: widget.child,
            ),
    );
    if (!widget.jumpButton) return scroll;
    final toStart = _jumpToStart;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return Stack(
      fit: StackFit.expand,
      children: [
        NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: scroll,
        ),
        if (toStart != null)
          PositionedDirectional(
            end: 8,
            bottom: widget.bottomInset,
            child: Material(
              color: Theme.of(context).colorScheme.secondaryContainer,
              elevation: 3,
              shape: const CircleBorder(),
              child: IconButton(
                tooltip: widget.horizontal
                    ? (toStart ? 'Jump to start' : 'Jump to end')
                    : (toStart ? 'Jump to top' : 'Jump to bottom'),
                icon: Icon(
                  widget.horizontal
                      ? (toStart != rtl
                            ? Icons.arrow_back_rounded
                            : Icons.arrow_forward_rounded)
                      : (toStart
                            ? Icons.arrow_upward_rounded
                            : Icons.arrow_downward_rounded),
                ),
                onPressed: _jump,
              ),
            ),
          ),
      ],
    );
  }
}

/// Existing row widgets stay readable in horizontally scrolling columns.
Widget libraryHorizontalRows({
  required int itemCount,
  required double width,
  required IndexedWidgetBuilder itemBuilder,
  double estimatedRowHeight = 90,
}) => SliverLayoutBuilder(
  builder: (context, box) {
    final extra = math.max(
      0.0,
      MediaQuery.textScalerOf(context).scale(16) - 16,
    );
    final rows = math.max(
      1,
      (box.crossAxisExtent / (estimatedRowHeight + extra * 3)).floor(),
    );
    return SliverList.separated(
      itemCount: (itemCount + rows - 1) ~/ rows,
      separatorBuilder: (_, _) => const SizedBox(width: 10),
      itemBuilder: (context, column) => SizedBox(
        width: width.clamp(220, 380).toDouble(),
        child: Align(
          alignment: Alignment.topCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              for (
                var index = column * rows;
                index < math.min((column + 1) * rows, itemCount);
                index++
              )
                itemBuilder(context, index),
            ],
          ),
        ),
      ),
    );
  },
);

Widget librarySection(
  Widget child, {
  required bool horizontal,
  required double width,
}) => SliverToBoxAdapter(
  child: horizontal
      ? SizedBox(
          width: width,
          child: SingleChildScrollView(child: child),
        )
      : child,
);

Widget libraryDirectionalRows({
  required bool horizontal,
  required double width,
  required int columns,
  required int itemCount,
  required IndexedWidgetBuilder itemBuilder,
  double spacing = 8,
}) => horizontal
    ? libraryHorizontalRows(
        itemCount: itemCount,
        width: width - 22,
        itemBuilder: itemBuilder,
      )
    : SliverList.separated(
        itemCount: (itemCount + columns - 1) ~/ columns,
        separatorBuilder: (_, _) => SizedBox(height: spacing),
        itemBuilder: (context, row) => libraryRowGroup(
          row: row,
          columns: columns,
          itemCount: itemCount,
          itemBuilder: (index) => itemBuilder(context, index),
        ),
      );

class LibraryLayout extends StatefulWidget {
  const LibraryLayout({
    super.key,
    required this.collections,
    required this.index,
    required this.onSelected,
    required this.body,
    this.collectionAction,
    this.refreshButton,
    this.searchButton,
    this.headerContent,
    this.inlineSearch,
    this.onSettings,
    this.titleKey,
    this.indicatorKey,
    this.scrollCollapseKey,
    this.topPadding = 0,
    this.reducedMotion = false,
    this.keyboardOpen = false,
  });

  final List<(String, IconData)> collections;
  final int index;
  final ValueChanged<int> onSelected;
  final Widget body;
  final Widget? collectionAction, searchButton, headerContent, refreshButton;
  final Widget? inlineSearch;
  final VoidCallback? onSettings;
  final Key? titleKey, indicatorKey;
  final Object? scrollCollapseKey;
  final double topPadding;
  final bool reducedMotion, keyboardOpen;

  @override
  State<LibraryLayout> createState() => _LibraryLayoutState();
}

class _LibraryLayoutState extends State<LibraryLayout> {
  bool _minimized = false;
  bool _scrollingDown = false;

  @override
  void didUpdateWidget(covariant LibraryLayout oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollCollapseKey != widget.scrollCollapseKey) {
      _minimized = false;
      _scrollingDown = false;
    }
  }

  bool _onBodyScroll(ScrollNotification notification) {
    if (widget.scrollCollapseKey == null ||
        _minimized ||
        notification.depth > 1 ||
        notification.metrics.axis != Axis.vertical) {
      return false;
    }
    if (notification is UserScrollNotification) {
      _scrollingDown = notification.direction == ScrollDirection.reverse;
    } else if (notification is ScrollUpdateNotification &&
        _scrollingDown &&
        (notification.scrollDelta ?? 0) > 0 &&
        notification.metrics.extentBefore >= 24) {
      setState(() => _minimized = true);
    }
    return false;
  }

  void _expandHeader() {
    setState(() {
      _minimized = false;
      _scrollingDown = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final (label, icon) = widget.collections[widget.index];
    final headerContent = widget.headerContent;
    final inlineSearch = widget.inlineSearch;
    final showToolbar =
        inlineSearch == null &&
        !widget.keyboardOpen &&
        MediaQuery.viewInsetsOf(context).bottom == 0;
    final collapsible = showToolbar && widget.scrollCollapseKey != null;
    final minimized = collapsible && _minimized;
    final header = _LibraryHeader(
      title: _LibraryTitle(title: label, icon: icon, titleKey: widget.titleKey),
      actions: [
        ?widget.collectionAction,
        ?widget.refreshButton,
        ?widget.searchButton,
        if (widget.onSettings != null)
          IconButton(
            tooltip: 'Settings',
            onPressed: widget.onSettings,
            icon: const Icon(Icons.settings_outlined, size: 20),
          ),
      ],
      tabs: _LibraryCollectionTabs(
        key: widget.indicatorKey,
        collections: widget.collections,
        index: widget.index,
        onSelected: widget.onSelected,
        reducedMotion: widget.reducedMotion,
      ),
      showToolbar: showToolbar,
      content: headerContent,
    );
    return LayoutBuilder(
      builder: (context, box) {
        // Leave room for results when catalogue controls wrap.
        final controls = headerContent == null
            ? header
            : ConstrainedBox(
                constraints: BoxConstraints(maxHeight: box.maxHeight * .7),
                child: header,
              );
        final progress = minimized ? 0.0 : 1.0;
        final animatedControls = ExcludeFocus(
          excluding: minimized,
          child: ExcludeSemantics(
            excluding: minimized,
            child: IgnorePointer(ignoring: minimized, child: controls),
          ),
        );
        return TweenAnimationBuilder<double>(
          tween: Tween<double>(begin: progress, end: progress),
          duration:
              !collapsible ||
                  widget.reducedMotion ||
                  MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 360),
          curve: Curves.easeInOutCubicEmphasized,
          child: NotificationListener<ScrollNotification>(
            onNotification: _onBodyScroll,
            child: widget.body,
          ),
          builder: (context, expansion, body) => Stack(
            fit: StackFit.expand,
            children: [
              Padding(
                padding: EdgeInsets.only(top: widget.topPadding * expansion),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (inlineSearch case final search?) ...[
                      search,
                      const SizedBox(height: 8),
                    ],
                    if ((showToolbar || headerContent != null) &&
                        expansion > 0) ...[
                      if (collapsible)
                        ClipRect(
                          child: Align(
                            alignment: AlignmentDirectional.topEnd,
                            heightFactor: expansion,
                            child: Opacity(
                              opacity: expansion,
                              child: Transform.scale(
                                scale: .84 + .16 * expansion,
                                alignment: AlignmentDirectional.topEnd,
                                child: animatedControls,
                              ),
                            ),
                          ),
                        )
                      else
                        controls,
                      SizedBox(height: 8 * expansion),
                    ],
                    Expanded(child: body!),
                  ],
                ),
              ),
              if (collapsible && expansion < .625)
                PositionedDirectional(
                  top: 10,
                  end: 8,
                  child: _FloatingLibraryMenu(
                    expansion: expansion,
                    onPressed: minimized ? _expandHeader : null,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _FloatingLibraryMenu extends StatelessWidget {
  const _FloatingLibraryMenu({required this.expansion, this.onPressed});

  final double expansion;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final opacity = 1 - 1.6 * expansion;
    return IgnorePointer(
      ignoring: onPressed == null,
      child: Opacity(
        opacity: opacity,
        child: Transform.scale(
          scale: .8 + .2 * opacity,
          alignment: AlignmentDirectional.topEnd,
          child: SizedBox.square(
            dimension: 48,
            child: FloatingActionButton(
              heroTag: null,
              elevation: 6,
              tooltip: 'Expand Library controls',
              onPressed: onPressed,
              backgroundColor: colors.primaryContainer,
              foregroundColor: colors.onPrimaryContainer,
              shape: auralisSurfaceShape(colors, radius: 16),
              child: AnimatedIcon(
                icon: AnimatedIcons.menu_close,
                progress: AlwaysStoppedAnimation(expansion),
                size: 23,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LibraryHeader extends StatelessWidget {
  const _LibraryHeader({
    required this.title,
    required this.actions,
    required this.tabs,
    required this.showToolbar,
    this.content,
  });

  final Widget title, tabs;
  final Widget? content;
  final List<Widget> actions;
  final bool showToolbar;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(24);
    final layout = LayoutBuilder(
      builder: (context, box) {
        final inline =
            box.maxWidth >= 760 &&
            MediaQuery.textScalerOf(context).scale(16) <= 24;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            showToolbar
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _LibraryToolbar(
                        title: title,
                        actions: actions,
                        tabs: inline ? tabs : null,
                      ),
                      if (!inline) ...[const SizedBox(height: 4), tabs],
                    ],
                  )
                : const SizedBox.shrink(),
            if (content case final controls?)
              Padding(
                padding: EdgeInsets.fromLTRB(4, showToolbar ? 8 : 0, 4, 3),
                child: controls,
              ),
          ],
        );
      },
    );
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
                child: content == null
                    ? layout
                    : SingleChildScrollView(primary: false, child: layout),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LibraryToolbar extends StatelessWidget {
  const _LibraryToolbar({
    required this.title,
    required this.actions,
    this.tabs,
  });

  final Widget title;
  final Widget? tabs;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: title,
          ),
        ),
        if (tabs case final tabs?) ...[
          Flexible(child: tabs),
          const SizedBox(width: 12),
        ],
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

  static const contentPadding = EdgeInsets.fromLTRB(8, 4, 8, 0);

  final Key? panelKey;
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    key: panelKey,
    color: Theme.of(context).colorScheme.surfaceContainerLowest,
    borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
    child: Padding(padding: contentPadding, child: child),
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
        icon: Icons.sort_rounded,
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
    this.separateCard = false,
  });

  final String title, subtitle;
  final Widget artwork;
  final VoidCallback onTap;
  final Key? titleKey;
  final Widget? trailing;
  final bool active, separateCard;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final rowShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
    );
    return Material(
      color: active
          ? colors.surfaceContainerHigh
          : separateCard
          ? colors.surfaceContainer
          : Colors.transparent,
      shape: separateCard
          ? auralisSurfaceShape(colors, radius: 16, borderOpacity: .65)
          : rowShape,
      clipBehavior: separateCard ? Clip.antiAlias : Clip.none,
      child: ListTile(
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        shape: rowShape,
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
    this.swipeEnabled = true,
  });

  final int index, count;
  final ValueChanged<int> onChanged;
  final IndexedWidgetBuilder itemBuilder;
  final bool reducedMotion;
  final bool swipeEnabled;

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
            physics: widget.swipeEnabled
                ? null
                : const NeverScrollableScrollPhysics(),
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

class _LibraryTitle extends StatelessWidget {
  const _LibraryTitle({required this.title, required this.icon, this.titleKey});

  final String title;
  final IconData icon;
  final Key? titleKey;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final titleSize = MediaQuery.sizeOf(context).width < 480 ? 21.0 : 26.0;
    return LayoutBuilder(
      builder: (context, constraints) => Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsetsDirectional.fromSTEB(5, 5, 3, 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (constraints.maxWidth >= 144) ...[
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, size: 20, color: colors.onPrimaryContainer),
              ),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  key: titleKey,
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: titleSize,
                    height: 1.12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -.6,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
