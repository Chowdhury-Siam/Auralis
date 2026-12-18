import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_popups.dart';
import 'app_theme.dart';
import 'app_motion.dart';
import 'models.dart';

class HomeWordmark extends StatelessWidget {
  const HomeWordmark({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      header: true,
      child: Text(
        'AURALIS',
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.primary,
          letterSpacing: 2,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

(Color, Color) discoveryColors(int index, ColorScheme colors) =>
    switch (index % 5) {
      0 => (colors.primaryContainer, colors.onPrimaryContainer),
      1 => (colors.tertiaryContainer, colors.onTertiaryContainer),
      2 => (colors.tertiaryFixedDim, colors.onTertiaryFixed),
      3 => (colors.secondaryContainer, colors.onSecondaryContainer),
      _ => (colors.secondaryFixedDim, colors.onSecondaryFixed),
    };

({List<MusicChat> channels, bool checking}) matchingBrowseChannels(
  Iterable<MusicChat> candidates,
  String query,
  bool? Function(MusicChat) hasMedia,
) {
  final channels = <MusicChat>[];
  var checking = false;
  for (final channel in candidates) {
    if (!channel.title.toLowerCase().contains(query)) continue;
    final matches = hasMedia(channel);
    if (matches == null) checking = true;
    if (matches == true) channels.add(channel);
  }
  channels.sort(
    (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
  );
  return (channels: channels, checking: checking);
}

class BrowseChannelsHeader extends StatelessWidget {
  const BrowseChannelsHeader({
    super.key,
    required this.mode,
    required this.channelCount,
    required this.onSearch,
  });

  final AppInterface mode;
  final int? channelCount;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accent = mode == AppInterface.music
        ? colors.primary
        : colors.tertiary;
    final count = channelCount;
    final detail = count == null
        ? '${mode.label} on Telegram'
        : '$count ${mode.name} ${count == 1 ? 'channel' : 'channels'}';
    return Material(
      shape: auralisSurfaceShape(colors, borderOpacity: .8),
      clipBehavior: Clip.antiAlias,
      child: Ink(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: AlignmentDirectional.topStart,
            end: AlignmentDirectional.bottomEnd,
            colors: [
              Color.alphaBlend(accent.withValues(alpha: .08), colors.surface),
              Color.alphaBlend(
                accent.withValues(alpha: .21),
                colors.surfaceContainerHigh,
              ),
            ],
          ),
        ),
        child: Stack(
          children: [
            PositionedDirectional(
              top: 0,
              bottom: 0,
              end: 0,
              width: 156,
              child: IgnorePointer(
                child: CustomPaint(
                  painter: _BrowseHeaderArt(
                    mode: mode,
                    accent: accent,
                    direction: Directionality.of(context),
                  ),
                ),
              ),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 94),
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(18, 14, 14, 14),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Semantics(
                            header: true,
                            child: Text(
                              'Browse channels',
                              style: theme.textTheme.headlineSmall?.copyWith(
                                color: colors.onSurface,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -.65,
                                height: 1.12,
                              ),
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            detail,
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    DiscoverySearchButton(
                      tooltip: 'Search channels',
                      onPressed: onSearch,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BrowseHeaderArt extends CustomPainter {
  const _BrowseHeaderArt({
    required this.mode,
    required this.accent,
    required this.direction,
  });

  final AppInterface mode;
  final Color accent;
  final TextDirection direction;

  @override
  void paint(Canvas canvas, Size size) {
    if (direction == TextDirection.rtl) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }
    final fill = Paint()..color = accent.withValues(alpha: .11);
    final line = Paint()
      ..color = accent.withValues(alpha: .26)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;

    if (mode == AppInterface.music) {
      final center = Offset(size.width - 21, size.height * .73);
      canvas.drawCircle(center, 63, fill);
      for (final radius in const [63.0, 54.0, 48.0, 42.0, 36.0, 22.0, 5.0]) {
        canvas.drawCircle(center, radius, line);
      }
      return;
    }

    canvas.translate(size.width - 35, size.height * .61);
    canvas.rotate(-.38);
    final strip = RRect.fromLTRBR(-47, -66, 47, 112, const Radius.circular(9));
    canvas.drawRRect(strip, fill);
    canvas.drawRRect(strip, line);
    for (final top in const [-53.0, 0.0, 53.0]) {
      final frame = RRect.fromLTRBR(
        -31,
        top,
        31,
        top + 45,
        const Radius.circular(4),
      );
      canvas.drawRRect(frame, line);
    }
    final perforation = Paint()..color = line.color;
    for (var top = -53.0; top < 106; top += 13) {
      for (final left in const [-42.0, 36.0]) {
        canvas.drawRRect(
          RRect.fromLTRBR(
            left,
            top,
            left + 6,
            top + 6,
            const Radius.circular(1.5),
          ),
          perforation,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_BrowseHeaderArt oldDelegate) =>
      mode != oldDelegate.mode ||
      accent != oldDelegate.accent ||
      direction != oldDelegate.direction;
}

class DiscoverySearchButton extends StatelessWidget {
  const DiscoverySearchButton({
    super.key,
    required this.tooltip,
    required this.onPressed,
  });

  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return IconButton.filledTonal(
      tooltip: tooltip,
      style: IconButton.styleFrom(
        backgroundColor: colors.surfaceContainerHighest,
        foregroundColor: colors.onSurface,
        minimumSize: const Size.square(48),
      ),
      icon: const Icon(Icons.search_rounded, size: 23),
      onPressed: onPressed,
    );
  }
}

class InlineSearchField extends StatelessWidget {
  const InlineSearchField({
    super.key,
    this.fieldKey,
    required this.controller,
    required this.focusNode,
    required this.onClose,
    this.hint = 'Search channels',
    this.clearTooltip = 'Clear channel search',
    this.onChanged,
    this.onSubmitted,
    this.onCleared,
  });

  final Key? fieldKey;
  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onClose;
  final String hint, clearTooltip;
  final ValueChanged<String>? onChanged, onSubmitted;
  final VoidCallback? onCleared;

  @override
  Widget build(BuildContext context) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              contextMenuBuilder: auralisTextContextMenu,
              key: fieldKey,
              controller: controller,
              focusNode: focusNode,
              textInputAction: TextInputAction.search,
              onChanged: onChanged,
              onSubmitted: onSubmitted,
              decoration: InputDecoration(
                hintText: hint,
                enabledBorder: auralisFieldBorder(radius: 24),
                focusedBorder: auralisFieldBorder(
                  radius: 24,
                  side: BorderSide(
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
                suffixIcon: controller.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: clearTooltip,
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () {
                          controller.clear();
                          onCleared?.call();
                        },
                      ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          TextButton(onPressed: onClose, child: const Text('Cancel')),
        ],
      ),
    ),
  );
}

class DiscoveryCard extends StatelessWidget {
  const DiscoveryCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
  });
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      shape: auralisSurfaceShape(colors, borderOpacity: .35),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: padding, child: child),
    );
  }
}

/// A compact, theme-aware state for an empty collection or a recoverable error.
class MediaStatusCard extends StatelessWidget {
  const MediaStatusCard({
    super.key,
    required this.icon,
    required this.title,
    this.description,
    this.actions = const [],
  });

  final IconData icon;
  final String title;
  final String? description;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Align(
      alignment: AlignmentDirectional.topStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: DiscoveryCard(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                spacing: 10,
                children: [
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.primaryContainer.withValues(alpha: .6),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Icon(icon, size: 20, color: colors.primary),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      title,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              if (actions.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Wrap(spacing: 6, runSpacing: 4, children: actions),
                ),
              if (description case final text?)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    text,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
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

class DiscoveryHero extends StatelessWidget {
  const DiscoveryHero({
    super.key,
    required this.tracks,
    required this.artwork,
    this.desktop = false,
    this.desktopHeading,
    this.title = 'Your Mix',
    this.emptyIcon = Icons.graphic_eq_rounded,
    required this.description,
    required this.action,
  });
  final List<Track> tracks;
  final Widget Function(Track, int decodeWidth) artwork;
  final bool desktop;
  final Widget? desktopHeading;
  final String title;
  final IconData emptyIcon;
  final String description;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(30),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, box) {
          final wide =
              box.maxWidth >= 620 &&
              MediaQuery.textScalerOf(context).scale(16) <= 24;
          final pixelRatio = MediaQuery.devicePixelRatioOf(context);
          final shortDesktop =
              desktop && MediaQuery.sizeOf(context).height < 850;
          final double mainCoverSize = shortDesktop
              ? 128
              : (desktop ? 156 : (wide ? 142 : 102));
          final double otherCoverSize = shortDesktop
              ? 72
              : (desktop ? 88 : (wide ? 78 : 52));
          int decodeWidth(double size) =>
              ((size * pixelRatio / 64).ceil() * 64).clamp(96, 640);
          final title = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (desktop) ...[
                desktopHeading ?? const HomeWordmark(),
                const SizedBox(height: 8),
              ],
              Text(
                this.title,
                style: TextStyle(
                  fontSize: desktop
                      ? (shortDesktop ? 48 : 60)
                      : (wide ? 64 : 49),
                  height: 1.02,
                  letterSpacing: -2,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                description,
                style: TextStyle(color: colors.onSurfaceVariant),
              ),
            ],
          );
          final intro = Padding(
            padding: desktop
                ? EdgeInsets.fromLTRB(
                    28,
                    shortDesktop ? 16 : 24,
                    24,
                    shortDesktop ? 16 : 24,
                  )
                : const EdgeInsets.fromLTRB(20, 20, 20, 12),
            child: tracks.isNotEmpty && !wide
                ? Row(
                    children: [
                      Expanded(child: title),
                      const SizedBox(width: 8),
                      action,
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [title, const SizedBox(height: 12), action],
                  ),
          );
          final collage = ExcludeSemantics(
            child: SizedBox(
              width: wide
                  ? math.min(desktop ? 530.0 : 420.0, box.maxWidth * .48)
                  : box.maxWidth,
              height: desktop ? (shortDesktop ? 174 : 210) : (wide ? 205 : 128),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  if (tracks.isEmpty)
                    Icon(
                      emptyIcon,
                      size: 90,
                      color: colors.primary.withValues(alpha: .32),
                    ),
                  for (var i = tracks.length - 1; i >= 0; i--)
                    Align(
                      alignment: const [
                        Alignment(.04, -.12),
                        Alignment(-.84, .5),
                        Alignment(.88, .47),
                        Alignment(.72, -.8),
                      ][i],
                      child: Transform.rotate(
                        angle: const [-.12, -.20, .19, .26][i],
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(i == 0 ? 30 : 20),
                          child: SizedBox.square(
                            dimension: i == 0 ? mainCoverSize : otherCoverSize,
                            child: artwork(
                              tracks[i],
                              decodeWidth(
                                i == 0 ? mainCoverSize : otherCoverSize,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
          final content = wide
              ? Row(
                  children: [
                    Expanded(child: intro),
                    collage,
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [intro, collage],
                );
          if (!desktop) return content;
          return DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: AlignmentDirectional.centerStart,
                end: AlignmentDirectional.centerEnd,
                colors: [
                  colors.surfaceContainerHigh,
                  Color.alphaBlend(
                    colors.primary.withValues(alpha: .18),
                    colors.surfaceContainerHigh,
                  ),
                ],
              ),
            ),
            child: content,
          );
        },
      ),
    );
  }
}

SliverGridDelegateWithMaxCrossAxisExtent discoveryGridDelegate(
  BuildContext context,
) => SliverGridDelegateWithMaxCrossAxisExtent(
  maxCrossAxisExtent: 220,
  mainAxisSpacing: 10,
  crossAxisSpacing: 10,
  mainAxisExtent:
      108 + math.max(0, MediaQuery.textScalerOf(context).scale(18) - 18) * 3,
);

class ChannelMediaCount extends StatelessWidget {
  const ChannelMediaCount({
    super.key,
    required this.count,
    required this.estimate,
    required this.unit,
    required this.selected,
    required this.builder,
  });

  final int? count;
  final Future<int?> Function() estimate;
  final String unit;
  final bool selected;
  final Widget Function(String? subtitle) builder;

  String _label(int count) => '$count ${count == 1 ? unit : '${unit}s'}';

  @override
  Widget build(BuildContext context) {
    final exact = count;
    if (exact != null) return builder(_label(exact));
    return FutureBuilder<int?>(
      future: estimate(),
      builder: (context, snapshot) {
        final approximate = snapshot.connectionState == ConnectionState.done
            ? snapshot.data
            : null;
        return builder(
          approximate != null && approximate > 0
              ? '≈ ${_label(approximate)}'
              : selected
              ? 'Selected in Library'
              : null,
        );
      },
    );
  }
}

class DiscoveryTile extends StatelessWidget {
  const DiscoveryTile({
    super.key,
    required this.title,
    this.subtitle,
    required this.icon,
    required this.index,
    required this.onTap,
    this.onLongPress,
    this.selected,
  });
  final String title;
  final String? subtitle;
  final IconData icon;
  final int index;
  final VoidCallback? onTap, onLongPress;
  final bool? selected;
  @override
  Widget build(BuildContext context) {
    final (background, foreground) = discoveryColors(
      index,
      Theme.of(context).colorScheme,
    );
    final detail = subtitle;
    final isSelected = selected == true;
    return Semantics(
      selected: selected,
      child: AuralisPressFeedback(
        builder: (context, states) => Material(
          color: background,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
            side: isSelected ? BorderSide(color: foreground) : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            statesController: states,
            onTap: onTap,
            onLongPress: onLongPress,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Positioned(
                  right: -10,
                  bottom: -20,
                  child: ExcludeSemantics(
                    child: Transform.rotate(
                      angle: -.18,
                      child: Icon(
                        icon,
                        size: 98,
                        color: foreground.withValues(alpha: .2),
                      ),
                    ),
                  ),
                ),
                if (isSelected)
                  PositionedDirectional(
                    top: 10,
                    end: 10,
                    child: Icon(
                      Icons.check_circle_rounded,
                      size: 18,
                      color: foreground,
                    ),
                  ),
                Padding(
                  padding: EdgeInsetsDirectional.fromSTEB(
                    12,
                    12,
                    isSelected ? 34 : 12,
                    12,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: foreground,
                            fontSize: 17,
                            height: 1.12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      if (detail != null) ...[
                        const SizedBox(height: 5),
                        Text(
                          detail,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: foreground, fontSize: 12),
                        ),
                      ],
                    ],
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
