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

  Future<void> _open(BuildContext context, List<Track> tracks) async {
    final selected = await showAuralisDialog<int>(
      context: context,
      builder: (dialog) => AuralisDialog(
        icon: Icons.download_done_rounded,
        scrollable: false,
        title: Text(video ? 'Downloaded videos' : 'Downloaded music'),
        content: SizedBox(
          width: 440,
          height: MediaQuery.sizeOf(dialog).height * .48,
          child: ListView.builder(
            itemCount: tracks.length,
            itemBuilder: (context, index) {
              final track = tracks[index];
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
                onTap: () => Navigator.pop(dialog, index),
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
    if (context.mounted && selected != null) await onPlay(tracks, selected);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: downloads,
    builder: (context, _) {
      final tracks = downloads.tracks(video: video);
      if (tracks.isEmpty) return const SizedBox.shrink();
      return PreferenceCard(
        child: ListTile(
          leading: const Icon(Icons.download_done_rounded),
          title: Text(video ? 'Downloaded videos' : 'Downloaded music'),
          subtitle: const Text('Telegram · Available offline'),
          onTap: () => _open(context, tracks),
        ),
      );
    },
  );
}
