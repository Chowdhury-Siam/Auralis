part of 'library_index_cache.dart';

List<({int chat, int revision, int count})>? _musicRepositoryHeaders(
  String path,
  List<(int, String)> channels, {
  bool allowPartial = false,
}) {
  final core = NativeCore.instance;
  if (core == null) return null;
  final headers = <({int chat, int revision, int count})>[];
  for (final (chat, title) in channels) {
    final header = core.musicRepositoryPage(path, chat, 0, 0, 0);
    if (header == null || header['title'] != title) {
      if (allowPartial) continue;
      return null;
    }
    headers.add((
      chat: chat,
      revision: header['revision'] as int,
      count: header['count'] as int,
    ));
  }
  return headers;
}

bool _matchesMusicRepository((String, List<(int, String)>, int) input) {
  final (path, channels, expected) = input;
  final headers = _musicRepositoryHeaders(path, channels);
  return headers != null &&
      headers.fold<int>(0, (count, header) => count + header.count) == expected;
}

Future<void> _readMusicRepository(
  (SendPort, String, List<(int, String)>, bool) input,
) async {
  final (output, path, channels, pinPublication) = input;
  final commands = ReceivePort();
  try {
    output.send(commands.sendPort);
    if (pinPublication) {
      final (chat, title) = channels.single;
      await _readPinnedMusic(path, chat, title, output, commands);
      return;
    }
    final core = NativeCore.instance;
    final headers = _musicRepositoryHeaders(path, channels);
    if (core == null || headers == null) return;
    final total = headers.fold<int>(0, (count, header) => count + header.count);
    var index = 0, offset = 0, consumed = 0, after = 0;
    await for (final message in commands) {
      if (message != true) return;
      while (index < headers.length && headers[index].count == consumed) {
        index++;
        consumed = 0;
        after = 0;
      }
      if (index == headers.length) {
        if (offset == 0) {
          output.send((revision: headers.singleOrNull?.revision ?? 0,
              page: (title: '', tracks: <Track>[], offset: 0, total: 0)));
        }
        return;
      }
      final header = headers[index];
      final page = core.musicRepositoryPage(
        path,
        header.chat,
        header.revision,
        after,
        32,
      );
      if (page == null) return;
      final rows = (page['tracks'] as List).cast<Map<String, dynamic>>();
      if (rows.isEmpty ||
          page['after'] is! int ||
          (page['after'] as int) <= after ||
          consumed + rows.length > header.count ||
          page['count'] != header.count) {
        return;
      }
      final tracks = rows.map(Track.fromTelegramMusicRecord).toList();
      output.send((revision: header.revision,
          page: (title: '', tracks: tracks, offset: offset, total: total)));
      offset += tracks.length;
      consumed += tracks.length;
      after = page['after'] as int;
      if (offset == total) return;
    }
  } finally {
    commands.close();
  }
}

Future<void> _readPinnedMusic(
  String path,
  int chat,
  String title,
  SendPort output,
  ReceivePort commands,
) async {
  NativeMusicReader? reader;
  var offset = 0;
  try {
    await for (final message in commands) {
      if (message != true) return;
      reader ??= NativeCore.instance?.openMusicReader(path, chat);
      final row = reader?.next(128);
      if (row == null || row['title'] != title) return;
      final tracks = (row['tracks'] as List)
          .cast<Map<String, dynamic>>()
          .map(Track.fromTelegramMusicRecord)
          .toList();
      final total = row['count'] as int;
      output.send((
        revision: row['revision'] as int,
        page: (title: title, tracks: tracks, offset: offset, total: total),
      ));
      offset += tracks.length;
      if (offset == total) return;
    }
  } finally {
    reader?.close();
  }
}

Future<void> _readLibraryPages(
  (SendPort, String, String, String, String?, (int, int, bool)?) input,
) async {
  final (output, database, file, scope, expectedTitle, owner) = input;
  NativeMediaCursor? cursor;
  ApplicationMediaReader? shared;
  var offset = 0;
  final commands = ReceivePort();
  try {
    // Wait for the first demand before opening SQLite. A cancellation
    // before the handshake can then stop the isolate without a live cursor.
    output.send(commands.sendPort);
    await for (final message in commands) {
      if (message != true) return;
      if (cursor == null && shared == null) {
        final stamp = LibraryIndexCache._legacyStamp(File(file).statSync());
        if (owner case (final app, final generation, final registered)) {
          shared = ApplicationMediaReader.open(
            app,
            generation,
            registered ? null : database,
            scope,
            registered ? null : stamp,
          );
          if (shared == null) return;
        } else {
          cursor = NativeCore.instance?.openMediaCursor(database, scope, stamp);
          if (cursor == null) return;
        }
      }
      final page =
          shared?.readAt(offset, 512, _decodeLibraryPage) ??
          cursor?.next(_decodeLibraryPage);
      if (page == null ||
          (expectedTitle != null && expectedTitle != page.title)) {
        return;
      }
      output.send(page);
      offset = page.offset + page.tracks.length;
      if (offset == page.total) return;
    }
  } catch (_) {
    // The reader can recover through the compatible legacy snapshot.
    output.send(null);
  } finally {
    shared?.close();
    cursor?.close();
    commands.close();
  }
}

LibraryPage _decodeLibraryPage(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  var at = 0;
  int count() {
    final value = data.getUint32(at, Endian.little);
    at += 4;
    return value;
  }

  int integer() {
    final value = data.getInt64(at, Endian.little);
    at += 8;
    return value;
  }

  String? text() {
    final length = count();
    if (length == 0xffffffff) return null;
    final value = utf8.decode(Uint8List.sublistView(bytes, at, at + length));
    at += length;
    return value;
  }

  if (count() != 1) throw const FormatException('Unknown Library page format.');
  final total = count(), offset = count(), length = count();
  final title = text()!;
  if (length > 512 || offset + length > total || total > 250000) {
    throw const FormatException('Invalid Library page bounds.');
  }
  final tracks = <Track>[];
  for (var i = 0; i < length; i++) {
    final mask = data.getUint8(at++);
    final date = integer(), size = integer(), duration = integer();
    final file = mask & 1 == 0 ? null : integer();
    final cover = mask & 2 == 0 ? null : integer();
    final width = mask & 4 == 0 ? null : integer();
    final height = mask & 8 == 0 ? null : integer();
    tracks.add(
      Track(
        id: text()!,
        title: text()!,
        artist: text()!,
        source: text()!,
        mime: text()!,
        date: date,
        size: size,
        duration: Duration(milliseconds: duration),
        fileId: file,
        coverFileId: cover,
        videoWidth: width,
        videoHeight: height,
        remoteFileUniqueId: text(),
        coverPreview: decodePreview(text()),
        originalFilename: text(),
        videoCaption: text(),
      ),
    );
  }
  if (at != bytes.length) throw const FormatException('Invalid Library page.');
  return (title: title, tracks: tracks, offset: offset, total: total);
}
