import 'dart:isolate';

import 'listening.dart';
import 'native/core.dart';

class ListeningAnalysis {
  const ListeningAnalysis({
    required this.milliseconds,
    required this.plays,
    required this.timeOrder,
    required this.playOrder,
    required this.artistsByTime,
    required this.artistsByPlays,
  });

  final int milliseconds, plays;
  final List<MapEntry<String, ListeningTrack>> timeOrder, playOrder;
  final List<MapEntry<String, int>> artistsByTime, artistsByPlays;

  static bool supports(ListeningStats stats) =>
      stats.tracks.length >= 512 && NativeCore.instance != null;

  static Future<ListeningAnalysis?> prepare(ListeningStats stats) =>
      Isolate.run(
        () => calculate(stats),
        debugName: 'Auralis listening statistics',
      );

  static ListeningAnalysis? calculate(ListeningStats stats) {
    final tracks = stats.tracks.entries.toList();
    final core = NativeCore.instance;
    if (core == null) return null;
    final result = core.listeningSummary([
      for (final item in tracks)
        {
          'id': item.key,
          'title': item.value.title.toLowerCase(),
          'artist': _name(item.value.artist),
          'artist_key': _name(item.value.artist).toLowerCase(),
          'milliseconds': item.value.milliseconds,
          'plays': item.value.plays,
        },
    ]);
    if (result == null) return null;
    List<MapEntry<String, ListeningTrack>> order(String key) => [
      for (final slot in result[key] as List) tracks[slot as int],
    ];
    List<MapEntry<String, int>> artist(String key) => [
      for (final item in result[key] as List)
        MapEntry(item[0] as String, item[1] as int),
    ];
    return ListeningAnalysis(
      milliseconds: result['milliseconds'] as int,
      plays: result['plays'] as int,
      timeOrder: order('time_order'),
      playOrder: order('play_order'),
      artistsByTime: artist('artists_by_time'),
      artistsByPlays: artist('artists_by_plays'),
    );
  }

  static String _name(String value) =>
      value.trim().isEmpty ? 'Unknown artist' : value.trim();
}
