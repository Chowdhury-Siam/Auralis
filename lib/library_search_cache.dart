import 'dart:collection';

/// Reuses one library order and one search result across independent UI updates.
class LibrarySearchCache<T extends Object> {
  LibrarySearchCache(this._searchText);

  final String Function(T) _searchText;
  final _text = Expando<String>();
  Object? _revision, _order;
  List<T>? _ordered;
  String? _query;
  List<T> _result = const [];

  List<T> select(
    List<T> items, {
    required Object revision,
    required Object order,
    required int Function(T, T) compare,
    required String query,
  }) {
    if (revision != _revision || order != _order) {
      clear();
      _revision = revision;
      _order = order;
    }
    if (query.isEmpty) {
      return _ordered ??= UnmodifiableListView(items.toList()..sort(compare));
    }
    if (query != _query) {
      final ordered = _ordered;
      final previous = _query;
      final candidates =
          ordered != null && previous != null && query.startsWith(previous)
          ? _result
          : ordered ?? items;
      final filtered = filter(candidates, query).toList();
      if (ordered == null) filtered.sort(compare);
      _result = UnmodifiableListView(filtered);
      _query = query;
    }
    return _result;
  }

  void clear() {
    _revision = _order = _query = null;
    _ordered = null;
    _result = const [];
  }

  Iterable<T> filter(Iterable<T> items, String query) => query.isEmpty
      ? items
      : items.where(
          (item) => (_text[item] ??= _searchText(item)).contains(query),
        );
}
