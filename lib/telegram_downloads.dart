import 'package:flutter/material.dart';

import 'app_popups.dart';
import 'models.dart';
import 'offline_media.dart';
import 'preference_widgets.dart';

class TelegramDownloads extends StatelessWidget {
  const TelegramDownloads({
    super.key,
    required this.downloads,
    required this.video,
    required this.onPlay,
  });

  final OfflineMedia downloads;
  final bool video;
  final Future<void> Function(List<Track> queue, int index) onPlay;

  Future<void> _open(BuildContext context) async {
    final windows = <int, List<Track>>{};
    final catalogue = downloads.catalogue(video: video);
    final selected = await showAuralisDialog<Track>(
      context: context,
      builder: (dialog) => AuralisDialog(
        icon: Icons.download_done_rounded,
        scrollable: false,
        title: Text(video ? 'Downloaded videos' : 'Downloaded music'),
        content: SizedBox(
          width: 440,
          height: MediaQuery.sizeOf(dialog).height * .48,
          child: ListView.builder(
            itemCount: catalogue.count,
            itemBuilder: (context, index) {
              final offset = index - index % 64;
              final page =
                  windows.remove(offset) ??
                  downloads.page(
                    video: video,
                    offset: offset,
                    revision: catalogue.revision,
                  );
              windows[offset] = page;
              if (windows.length > 4) windows.remove(windows.keys.first);
              if (index - offset >= page.length) return const SizedBox.shrink();
              final track = page[index - offset];
              return AuralisChoiceTile(
                leading: Icon(
                  video ? Icons.movie_rounded : Icons.music_note_rounded,
                ),
                title: Text(
                  track.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: track.artist.isEmpty ? null : Text(track.artist),
                onTap: () => Navigator.pop(dialog, track),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Close'),
          ),
        ],
      ),
    );
    if (!context.mounted || selected == null) return;
    final queue = await downloads.playbackQueue(
      video: video,
      id: selected.id,
      revision: catalogue.revision,
    );
    if (!context.mounted) return;
    if (queue == null) {
      showAuralisNotice(
        context,
        'Could not open the downloaded media. Reopen downloads and try again.',
      );
      return;
    }
    await onPlay(queue.tracks, queue.index);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: downloads,
    builder: (context, _) {
      if (downloads.count(video: video) == 0) return const SizedBox.shrink();
      return PreferenceCard(
        child: ListTile(
          leading: const Icon(Icons.download_done_rounded),
          title: Text(video ? 'Downloaded videos' : 'Downloaded music'),
          subtitle: const Text('Telegram · Available offline'),
          onTap: () => _open(context),
        ),
      );
    },
  );
}
