import 'package:flutter/material.dart';

import 'telegram/library_index_cache.dart';

/// Connects visible rows to revision-checked Music repository pages. Rows from
/// different revisions never coexist, and scrolling releases old windows.
class MusicQueryView<T> extends StatefulWidget {
  const MusicQueryView({
    super.key,
    required this.queryKey,
    required this.read,
    required this.builder,
    required this.empty,
    required this.fallback,
  });

  final Object queryKey;
  final Future<MusicBrowsePage<T>?> Function(
    int offset,
    int limit,
    List<int>? revision,
  )
  read;
  final Widget Function(int count, T? Function(int) rowAt, List<int> revision)
  builder;
  final WidgetBuilder empty;
  final WidgetBuilder fallback;

  @override
  State<MusicQueryView<T>> createState() => _MusicQueryViewState<T>();
}

class _MusicQueryViewState<T> extends State<MusicQueryView<T>> {
  static const _pageSize = 64;
  static const _retainedPages = 6;
  final _windows = <int, List<T>>{};
  final _waiting = <int>{};
  List<int>? _revision;
  int? _count;
  int _generation = 0;
  bool _active = false, _scheduled = false, _failed = false;

  @override
  void initState() {
    super.initState();
    _queue(0);
  }

  @override
  void didUpdateWidget(covariant MusicQueryView<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.queryKey != widget.queryKey) _reset();
  }

  void _reset() {
    _generation++;
    _windows.clear();
    _waiting.clear();
    _revision = null;
    _count = null;
    _failed = false;
    _queue(0);
  }

  void _queue(int offset) {
    if (_failed || !_waiting.add(offset)) return;
    if (_waiting.length > _retainedPages) _waiting.remove(_waiting.first);
    if (_active || _scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted) _drain();
    });
  }

  Future<void> _drain() async {
    if (_active || _waiting.isEmpty) return;
    _active = true;
    try {
      while (mounted && _waiting.isNotEmpty) {
        final offset = _waiting.first;
        final generation = _generation;
        final revision = _revision;
        MusicBrowsePage<T>? page;
        try {
          page = await widget.read(offset, _pageSize, revision);
        } catch (_) {
          page = null;
        }
        if (!mounted || generation != _generation) continue;
        _waiting.remove(offset);
        if (page == null ||
            page.offset != offset ||
            (offset > 0 && page.rows.isEmpty)) {
          setState(() {
            if (revision != null) {
              // A live change can invalidate a pending page before its event
              // reaches Flutter. Start again from the new publication.
              _reset();
            } else {
              _failed = true;
              _waiting.clear();
            }
          });
          continue;
        }
        final result = page;
        setState(() {
          _revision = result.revision;
          _count = result.count;
          _windows[offset] = result.rows;
          if (_windows.length > _retainedPages) {
            _windows.remove(_windows.keys.first);
          }
        });
      }
    } finally {
      _active = false;
    }
  }

  T? _rowAt(int index) {
    final offset = index - index % _pageSize;
    final window = _windows.remove(offset);
    if (window == null) {
      _queue(offset);
      return null;
    }
    _windows[offset] = window;
    final slot = index - offset;
    return slot < window.length ? window[slot] : null;
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return widget.fallback(context);
    final count = _count;
    if (count == null) return const Center(child: CircularProgressIndicator());
    if (count == 0) return widget.empty(context);
    return widget.builder(count, _rowAt, _revision!);
  }
}
