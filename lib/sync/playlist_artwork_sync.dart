import 'package:crypto/crypto.dart';

import '../library_content.dart';
import '../playlist_photos.dart';
import '../storage.dart';
import 'merge_replica.dart';

class PlaylistArtworkSync {
  PlaylistArtworkSync(this.settings, this.store)
    : content = PortableContent(settings);

  final AppSettings settings;
  final PlaylistPhotoStore store;
  final PortableContent content;
  static const _mode = 'music';
  static const _limit = 1536 * 1024;

  Json get _seen =>
      settings.portableMedia.putIfAbsent('playlistArtworkView', () => {});

  Iterable<(String, String)> _playlists(MergeReplica replica) sync* {
    for (final name in settings.playlists.keys.toList()) {
      final id = replica.playlistIds[name];
      if (id != null) yield (name, PortableContent.key('playlistArtwork', id));
    }
  }

  Future<void> capture(MergeReplica replica, bool Function() active) async {
    final scope = settings.musicPhotoScope;
    for (final (name, id) in _playlists(replica)) {
      if (!active() || settings.musicPhotoScope != scope) return;
      final token = settings.playlistPhotos.photo(_mode, scope, name);
      final previous = _seen[id];
      final revision = content.revision(id);
      if (token == null && previous == null ||
          previous == null && revision != null ||
          previous is List && previous.first == token) {
        continue;
      }
      try {
        if (token == null) {
          await content.write(id, null);
        } else {
          final file = await store.file(token);
          if (!await file.exists() || await file.length() > _limit) continue;
          final bytes = await file.readAsBytes();
          if (!active() ||
              settings.musicPhotoScope != scope ||
              token != settings.playlistPhotos.photo(_mode, scope, name)) {
            continue;
          }
          if ('${sha256.convert(bytes)}.png' != token) continue;
          await content.write(id, bytes);
        }
        if (active()) _seen[id] = [token, content.revision(id)];
      } catch (_) {
        // A missing local photo can be recovered from the next cloud revision.
      }
    }
  }

  Future<bool> apply(MergeReplica replica, bool Function() active) async {
    var changed = false;
    final scope = settings.musicPhotoScope;
    for (final (name, id) in _playlists(replica)) {
      if (!active() || settings.musicPhotoScope != scope) return changed;
      final previous = _seen[id];
      final current = settings.playlistPhotos.photo(_mode, scope, name);
      final revision = content.revision(id, complete: true);
      if (previous is List &&
              previous[1] == revision &&
              previous.first == current ||
          revision == null && previous == null) {
        continue;
      }
      if (revision == null) {
        if (content.revision(id) != null ||
            previous is! List ||
            current != previous.first) {
          continue;
        }
        settings.playlistPhotos.remove(_mode, scope, name);
        _seen.remove(id);
        changed = true;
        continue;
      }
      try {
        final bytes = await content.read(id);
        if (bytes == null || bytes.isEmpty || bytes.length > _limit) continue;
        final token = '${sha256.convert(bytes)}.png';
        await store.install(token, bytes);
        if (!active() ||
            settings.musicPhotoScope != scope ||
            !settings.playlists.containsKey(name) ||
            current != settings.playlistPhotos.photo(_mode, scope, name)) {
          continue;
        }
        settings.playlistPhotos.set(_mode, scope, name, token);
        _seen[id] = [token, revision];
        changed = true;
      } catch (_) {
        // Storage errors can be retried without rolling back the library merge.
      }
    }
    return changed;
  }
}
