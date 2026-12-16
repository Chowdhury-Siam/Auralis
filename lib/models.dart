import 'dart:convert';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:path/path.dart' as p;

import 'video_episode_title.dart';

export 'translation_languages.dart';

Uint8List? decodePreview(dynamic value) {
  if (value is! String || value.length > 64 * 1024) return null;
  try {
    return base64Decode(value);
  } on FormatException {
    return null;
  }
}

const audioExtensions = [
  'mp3',
  'flac',
  'm4a',
  'aac',
  'ogg',
  'opus',
  'wav',
  'wma',
];

class Track {
  const Track({
    required this.id,
    required this.title,
    required this.artist,
    required this.source,
    this.fileId,
    this.remoteFileUniqueId,
    this.localUri,
    this.coverFileId,
    this.coverPreview,
    this.date = 0,
    this.size = 0,
    this.duration = Duration.zero,
    this.mime = 'application/octet-stream',
    this.videoWidth,
    this.videoHeight,
    this.originalFilename,
    this.album,
    this.videoCaption,
  });
  final String id, title, artist, source, mime;
  final int? fileId, coverFileId;
  final String? remoteFileUniqueId;
  final Uri? localUri;
  final Uint8List? coverPreview;
  final int size, date;
  final int? videoWidth, videoHeight;
  final String? originalFilename, videoCaption, album;
  final Duration duration;

  static Track fromTelegramMusicRecord(Map<String, dynamic> row) => Track(
    id: row['id'] as String,
    title: row['title'] as String,
    artist: row['artist'] as String,
    source: row['source'] as String,
    album: row['album'] as String?,
    mime: row['mime'] as String,
    fileId: row['file'] as int?,
    remoteFileUniqueId: row['remote'] as String?,
    coverFileId: row['cover'] as int?,
    coverPreview: decodePreview(row['preview']),
    duration: Duration(seconds: row['duration_seconds'] as int),
    date: row['date'] as int,
    size: row['size'] as int,
    videoWidth: row['width'] as int?,
    videoHeight: row['height'] as int?,
    originalFilename: row['filename'] as String?,
    videoCaption: row['caption'] as String?,
  );

  // Video sources use the same byte-range proxy as music. They never enter
  // the music library or the listening history.
  static Track? fromVideoMessage(Map<String, dynamic> message, String source) {
    if (message['sending_state'] != null ||
        message['scheduling_state'] != null) {
      return null;
    }
    final content = message['content'];
    if (content is! Map<String, dynamic>) return null;
    final key = switch (content['@type']) {
      'messageVideo' => 'video',
      'messageDocument' => 'document',
      _ => null,
    };
    final media = content[key];
    if (key == null || media is! Map<String, dynamic>) return null;
    final name = (media['file_name'] as String? ?? '').trim();
    final mime = media['mime_type'] as String? ?? 'application/octet-stream';
    if (key == 'document' &&
        !mime.toLowerCase().startsWith('video/') &&
        !videoExtensions.contains(
          p.extension(name).toLowerCase().replaceFirst('.', ''),
        )) {
      return null;
    }
    final file = media[key];
    if (file is! Map<String, dynamic> ||
        file['id'] is! int ||
        file['size'] is! int ||
        (file['id'] as int) <= 0 ||
        (file['size'] as int) <= 0) {
      return null;
    }
    final remote = file['remote'];
    final uniqueId = remote is Map ? remote['unique_id'] : null;
    final caption = (content['caption']?['text'] as String? ?? '').trim();
    final title = videoFilenameStem(p.basename(name));
    return Track(
      id: '${message['chat_id']}:${message['id']}',
      title: title.isNotEmpty
          ? title
          : caption.isNotEmpty
          ? caption.split('\n').first
          : 'Telegram video',
      artist: '',
      source: source,
      fileId: file['id'] as int,
      remoteFileUniqueId: uniqueId is String && uniqueId.isNotEmpty
          ? uniqueId
          : null,
      size: file['size'] as int,
      duration: Duration(seconds: media['duration'] as int? ?? 0),
      videoWidth: media['width'] as int?,
      videoHeight: media['height'] as int?,
      originalFilename: name.isEmpty ? null : media['file_name'] as String,
      videoCaption: caption.isEmpty ? null : caption,
      date: message['date'] as int? ?? 0,
      mime: mime,
      coverPreview: decodePreview(media['minithumbnail']?['data']),
      coverFileId: media['thumbnail']?['file']?['id'] as int?,
    );
  }

  static Track? fromMessage(Map<String, dynamic> message, String chatTitle) {
    final content = message['content'] as Map<String, dynamic>?;
    if (content == null) return null;
    final isAudio = content['@type'] == 'messageAudio';
    if (!isAudio && content['@type'] != 'messageDocument') return null;
    final data =
        content[isAudio ? 'audio' : 'document'] as Map<String, dynamic>;
    final name = data['file_name'] as String? ?? '';
    if (!isAudio &&
        !audioExtensions.contains(
          p.extension(name).replaceFirst('.', '').toLowerCase(),
        )) {
      return null;
    }
    final file = data[isAudio ? 'audio' : 'document'] as Map<String, dynamic>;
    final remote = file['remote'];
    final uniqueId = remote is Map ? remote['unique_id'] : null;
    final covers =
        <Map<String, dynamic>>[
          if (isAudio && data['album_cover_thumbnail'] is Map<String, dynamic>)
            data['album_cover_thumbnail'],
          if (isAudio)
            ...(data['external_album_covers'] as List? ?? [])
                .whereType<Map<String, dynamic>>(),
          if (!isAudio && data['thumbnail'] is Map<String, dynamic>)
            data['thumbnail'],
        ]..sort(
          (a, b) => ((b['width'] as int? ?? 0) * (b['height'] as int? ?? 0))
              .compareTo(
                (a['width'] as int? ?? 0) * (a['height'] as int? ?? 0),
              ),
        );
    return Track(
      id: '${message['chat_id']}:${message['id']}',
      title: (data['title'] as String? ?? '').isNotEmpty
          ? data['title']
          : p.basenameWithoutExtension(name),
      artist: (data['performer'] as String? ?? '').isNotEmpty
          ? data['performer']
          : chatTitle,
      source: chatTitle,
      date: message['date'] as int? ?? 0,
      fileId: file['id'] as int,
      remoteFileUniqueId: uniqueId is String && uniqueId.isNotEmpty
          ? uniqueId
          : null,
      coverFileId: covers.isEmpty ? null : covers.first['file']?['id'] as int?,
      coverPreview: decodePreview(
        data[isAudio ? 'album_cover_minithumbnail' : 'minithumbnail']?['data'],
      ),
      size: file['size'] as int? ?? 0,
      duration: Duration(seconds: data['duration'] as int? ?? 0),
      mime: data['mime_type'] as String? ?? 'application/octet-stream',
    );
  }
}

enum LyricsSource {
  lrclib('LRCLIB'),
  lyricsOvh('lyrics.ovh'),
  japaneseCatalogs('Karaoke catalogs');

  const LyricsSource(this.label);
  final String label;
}

enum TranslationSource {
  google('Google Translate'),
  myMemory('MyMemory'),
  deepL('DeepL API Free');

  const TranslationSource(this.label);
  final String label;
}

enum AppInterface {
  music('Music'),
  video('Video');

  const AppInterface(this.label);
  final String label;
}

enum PlaybackRepeat { off, all, one }

enum AppNavigationStyle {
  expressive('Expressive pill'),
  classic('Classic pill'),
  fullWidth('Full width bar');

  const AppNavigationStyle(this.label);
  final String label;
}

enum LibraryScrollDirection {
  vertical('Vertical'),
  horizontal('Horizontal');

  const LibraryScrollDirection(this.label);
  final String label;
}

enum LibrarySort {
  newest('Newest first'),
  oldest('Oldest first'),
  title('Title (A–Z)'),
  artist('Artist (A–Z)'),
  duration('Duration (shortest first)'),
  mostPlayed('Most played');

  const LibrarySort(this.label);
  final String label;
  // Video does not contribute to Music listening statistics.
  static const videoValues = [newest, oldest, title, artist, duration];

  int compare(Track a, Track b, {int Function(String id)? playCount}) {
    final result = switch (this) {
      newest || oldest =>
        a.date == 0 || b.date == 0
            ? (a.date == 0 ? 1 : 0).compareTo(b.date == 0 ? 1 : 0)
            : this == newest
            ? b.date.compareTo(a.date)
            : a.date.compareTo(b.date),
      title => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      artist => a.artist.toLowerCase().compareTo(b.artist.toLowerCase()),
      duration =>
        a.duration == Duration.zero || b.duration == Duration.zero
            ? (a.duration == Duration.zero ? 1 : 0).compareTo(
                b.duration == Duration.zero ? 1 : 0,
              )
            : a.duration.compareTo(b.duration),
      mostPlayed => (playCount?.call(b.id) ?? 0).compareTo(
        playCount?.call(a.id) ?? 0,
      ),
    };
    if (result != 0) return result;
    return compareTrackTitles(a.title, a.id, b.title, b.id);
  }
}

int compareTrackTitles(String titleA, String idA, String titleB, String idB) {
  final byTitle = titleA.toLowerCase().compareTo(titleB.toLowerCase());
  return byTitle != 0 ? byTitle : idA.compareTo(idB);
}

final _episodeNumber = RegExp(r's0*(\d+)e0*(\d+)');

List<Track> sortVideoLibrary(
  Iterable<Track> videos,
  LibrarySort order, {
  String Function(Track)? displayTitle,
}) {
  final sorted = videos.toList();
  if (order != LibrarySort.title) return sorted..sort(order.compare);
  final titles = {
    for (final video in sorted)
      video:
          (displayTitle?.call(video) ??
                  formatVideoTitle(video.title, channel: video.source))
              .toLowerCase()
              .replaceAllMapped(
                _episodeNumber,
                (episode) => 's${episode[1]}e${episode[2]}',
              ),
  };
  return sorted..sort((a, b) {
    final result = compareNatural(titles[a]!, titles[b]!);
    return result != 0 ? result : order.compare(a, b);
  });
}

class MusicChat {
  const MusicChat(this.id, this.title, {this.photoFileId, this.photoPreview});
  final int id;
  final String title;
  final int? photoFileId;
  final Uint8List? photoPreview;

  static MusicChat? fromChat(Map<String, dynamic> chat) {
    final type = chat['type'] as Map<String, dynamic>?;
    return type?['@type'] == 'chatTypeSupergroup' && type?['is_channel'] == true
        ? MusicChat(
            chat['id'] as int,
            chat['title'] as String,
            photoFileId: chat['photo']?['small']?['id'] as int?,
            photoPreview: decodePreview(
              chat['photo']?['minithumbnail']?['data'],
            ),
          )
        : null;
  }
}

String clockText(Duration value) {
  final seconds = value.inSeconds.clamp(0, 359999);
  return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}

String videoDurationText(Duration duration) {
  if (duration <= Duration.zero) return 'Unavailable';
  if (duration.inHours == 0) return clockText(duration);
  final minutes = (duration.inMinutes % 60).toString().padLeft(2, '0');
  final seconds = (duration.inSeconds % 60).toString().padLeft(2, '0');
  return '${duration.inHours}:$minutes:$seconds';
}
