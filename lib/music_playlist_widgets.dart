import 'package:flutter/material.dart';

import 'app_motion.dart';
import 'app_popups.dart';
import 'app_theme.dart';
import 'discovery_widgets.dart';
import 'library_widgets.dart';
import 'models.dart';
import 'playlist_photos.dart';

typedef MusicPlaylistContent = ({List<Track> tracks, int available});

class MusicPlaylistPreview {
  const MusicPlaylistPreview({
    required this.name,
    required this.songCount,
    required this.tracks,
    this.photo,
    this.revision,
    this.load,
  });

  final String name;
  final int songCount;
  final List<Track> tracks;
  final String? photo;
  final Object? revision;
  final Future<MusicPlaylistContent?> Function()? load;
}

class MusicPlaylistsView extends StatelessWidget {
  const MusicPlaylistsView({
    super.key,
    required this.playlists,
    required this.artwork,
    required this.onCreate,
    required this.onOpen,
    required this.searching,
    required this.bottomPadding,
    this.coverBuilder,
    this.actionsBuilder,
    this.horizontal = false,
  });

  final List<MusicPlaylistPreview> playlists;
  final Widget Function(Track) artwork;
  final VoidCallback onCreate;
  final ValueChanged<String> onOpen;
  final bool searching;
  final bool horizontal;
  final double bottomPadding;
  final Widget? Function(MusicPlaylistPreview)? coverBuilder;
  final Widget Function(MusicPlaylistPreview)? actionsBuilder;

  @override
  Widget build(BuildContext context) {
    Widget card(BuildContext context, int index) {
      final playlist = playlists[index];
      return MusicPlaylistCard(
        key: ValueKey(('music-playlist', playlist.name)),
        playlist: playlist,
        artwork: artwork,
        onTap: () => onOpen(playlist.name),
        cover: coverBuilder?.call(playlist),
        actions: actionsBuilder?.call(playlist),
      );
    }

    final create = FilledButton.tonalIcon(
      onPressed: onCreate,
      icon: const Icon(Icons.add_rounded),
      label: const Text('Create playlist'),
    );
    final empty = MediaStatusCard(
      key: const ValueKey('music-playlists-empty'),
      icon: searching ? Icons.search_off_rounded : Icons.queue_music_rounded,
      title: searching ? 'No playlists found' : 'Your playlists live here',
      description: searching
          ? 'Try another name or clear your search.'
          : 'Create a playlist, then add music using a track’s actions.',
    );
    if (horizontal) {
      return LayoutBuilder(
        builder: (context, box) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            create,
            const SizedBox(height: 8),
            if (playlists.isEmpty)
              empty
            else
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(bottom: bottomPadding),
                  child: CustomScrollView(
                    key: const PageStorageKey('horizontal-music-playlists'),
                    scrollDirection: Axis.horizontal,
                    slivers: [
                      libraryHorizontalRows(
                        itemCount: playlists.length,
                        width: box.maxWidth - 22,
                        itemBuilder: card,
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      );
    }
    return CustomScrollView(
      key: const PageStorageKey('music-playlists'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          sliver: SliverToBoxAdapter(
            child: Align(
              key: const ValueKey('music-playlists-header'),
              alignment: AlignmentDirectional.centerStart,
              child: create,
            ),
          ),
        ),
        if (playlists.isEmpty)
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            sliver: SliverToBoxAdapter(child: empty),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            sliver: SliverLayoutBuilder(
              builder: (context, box) {
                final columns = libraryRowColumns(
                  context,
                  box.crossAxisExtent,
                  playlists.length,
                );
                return SliverList.separated(
                  itemCount: (playlists.length + columns - 1) ~/ columns,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (context, row) => libraryRowGroup(
                    row: row,
                    columns: columns,
                    itemCount: playlists.length,
                    itemBuilder: (index) => card(context, index),
                  ),
                );
              },
            ),
          ),
        SliverToBoxAdapter(child: SizedBox(height: bottomPadding)),
      ],
    );
  }
}

class MusicPlaylistCard extends StatefulWidget {
  const MusicPlaylistCard({
    super.key,
    required this.playlist,
    required this.artwork,
    required this.onTap,
    this.cover,
    this.actions,
  });

  final MusicPlaylistPreview playlist;
  final Widget Function(Track) artwork;
  final VoidCallback onTap;
  final Widget? cover, actions;

  @override
  State<MusicPlaylistCard> createState() => _MusicPlaylistCardState();
}

class _MusicPlaylistCardState extends State<MusicPlaylistCard> {
  late Future<MusicPlaylistContent?>? _pending = widget.playlist.load?.call();

  @override
  void didUpdateWidget(covariant MusicPlaylistCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.playlist.revision != oldWidget.playlist.revision) {
      _pending = widget.playlist.load?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_pending == null) return _card(context, null);
    return FutureBuilder<MusicPlaylistContent?>(
      key: ValueKey(widget.playlist.revision),
      future: _pending,
      builder: (context, snap) => _card(context, snap.data),
    );
  }

  Widget _card(BuildContext context, MusicPlaylistContent? content) {
    final playlist = widget.playlist;
    final tracks = content?.tracks ?? playlist.tracks;
    final available = content?.available ??
        (playlist.load == null ? tracks.length : playlist.songCount);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final covers = tracks.take(4).map(widget.artwork).toList();
    Widget coverColumn(List<Widget> children) => Column(
      children: [for (final child in children) Expanded(child: child)],
    );
    final fallback = covers.isEmpty
        ? DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [colors.primaryContainer, colors.secondaryContainer],
              ),
            ),
            child: Center(
              child: Icon(
                Icons.queue_music_rounded,
                size: 24,
                color: colors.onPrimaryContainer,
              ),
            ),
          )
        : Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: coverColumn(
                  covers.take(covers.length > 2 ? 2 : 1).toList(),
                ),
              ),
              if (covers.length > 1)
                Expanded(
                  child: coverColumn(
                    covers.skip(covers.length > 2 ? 2 : 1).toList(),
                  ),
                ),
            ],
          );
    final subtitle = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    return AuralisPressFeedback(
      builder: (context, states) => Material(
        color: colors.surfaceContainer,
        shape: auralisSurfaceShape(colors, radius: 16, borderOpacity: .65),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          statesController: states,
          onTap: widget.onTap,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(10, 6, 6, 6),
            child: Row(
              children: [
                SizedBox.square(
                  dimension: 44,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: ExcludeSemantics(
                      child: PlaylistPhoto(
                        token: playlist.photo,
                        fallback: widget.cover ?? fallback,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        playlist.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        playlist.songCount == 0
                            ? 'No songs yet'
                            : '${playlist.songCount} ${playlist.songCount == 1 ? 'song' : 'songs'}',
                        style: subtitle,
                      ),
                      if (available < playlist.songCount)
                        Text(
                          '$available available in Library',
                          style: subtitle,
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 4),
                widget.actions ??
                    Icon(Icons.chevron_right_rounded, color: colors.primary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class PlaylistCardMenu extends StatelessWidget {
  const PlaylistCardMenu({
    super.key,
    required this.name,
    required this.hasPhoto,
    required this.onChangePhoto,
    required this.onResetPhoto,
    required this.onRename,
    required this.onRemove,
  });
  final String name;
  final bool hasPhoto;
  final VoidCallback onChangePhoto, onResetPhoto, onRename, onRemove;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surfaceContainerHigh,
    borderRadius: BorderRadius.circular(14),
    child: AuralisPopupMenu<String>(
      tooltip: 'Playlist options: $name',
      icon: const Icon(Icons.more_horiz_rounded),
      onSelected: (action) {
        switch (action) {
          case 'photo':
            onChangePhoto();
          case 'reset':
            onResetPhoto();
          case 'rename':
            onRename();
          case 'remove':
            onRemove();
        }
      },
      itemBuilder: (_) => [
        const PopupMenuItem(
          value: 'photo',
          padding: EdgeInsets.zero,
          child: AuralisMenuRow(
            title: 'Change playlist photo',
            icon: Icons.add_photo_alternate_outlined,
          ),
        ),
        if (hasPhoto)
          const PopupMenuItem(
            value: 'reset',
            padding: EdgeInsets.zero,
            child: AuralisMenuRow(
              title: 'Reset photo',
              icon: Icons.restart_alt_rounded,
            ),
          ),
        const PopupMenuItem(
          value: 'rename',
          padding: EdgeInsets.zero,
          child: AuralisMenuRow(title: 'Rename', icon: Icons.edit_outlined),
        ),
        const PopupMenuItem(
          value: 'remove',
          padding: EdgeInsets.zero,
          child: AuralisMenuRow(
            title: 'Remove',
            icon: Icons.delete_outline_rounded,
          ),
        ),
      ],
    ),
  );
}
