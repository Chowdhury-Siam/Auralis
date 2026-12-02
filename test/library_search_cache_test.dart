import 'package:auralis/library_search_cache.dart';
import 'package:flutter_test/flutter_test.dart';

class _Song {
  const _Song(this.title, this.date);
  final String title;
  final int date;
}

void main() {
  test(
    'library ordering and text survive rebuilds and invalidate independently',
    () {
      var normalizations = 0;
      final cache = LibrarySearchCache<_Song>((song) {
        normalizations++;
        return song.title.toLowerCase();
      });
      const a = _Song('BLUE train', 2);
      const b = _Song('Red train', 1);
      const c = _Song('Blue moon', 3);
      final songs = [a, b, c];

      List<_Song> select(
        String query, {
        int revision = 1,
        bool newest = true,
      }) => cache.select(
        songs,
        revision: revision,
        order: newest,
        compare: (a, b) =>
            newest ? b.date.compareTo(a.date) : a.date.compareTo(b.date),
        query: query,
      );

      final ordered = select('');
      expect(ordered, [c, a, b]);
      expect(select(''), same(ordered));
      expect(normalizations, 0);
      final blue = select('blue');
      expect(blue, [c, a]);
      expect(select('blue'), same(blue));
      expect(select('train'), [a, b]);
      expect(normalizations, songs.length);
      expect(select('train', newest: false), [b, a]);
      expect(normalizations, songs.length);

      const replacement = _Song('Green train', 4);
      songs[0] = replacement;
      expect(select('green', revision: 2), [replacement]);
      expect(select('blue', revision: 2), [c]);
      expect(ordered, [
        c,
        a,
        b,
      ], reason: 'Previously opened queues keep their order.');
      cache.clear();
      expect(select('', revision: 2), [replacement, c, b]);
    },
  );
}
