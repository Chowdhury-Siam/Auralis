import 'dart:isolate';

import 'artist_merges.dart';
import 'models.dart';
import 'native/core.dart';

typedef ArtistGroup = ({
  String key,
  String name,
  List<String> aliases,
  int count,
  int? latest,
  int? first,
  int? duration,
  int plays,
});

class MusicArtistIndex {
  static bool supports(List<Track> tracks) =>
      tracks.length >= 2048 && NativeCore.instance != null;

  static Future<List<ArtistGroup>?> prepare(
    List<Track> tracks,
    Map<String, String> aliases,
    Map<String, int> plays,
  ) => Isolate.run(
    () => calculate(tracks, aliases, plays),
    debugName: 'Auralis Music artists',
  );

  static List<ArtistGroup>? calculate(
    List<Track> tracks,
    Map<String, String> aliases,
    Map<String, int> plays,
  ) {
    final core = NativeCore.instance;
    if (core == null) return null;
    final slots = <String, int>{};
    final names = <List<String>>[];
    int project(String value) => slots.putIfAbsent(value, () {
      final raw = ArtistMerges.rawName(value);
      final name = aliases[ArtistMerges.key(raw)] ?? raw;
      names.add([name, name.toLowerCase(), ArtistMerges.key(value)]);
      return names.length - 1;
    });
    final rows = [
      for (final track in tracks)
        [
          project(track.artist),
          track.date,
          track.duration == Duration.zero ? null : track.duration.inMilliseconds,
          plays[track.id] ?? 0,
        ],
    ];
    final result = core.artistSummary({'names': names, 'tracks': rows});
    if (result == null) return null;
    return [
      for (final row in result.cast<Map<String, dynamic>>())
        (
          key: row['key'] as String,
          name: row['name'] as String,
          aliases: (row['aliases'] as List).cast<String>(),
          count: row['count'] as int,
          latest: row['latest'] as int?,
          first: row['first'] as int?,
          duration: row['duration'] as int?,
          plays: row['plays'] as int,
        ),
    ];
  }
}
