import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart' show Wakelock;
import 'package:tiny_segmenter_dart/tiny_segmenter_dart.dart';

import 'app_popups.dart';
import 'discovery_widgets.dart';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'lyrics.dart';
import 'lyric_translation_plan.dart';
import 'lyrics_translation.dart';
import 'lyrics_added_translation.dart';
import 'external_links.dart';
import 'data_files.dart';
import 'models.dart';
import 'player.dart';
import 'wave_seek_bar.dart';
import 'now_playing_effects.dart';
import 'music_visualizer.dart';
import 'music_visualizer_data.dart';

part 'lyrics_word_view.dart';

class LyricsView extends StatefulWidget {
  const LyricsView({
    super.key,
    required this.player,
    required this.repository,
    required this.artwork,
    required this.onBack,
    this.backgroundColor,
    this.loadEmbedded,
    this.saveSongWithLyrics,
    this.files = const DataFiles(),
    this.openLink = openExternalLink,
    this.visualizerRendererBuilder,
  });
  final DataFiles files;
  final Future<void> Function(String) openLink;
  final MusicVisualizerRendererBuilder? visualizerRendererBuilder;
  final PlayerController player;
  final LyricsRepository repository;
  final Widget artwork;
  final VoidCallback onBack;
  // The player shell supplies the artwork backdrop behind immersive lyrics.
  final Color? backgroundColor;
  final Future<Lyrics?> Function(Track)? loadEmbedded;
  final Future<void> Function(Track, Lyrics, {required bool publish})?
  saveSongWithLyrics;
  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> with WidgetsBindingObserver {
  final _screenAwake = Wakelock();
  bool _visible = false, _viewFocused = true;
  int? _viewId;
  AppLifecycleState? _lifecycle;

  // Independent of playback, lyrics loading, translation and scrolling.
  void _updateScreenAwake() {
    if (_visible &&
        _viewFocused &&
        (_lifecycle == null || _lifecycle == AppLifecycleState.resumed)) {
      _screenAwake.enable();
    } else {
      _screenAwake.disable();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _viewId = View.of(context).viewId;
    _visible =
        TickerMode.valuesOf(context).enabled &&
        (ModalRoute.isCurrentOf(context) ?? true);
    _updateScreenAwake();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycle = state;
    _updateScreenAwake();
  }

  @override
  void didChangeViewFocus(ui.ViewFocusEvent event) {
    if (event.viewId != _viewId) return;
    _viewFocused = event.state == ui.ViewFocusState.focused;
    _updateScreenAwake();
  }

  ColorScheme get _colors => Theme.of(context).colorScheme;
  Track? _track;
  Lyrics? _lyrics, _translation;
  bool _translating = false, _showTranslation = false;
  bool _openingDeepL = false, _addingTranslation = false;
  String? _error;
  bool _importing = false, _savingSong = false;
  bool _loading = false, _synced = true, _looked = false;
  Object? _timingRequest;
  Lyrics? _manualSelection;
  int _generation = 0;
  MusicPanel _panel = MusicPanel.lyrics;
  bool _expandedVisualizer = false;
  Widget? _retainedLyricsBody;

  Widget _lyricsBody({required bool wide}) {
    // Keep the actual reading state, not a bitmap snapshot. While hidden,
    // reuse the subtree so position notifications cannot rebuild/scroll it.
    if (_panel == MusicPanel.lyrics || _retainedLyricsBody == null) {
      _retainedLyricsBody = _body(wide: wide);
    }
    return _retainedLyricsBody!;
  }

  Widget _contentPane({required bool wide}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Wrap(
          key: const ValueKey('music-panel-selector'),
          alignment: WrapAlignment.center,
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final panel in MusicPanel.values)
              AuralisChoiceChip(
                key: ValueKey('music-panel-${panel.name}'),
                icon: switch (panel) {
                  MusicPanel.lyrics => Icons.lyrics_outlined,
                  MusicPanel.spectrum => Icons.graphic_eq_rounded,
                  MusicPanel.visualizer => Icons.auto_awesome_rounded,
                },
                label: switch (panel) {
                  MusicPanel.lyrics => 'Lyrics',
                  MusicPanel.spectrum => 'Spectrum',
                  MusicPanel.visualizer => 'Visualizer',
                },
                selected: _panel == panel,
                showCheckmark: false,
                onSelected: () => setState(() {
                  _panel = panel;
                  if (panel == MusicPanel.lyrics) _expandedVisualizer = false;
                }),
              ),
          ],
        ),
      ),
      Expanded(
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Retain the redesigned Lyrics subtree and reading state while a
            // visualizer occupies the same panel. Hidden lyrics stop ticking.
            Offstage(
              offstage: _panel != MusicPanel.lyrics,
              child: TickerMode(
                enabled: _panel == MusicPanel.lyrics,
                child: _lyricsBody(wide: wide),
              ),
            ),
            if (_panel != MusicPanel.lyrics)
              MusicVisualizerPane(
                key: const ValueKey('music-visualizer-pane'),
                player: widget.player,
                mode: _panel,
                rendererBuilder: widget.visualizerRendererBuilder,
                fullscreen: _expandedVisualizer,
                onFullscreen: () =>
                    setState(() => _expandedVisualizer = !_expandedVisualizer),
              ),
          ],
        ),
      ),
    ],
  );

  @override
  void initState() {
    super.initState();
    _lifecycle = WidgetsBinding.instance.lifecycleState;
    WidgetsBinding.instance.addObserver(this);
    widget.repository.addListener(_repositoryChanged);
    _reset();
  }

  @override
  void didUpdateWidget(LyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository != widget.repository) {
      oldWidget.repository.removeListener(_repositoryChanged);
      widget.repository.addListener(_repositoryChanged);
    }
    if (!identical(widget.player.current, _track) ||
        oldWidget.repository != widget.repository ||
        _lastTranslationOptions != _translationOptions) {
      _reset();
    }
  }

  Object? _lastTranslationOptions;
  (Track, Lyrics, TranslationDirection)? _filteredDeepL;
  Object? _automaticTranslationAttempt;
  Object get _translationOptions => (
    widget.player.settings.automaticTranslation,
    widget.player.settings.translationFirst,
    widget.player.settings.translationFallback,
    widget.player.settings.translationDirection,
    widget.repository.selectedDeepLKeyId,
  );

  void _repositoryChanged() {
    if (!mounted || _track == null || _loading || _importing) return;
    final source = widget.repository.cached(_track!);
    if (source == null) return;
    final translated = widget.repository.translated(_track!, source);
    if (!identical(source, _lyrics)) {
      setState(() {
        ++_generation;
        _lyrics = source;
        _translation = null;
        _translating = false;
        _showTranslation = false;
        _looked = true;
        _synced = source.lines.isNotEmpty;
      });
    }
    if ((widget.player.settings.automaticTranslation ||
            widget.repository.addedTranslation(_track!, source) != null) &&
        translated != null &&
        !identical(translated, _translation)) {
      setState(() {
        _translation = translated;
        _showTranslation = true;
      });
    }
    _upgradeTiming();
    _translateAutomatically();
  }

  void _translateAutomatically() {
    final attempt = (_lyrics, _translationOptions);
    if (widget.player.settings.automaticTranslation &&
        _lyrics != null &&
        _automaticTranslationAttempt != attempt &&
        _translation == null &&
        !_translating &&
        !_loading &&
        _timingRequest == null &&
        LyricsTranslator.supportsAutomatic(
          _lyrics!,
          direction: widget.player.settings.translationDirection,
        )) {
      _automaticTranslationAttempt = attempt;
      unawaited(_translateInApp(automatic: true));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _screenAwake.disable();
    ++_generation;
    widget.repository.removeListener(_repositoryChanged);
    super.dispose();
  }

  void _reset() {
    _lastTranslationOptions = _translationOptions;
    _automaticTranslationAttempt = null;
    _timingRequest = null;
    _manualSelection = null;
    _generation++;
    _translation = null;
    _translating = false;
    _showTranslation = false;
    _track = widget.player.current;
    _lyrics = _track == null ? null : widget.repository.cached(_track!);
    _restoreAddedTranslation();
    _looked = _track != null && widget.repository.contains(_track!);
    _loading = false;
    _error = null;
    _synced = _lyrics == null || _lyrics!.lines.isNotEmpty;
    if (_track != null && !_looked) {
      unawaited(
        _load(
          embedded: true,
          online: widget.player.settings.automaticLyrics,
          preferCache: true,
        ),
      );
    } else {
      _upgradeTiming();
      _translateAutomatically();
    }
  }

  Future<void> _load({
    bool embedded = false,
    bool online = true,
    bool preferCache = false,
  }) async {
    final track = _track;
    if (track == null || _loading) return;
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _translation = null;
      _translating = false;
      _showTranslation = false;
      _error = null;
    });
    try {
      Lyrics? lyrics = preferCache
          ? await widget.repository.loadCached(track)
          : null;
      if (lyrics == null && embedded && widget.loadEmbedded != null) {
        try {
          lyrics = await widget.loadEmbedded!(track);
        } catch (_) {
          // Unavailable tags must not prevent the online fallback.
        }
      }
      if (!mounted || generation != _generation) return;
      if (lyrics != null &&
          lyrics.plain.trim().isEmpty &&
          !lyrics.lines.any((line) => line.text.trim().isNotEmpty) &&
          !lyrics.instrumental) {
        lyrics = null;
      }
      if (lyrics == null && online) {
        lyrics = await widget.repository.find(track, refresh: !preferCache);
      }
      if (!mounted || generation != _generation) return;
      final result = lyrics;
      setState(() {
        if (result != null) {
          _lyrics = result;
          unawaited(widget.repository.save(track, result));
          _synced = result.lines.isNotEmpty;
        }
        _looked = online || result != null;
      });
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() {
          _error = 'Could not load lyrics. Check your connection and try again, or paste lyrics.';
        });
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() {
          _loading = false;
          _restoreAddedTranslation();
        });
        _upgradeTiming();
        _translateAutomatically();
      }
    }
  }

  void _upgradeTiming() {
    final track = _track;
    if (track == null || !_looked || _error != null ||
        !widget.player.settings.automaticLyrics || _translation != null) {
      return;
    }
    final original = _lyrics;
    if (original != null &&
        (identical(original, _manualSelection) || !original.online ||
         original.hasFineTiming || original.instrumental ||
         original.embedded || original.imported || original.edited ||
         widget.repository.addedTranslation(track, original) != null)) {
      return;
    }
    unawaited(_findDetailedTiming(automatic: true));
  }

  Future<void> _findDetailedTiming({bool automatic = false}) async {
    final track = _track;
    if (track == null || _loading || _importing || _timingRequest != null) return;
    final generation = _generation, original = _lyrics;
    final repository = widget.repository;
    final request = Object();
    if (automatic) {
      _timingRequest = request;
    } else {
      setState(() => _timingRequest = request);
    }
    try {
      final result = await repository.findDetailedTiming(track, automatic: automatic);
      if (!mounted || generation != _generation || !identical(original, _lyrics) ||
          _importing || _addingTranslation ||
          automatic && (_translation != null || _translating)) {
        return;
      }
      if (result == null) {
        if (!automatic) showAuralisNotice(context, 'Word timing is unavailable for this recording.');
        return;
      }
      if (result.hasFineTiming) _useLyrics(track, result);
    } catch (_) {
      if (mounted && generation == _generation && !automatic) {
        showAuralisNotice(context, 'Could not look up word timing.');
      }
    } finally {
      if (mounted && identical(request, _timingRequest)) {
        if (automatic) {
          _timingRequest = null;
        } else {
          setState(() => _timingRequest = null);
        }
        _translateAutomatically();
      }
    }
  }

  Future<void> _import() async {
    final track = _track;
    if (track == null || _importing) return;
    final generation = _generation;
    setState(() => _importing = true);
    try {
      final path = await widget.files.openLyrics();
      if (path == null || !mounted || generation != _generation) return;
      final bytes = await widget.files.readBytes(
        path,
        maxBytes: Lyrics.maxFileBytes,
      );
      final lyrics = Lyrics.fromFileBytes(bytes);
      if (!mounted || generation != _generation || !identical(track, _track)) {
        return;
      }
      _useLyrics(track, lyrics);
    } catch (_) {
      if (mounted && generation == _generation) {
        showAuralisNotice(
          context,
          'Could not import lyrics. Choose an LRC, TTML, or QRC file up to 256 KiB.',
        );
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _paste() async {
    final track = _track;
    if (track == null) return;
    var text = '';
    final lyrics = await showAuralisDialog<Lyrics>(
      context: context,
      builder: (context) {
        String? error;
        return StatefulBuilder(
          builder: (context, update) => AuralisDialog(
            icon: Icons.lyrics_outlined,
            title: const Text('Paste lyrics'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Use plain text, LRC, TTML or QRC. Kept for this app session.',
                ),
                const SizedBox(height: 12),
                TextField(
                  contextMenuBuilder: auralisTextContextMenu,
                  onChanged: (value) => text = value,
                  minLines: 4,
                  maxLines: 9,
                  maxLength: 256 * 1024,
                  decoration: InputDecoration(
                    hintText: '[00:12.50] A lyric line',
                    errorText: error,
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () {
                  try {
                    final result = Lyrics.parse(text);
                    if (result.plain.isEmpty && result.lines.isEmpty) {
                      throw const FormatException('Paste some lyrics first.');
                    }
                    Navigator.pop(context, result);
                  } on FormatException catch (e) {
                    update(() {
                      error = e.message;
                    });
                  }
                },
                child: const Text('Use lyrics'),
              ),
            ],
          ),
        );
      },
    );
    if (!mounted || !identical(track, _track) || lyrics == null) return;
    _useLyrics(track, lyrics);
  }

  void _useLyrics(Track track, Lyrics lyrics, {bool manualSelection = false}) {
    _manualSelection = manualSelection ? lyrics : null;
    _generation++;
    setState(() {
      _lyrics = lyrics;
      _translation = null;
      _translating = false;
      _showTranslation = false;
      _looked = true;
      _loading = false;
      _error = null;
      _synced = lyrics.lines.isNotEmpty;
      _restoreAddedTranslation();
    });
    unawaited(widget.repository.save(track, lyrics));
    _translateAutomatically();
  }

  Future<void> _searchOnline() async {
    final track = _track;
    if (track == null || _loading) return;
    final repository = widget.repository;
    final queries = {
      LyricsSearchBy.title: track.title.trim(),
      LyricsSearchBy.artist: track.artist.trim(),
    };
    Future<List<LyricsSearchMatch>>? request;
    LyricsSearchBy? selected;
    final lyrics = await showAuralisDialog<Lyrics>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          void search(LyricsSearchBy by) {
            final query = queries[by]!.trim();
            if (query.isEmpty || query.length > 1000) return;
            FocusScope.of(context).unfocus();
            update(() {
              selected = by;
              request = repository.search(track, by, query: query);
            });
          }

          return FutureBuilder(
            future: request,
            builder: (context, snapshot) {
              final waiting =
                  snapshot.connectionState == ConnectionState.waiting;
              final matches = snapshot.data ?? const <LyricsSearchMatch>[];
              return AuralisDialog(
                icon: Icons.manage_search_rounded,
                title: const Text('Search lyrics by'),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Edit a field, then search by song name or artist.',
                    ),
                    const SizedBox(height: 16),
                    for (final MapEntry(key: by, value: query)
                        in queries.entries)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(
                              child: TextFormField(
                                contextMenuBuilder: auralisTextContextMenu,
                                key: ValueKey('lyrics-search-${by.name}'),
                                initialValue: query,
                                textInputAction: TextInputAction.search,
                                maxLength: 1000,
                                decoration: InputDecoration(
                                  labelText: by == LyricsSearchBy.title
                                      ? 'Song name'
                                      : 'Artist',
                                  counterText: '',
                                  prefixIcon: Icon(
                                    by == LyricsSearchBy.title
                                        ? Icons.music_note_rounded
                                        : Icons.person_rounded,
                                  ),
                                ),
                                onChanged: (value) => update(() {
                                  queries[by] = value;
                                  // Edited queries invalidate even pending results.
                                  selected = null;
                                  request = null;
                                }),
                                onFieldSubmitted: (_) => search(by),
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton.filledTonal(
                              key: ValueKey('lyrics-search-submit-${by.name}'),
                              tooltip: by == LyricsSearchBy.title
                                  ? 'Search by song name'
                                  : 'Search by artist',
                              onPressed:
                                  !waiting &&
                                      query.trim().isNotEmpty &&
                                      query.trim().length <= 1000
                                  ? () => search(by)
                                  : null,
                              icon: const Icon(Icons.search_rounded),
                            ),
                          ],
                        ),
                      ),
                    if (selected != null) ...[
                      const Divider(),
                      if (waiting)
                        const LinearProgressIndicator(
                          semanticsLabel: 'Searching for lyrics',
                        )
                      else if (snapshot.hasError)
                        const Text(
                          'Could not search LRCLIB. Edit your search or try again.',
                        )
                      else if (matches.isEmpty)
                        const Text(
                          'No matches. Edit your search or try the other field.',
                        )
                      else ...[
                        const Text('Choose a match to use its lyrics.'),
                        for (final match in matches)
                          AuralisChoiceTile(
                            title: Text(
                              match.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              [
                                match.artist,
                                if (match.album.isNotEmpty) match.album,
                                if (match.duration case final duration?)
                                  '${duration.inMinutes}:${(duration.inSeconds % 60).toString().padLeft(2, '0')}',
                                if (match.lyrics.instrumental)
                                  'Instrumental'
                                else
                                  match.lyrics.lines.isEmpty
                                      ? 'Plain lyrics'
                                      : 'Synced lyrics',
                              ].join(' · '),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: () => Navigator.pop(context, match.lyrics),
                          ),
                      ],
                    ],
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
    if (!mounted ||
        lyrics == null ||
        !identical(repository, widget.repository) ||
        !identical(track, _track) ||
        !identical(track, widget.player.current)) {
      return;
    }
    _useLyrics(track, lyrics, manualSelection: true);
  }

  Future<void> _translateInApp({bool automatic = false}) async {
    final source = _lyrics, track = _track;
    if (source == null || track == null || _loading || _translating) return;
    if (_translation != null) {
      setState(() => _showTranslation = !_showTranslation);
      return;
    }
    final generation = _generation;
    bool active() =>
        mounted &&
        generation == _generation &&
        identical(source, _lyrics) &&
        identical(track, _track) &&
        identical(track, widget.player.current);
    final confirmed =
        automatic ||
        widget.player.settings.automaticTranslation ||
        await showAuralisDialog<bool>(
              context: context,
              builder: (context) => AuralisDialog(
                icon: Icons.translate_rounded,
                title: Text(widget.player.settings.translationDirection.label),
                content: Text(
                  'Translate with ${widget.player.settings.translationFirst.label}'
                  '${widget.player.settings.translationFallback == null ? '' : ', then ${widget.player.settings.translationFallback!.label}'}. '
                  'Lyric text is sent to these services. Translations are cached on this device.',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Cancel'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('Translate'),
                  ),
                ],
              ),
            ) ==
            true;
    if (!confirmed || !active()) return;
    setState(() => _translating = true);
    try {
      final result = await widget.repository.translateJapanese(
        track,
        source,
        active: active,
      );
      if (!active()) return;
      setState(() {
        _translation =
            widget.repository.addedTranslation(track, source) ?? result;
        _showTranslation = true;
      });
    } catch (error) {
      if (!mounted || !active() || automatic) return;
      showAuralisNotice(
        context,
        error is TranslationFailure
            ? error.message
            : 'Could not translate. Try again later.',
      );
    } finally {
      if (active()) setState(() => _translating = false);
    }
  }

  Future<void> _openDeepL() async {
    final source = _lyrics, track = _track;
    if (source == null || track == null || _loading || _openingDeepL) return;
    final direction = widget.player.settings.translationDirection;
    final plan = LyricTranslationPlan(source, direction);
    if (plan.hasPairedRows && plan.pieces.isEmpty) return;
    final offerFiltered = plan.modifiesClipboard && plan.pieces.isNotEmpty;
    final generation = _generation;
    bool active() =>
        mounted &&
        generation == _generation &&
        identical(source, _lyrics) &&
        identical(track, widget.player.current);
    final selected = await showAuralisDialog<String>(
      context: context,
      builder: (context) => AuralisDialog(
        icon: Icons.translate_rounded,
        title: const Text('Translate with DeepL'),
        content: Text(
          offerFiltered
              ? 'Copy just the text that needs translation, without timestamps or repeated lines. '
                    'Choose ${direction.label} in DeepL. Then use Add translation here and keep one line per copied line.'
              : 'Copy the original lyrics, including available timestamps, and open DeepL in your browser. '
                    'Choose your translation languages and paste the lyrics there. Then use Add translation here '
                    'to paste the result alongside the original.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'add-translation'),
            child: const Text('Add translation'),
          ),
          if (offerFiltered) ...[
            if (!plan.hasPairedRows)
              TextButton(
                onPressed: () => Navigator.pop(context, 'open'),
                child: const Text('Copy lyrics & open DeepL'),
              ),
            FilledButton(
              onPressed: () => Navigator.pop(context, 'filtered'),
              child: const Text('Copy text to translate & open DeepL'),
            ),
          ] else
            FilledButton(
              onPressed: () => Navigator.pop(context, 'open'),
              child: const Text('Copy lyrics & open DeepL'),
            ),
        ],
      ),
    );
    if (selected == null || !active()) return;
    if (selected == 'add-translation') {
      await _addTranslation();
      return;
    }
    setState(() => _openingDeepL = true);
    try {
      final filtered = selected == 'filtered';
      final text = filtered
          ? plan.pieces.map((piece) => piece.text).join('\n')
          : source.timestampedText;
      await Clipboard.setData(ClipboardData(text: text));
      if (!active()) return;
      await widget.openLink('https://www.deepl.com/en/translator');
      if (!mounted || !active()) return;
      _filteredDeepL = filtered ? (track, source, direction) : null;
      showAuralisNotice(
        context,
        'Lyrics copied. Paste them into DeepL to translate.',
      );
    } catch (_) {
      if (!mounted || !active()) return;
      showAuralisNotice(
        context,
        'Could not copy lyrics or open DeepL. Please try again.',
      );
    } finally {
      if (mounted) setState(() => _openingDeepL = false);
    }
  }

  void _restoreAddedTranslation() {
    final source = _lyrics, track = _track;
    if (source == null || track == null) return;
    final value = widget.repository.addedTranslation(track, source);
    if (value != null) {
      _translation = value;
      _showTranslation = true;
    }
  }

  Future<void> _addTranslation() async {
    final source = _lyrics, track = _track, repository = widget.repository;
    if (source == null || track == null || _loading || _addingTranslation) {
      return;
    }
    final generation = _generation;
    bool active() =>
        mounted &&
        generation == _generation &&
        identical(repository, widget.repository) &&
        identical(source, _lyrics) &&
        identical(track, _track) &&
        identical(track, widget.player.current);
    setState(() => _addingTranslation = true);
    var text = '';
    String? error;
    final direction = widget.player.settings.translationDirection;
    final plan = LyricTranslationPlan(source, direction);
    final offerFiltered = plan.modifiesClipboard && plan.pieces.isNotEmpty;
    var filtered =
        offerFiltered && _filteredDeepL == (track, source, direction);
    try {
      final result = await showAuralisDialog<({String text, bool saveSong})>(
        context: context,
        builder: (dialog) => StatefulBuilder(
          builder: (context, update) {
            void submit(bool saveSong) {
              try {
                final expanded = filtered
                    ? plan.expandBrowserResult(source, text)
                    : text;
                addLyricsTranslation(source, expanded);
                Navigator.pop(dialog, (text: expanded, saveSong: saveSong));
              } on FormatException catch (failure) {
                update(() => error = failure.message);
              }
            }

            return AuralisDialog(
              icon: Icons.translate_rounded,
              title: const Text('Add translation'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Paste your DeepL result or another translation. Keep one translated line '
                    'per original lyric line, or keep the original LRC timestamps. '
                    'The original stays intact; translated lines appear with it. '
                    'Add & save song writes both into a separate audio file’s lyrics metadata.',
                  ),
                  const SizedBox(height: 12),
                  if (offerFiltered)
                    AuralisOptionCard(
                      selected: filtered,
                      child: CheckboxListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10,
                        ),
                        value: filtered,
                        title: const Text('Use filtered DeepL result'),
                        subtitle: Text(
                          'Match the ${plan.pieces.length} copied lines.',
                        ),
                        onChanged: (value) => update(() {
                          filtered = value == true;
                          error = null;
                        }),
                      ),
                    ),
                  TextField(
                    contextMenuBuilder: auralisTextContextMenu,
                    key: const ValueKey('lyrics-translation-input'),
                    minLines: 4,
                    maxLines: 8,
                    maxLength: Lyrics.maxFileBytes,
                    onChanged: (value) => text = value,
                    decoration: InputDecoration(
                      labelText: 'Translated lyrics',
                      hintText: 'Paste the translation here',
                      errorText: error,
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: const Text('Cancel'),
                ),
                TextButton(
                  onPressed: () => submit(false),
                  child: const Text('Add translation'),
                ),
                if (widget.saveSongWithLyrics != null && track.fileId != null)
                  FilledButton(
                    onPressed: () => submit(true),
                    child: const Text('Add & save song'),
                  ),
              ],
            );
          },
        ),
      );
      if (result == null || !active()) return;
      final bilingual = await repository.addTranslation(
        track,
        source,
        result.text,
      );
      if (!active()) return;
      setState(() {
        _translation = bilingual;
        _showTranslation = true;
      });
      if (result.saveSong) {
        await _saveTaggedSong(publish: false, includeTranslation: true);
      }
    } catch (failure) {
      if (mounted && active()) {
        showAuralisNotice(
          context,
          failure is FormatException
              ? failure.message
              : 'Could not add this translation. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _addingTranslation = false);
    }
  }

  Widget _message(String text) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 16, height: 1.6),
      ),
    ),
  );

  Future<void> _saveTaggedSong({
    required bool publish,
    bool? includeTranslation,
  }) async {
    final track = _track, lyrics = _lyrics;
    if (track == null || lyrics == null || _savingSong) return;
    final bilingual =
        _translation ?? widget.repository.translated(track, lyrics);
    if (bilingual != null && includeTranslation == null) {
      var include = true;
      final choice = await showAuralisDialog<bool>(
        context: context,
        builder: (dialog) => StatefulBuilder(
          builder: (context, update) => AuralisDialog(
            icon: Icons.edit_note_rounded,
            title: const Text('Lyrics metadata'),
            content: AuralisSwitchTile(
              title: const Text('Include translation'),
              subtitle: const Text(
                'Keep original and translated lines together in the audio file.',
              ),
              value: include,
              onChanged: (value) => update(() => include = value),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, include),
                child: const Text('Continue'),
              ),
            ],
          ),
        ),
      );
      if (!mounted ||
          choice == null ||
          !identical(track, _track) ||
          !identical(lyrics, _lyrics) ||
          !identical(track, widget.player.current)) {
        return;
      }
      includeTranslation = choice;
    }
    setState(() => _savingSong = true);
    try {
      await widget.saveSongWithLyrics?.call(
        track,
        includeTranslation == true ? bilingual ?? lyrics : lyrics,
        publish: publish,
      );
    } finally {
      if (mounted) setState(() => _savingSong = false);
    }
  }

  PopupMenuItem<String> _menuAction({
    required String value,
    required bool enabled,
    required IconData icon,
    required String title,
    required String subtitle,
    String? alternateValue,
  }) => PopupMenuItem<String>(
    value: value,
    enabled: enabled,
    padding: EdgeInsets.zero,
    child: Builder(
      builder: (context) {
        void openAlternate() => Navigator.pop(context, alternateValue);
        final alternate = enabled && alternateValue != null;
        final entry = AuralisMenuRow(
          icon: icon,
          title: title,
          subtitle: subtitle,
          enabled: enabled,
          trailing: alternate
              ? IconButton(
                  tooltip: 'Search by song name or artist',
                  onPressed: openAlternate,
                  style: IconButton.styleFrom(
                    minimumSize: const Size(40, 36),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.tune_rounded, size: 18),
                )
              : null,
        );
        return alternate
            ? GestureDetector(
                behavior: HitTestBehavior.opaque,
                onLongPress: openAlternate,
                onSecondaryTap: openAlternate,
                child: entry,
              )
            : entry;
      },
    ),
  );

  List<PopupMenuEntry<String>> _translationActions() {
    final source = _lyrics;
    final plan = source == null || source.instrumental
        ? null
        : LyricTranslationPlan(
            source,
            widget.player.settings.translationDirection,
          );
    final canTranslate = plan?.pieces.isNotEmpty ?? false;
    final alreadyTranslated = plan?.hasPairedRows == true && !canTranslate;
    return [
      _menuAction(
        value: 'translate',
        enabled:
            !_loading &&
            !_translating &&
            !_openingDeepL &&
            (canTranslate || _translation != null),
        icon: Icons.translate_rounded,
        title: _showTranslation
            ? 'Show original lyrics'
            : alreadyTranslated
            ? 'Translation already included'
            : 'Translate in Auralis',
        subtitle:
            '${widget.player.settings.translationDirection.label} · ${widget.player.settings.translationFirst.label}',
      ),
      _menuAction(
        value: 'add-translation',
        enabled:
            !_loading &&
            !_addingTranslation &&
            _lyrics != null &&
            !_lyrics!.instrumental &&
            _lyrics!.plain.trim().isNotEmpty,
        icon: Icons.playlist_add_rounded,
        title: 'Add translation',
        subtitle: 'Paste translated lyrics alongside the original.',
      ),
      _menuAction(
        value: 'deepl',
        enabled:
            !_loading &&
            !_translating &&
            !_openingDeepL &&
            plan != null &&
            source!.plain.trim().isNotEmpty &&
            !alreadyTranslated,
        icon: Icons.open_in_new_rounded,
        title: 'Translate with DeepL',
        subtitle: 'Copy lyrics with timestamps to your browser.',
      ),
    ];
  }

  Widget _options() => AuralisPopupMenu<String>(
    tooltip: 'Lyrics options',
    constraints: const BoxConstraints(minWidth: 280, maxWidth: 416),
    icon: const Icon(Icons.more_horiz_rounded),
    onSelected: (value) {
      if (value == 'import') {
        unawaited(_import());
      } else if (value == 'translate') {
        unawaited(_translateInApp());
      } else if (value == 'deepl') {
        unawaited(_openDeepL());
      } else if (value == 'add-translation') {
        unawaited(_addTranslation());
      } else if (value == 'embedded') {
        unawaited(_load(embedded: true, online: false));
      } else if (value == 'save-tagged' || value == 'publish-tagged') {
        unawaited(_saveTaggedSong(publish: value == 'publish-tagged'));
      } else if (value == 'find-by') {
        unawaited(_searchOnline());
      } else if (value == 'find-timed') {
        unawaited(_findDetailedTiming());
      } else {
        unawaited(value == 'paste' ? _paste() : _load());
      }
    },
    itemBuilder: (_) => [
      ..._translationActions(),
      _menuDivider,
      _menuAction(
        value: 'import',
        enabled: _track != null && !_importing,
        icon: Icons.file_open_rounded,
        title: 'Import timed lyrics',
        subtitle: 'Use a local synced-lyrics file.',
      ),
      if (widget.loadEmbedded != null)
        _menuAction(
          value: 'embedded',
          enabled: _track != null && !_loading,
          icon: Icons.music_note_rounded,
          title: 'Read lyrics from music file',
          subtitle: 'Try embedded lyrics from this track.',
        ),
      _menuAction(
        value: 'find',
        alternateValue: 'find-by',
        enabled: _track != null && !_loading,
        icon: Icons.search_rounded,
        title: 'Find lyrics online',
        subtitle: _lyrics?.provider == null
            ? 'Hold for search options.'
            : 'Current: ${_lyrics!.provider} · Hold for search options.',
      ),
      _menuAction(
        value: 'find-timed',
        enabled: _track != null && !_loading && _timingRequest == null,
        icon: Icons.graphic_eq_rounded,
        title: 'Find word timing',
        subtitle: _timingRequest == null
            ? 'Look up word and syllable timing for this recording.'
            : 'Checking for detailed timing…',
      ),
      _menuAction(
        value: 'paste',
        enabled: _track != null,
        icon: Icons.content_paste_rounded,
        title: 'Paste lyrics',
        subtitle: 'Enter plain text or timestamped LRC.',
      ),
      if (widget.saveSongWithLyrics != null &&
          _track?.fileId != null &&
          _lyrics != null &&
          !_lyrics!.instrumental) ...[
        _menuDivider,
        _menuAction(
          value: 'save-tagged',
          enabled: !_savingSong && !_loading,
          icon: Icons.download_rounded,
          title: 'Save song with lyrics',
          subtitle: 'Download an audio file with lyrics embedded.',
        ),
        _menuAction(
          value: 'publish-tagged',
          enabled: !_savingSong && !_loading,
          icon: Icons.cloud_upload_outlined,
          title: 'Update Telegram song',
          subtitle: 'Embed lyrics and optionally edit the title or artist.',
        ),
      ],
    ],
  );

  static const _menuDivider = PopupMenuDivider(
    height: 8,
    thickness: 1,
    indent: 8,
    endIndent: 8,
  );

  Widget _body({required bool wide}) {
    final lyrics = _showTranslation ? _translation ?? _lyrics : _lyrics;
    if (_track == null) return _message('Choose a track to see its lyrics.');
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (lyrics?.instrumental == true) {
      return LyricsWaitingIndicator(
        key: const ValueKey('lyrics-waiting'),
        label: 'Instrumental · no lyrics',
        playing: widget.player.audio.playing && !widget.player.audio.buffering,
        reducedMotion: widget.player.settings.reducedMotion,
      );
    }
    if (lyrics == null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: MediaStatusCard(
            icon: Icons.lyrics_rounded,
            title:
                _error ??
                (_looked
                    ? 'No lyrics found for this song.'
                    : 'Lyrics are unavailable.'),
            description: 'Online lookup uses your selected lyric sources. It sends the song title, artist and duration.',
            actions: [
              FilledButton.tonalIcon(
                onPressed: _load,
                icon: const Icon(Icons.search_rounded, size: 18),
                label: const Text('Find lyrics'),
              ),
              TextButton.icon(
                onPressed: _importing ? null : _import,
                icon: const Icon(Icons.file_open_outlined, size: 18),
                label: const Text('Import timed lyrics'),
              ),
              TextButton(
                onPressed: _paste,
                child: const Text('Paste lyrics instead'),
              ),
            ],
          ),
        ),
      );
    }
    if (_synced && lyrics.lines.isNotEmpty) {
      return _SyncedLyrics(
        key: ObjectKey(lyrics),
        lyrics: lyrics,
        player: widget.player,
        wide: wide,
      );
    }
    return SingleChildScrollView(
      key: ObjectKey(lyrics),
      padding: EdgeInsets.symmetric(horizontal: 20, vertical: wide ? 42 : 24),
      child: Center(
        child: SelectableText(
          lyrics.plain,
          contextMenuBuilder: auralisTextContextMenu,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: wide ? 24 : 20,
            fontWeight: FontWeight.w600,
            height: 1.7,
          ),
        ),
      ),
    );
  }

  Widget _mode(bool synced) {
    final selected = _synced == synced;
    final label = synced ? 'Synced' : 'Static';
    return Expanded(
      child: Semantics(
        selected: selected,
        child: TextButton(
          key: ValueKey(synced ? 'lyrics-synced-mode' : 'lyrics-static-mode'),
          style: TextButton.styleFrom(
            backgroundColor: selected
                ? _colors.onSurface.withValues(alpha: .12)
                : Colors.transparent,
            foregroundColor: selected
                ? _colors.onSurface
                : _colors.onSurfaceVariant,
            disabledForegroundColor: _colors.onSurfaceVariant,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            textStyle: Theme.of(context).textTheme.labelLarge
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          onPressed: synced && _lyrics!.lines.isEmpty
              ? null
              : () => setState(() => _synced = synced),
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
    );
  }

  Widget _header({required bool wide}) => Padding(
    padding: EdgeInsets.fromLTRB(wide ? 8 : 6, 2, 6, 2),
    child: Row(
      key: const ValueKey('lyrics-song-pill'),
      children: [
        IconButton(
          key: const ValueKey('lyrics-back'),
          onPressed: widget.onBack,
          tooltip: 'Back to cover',
          icon: Icon(
            wide ? Icons.expand_more_rounded : Icons.arrow_back_rounded,
          ),
        ),
        if (!wide) ...[
          _cover(size: 44, radius: 9),
          const SizedBox(width: 10),
          Expanded(child: _trackDetails(wide: false)),
        ],
        if (_lyrics != null &&
            !_lyrics!.instrumental &&
            _lyrics!.plain.trim().isNotEmpty)
          AuralisPopupMenu<String>(
            key: const ValueKey('lyrics-translate'),
            tooltip: 'Translate lyrics',
            enabled: !_loading && !_openingDeepL && !_translating,
            constraints: const BoxConstraints(minWidth: 260, maxWidth: 300),
            icon: _translating
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(
                    Icons.translate_rounded,
                    color: _showTranslation ? _colors.primary : null,
                  ),
            itemBuilder: (_) => _translationActions(),
            onSelected: (value) => unawaited(
              value == 'deepl'
                  ? _openDeepL()
                  : value == 'add-translation'
                  ? _addTranslation()
                  : _translateInApp(),
            ),
          ),
        _options(),
        if (wide) const Spacer(),
      ],
    ),
  );

  Widget _cover({required double size, required double radius}) => ClipRRect(
    key: const ValueKey('lyrics-artwork'),
    borderRadius: BorderRadius.circular(radius),
    child: SizedBox.square(dimension: size, child: widget.artwork),
  );

  Widget _trackDetails({required bool wide}) {
    final track = _track;
    final source = track?.source.trim() ?? '';
    final artist = track?.artist.trim() ?? '';
    final format = switch (track?.mime.toLowerCase().split(';').first.trim()) {
      'audio/flac' || 'audio/x-flac' => 'FLAC',
      'audio/mpeg' || 'audio/mp3' => 'MP3',
      'audio/mp4' || 'audio/x-m4a' => 'M4A',
      'audio/aac' => 'AAC',
      'audio/ogg' => 'OGG',
      'audio/opus' => 'OPUS',
      'audio/wav' || 'audio/x-wav' => 'WAV',
      _ => null,
    };
    final align = wide ? TextAlign.center : TextAlign.start;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: wide
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        Text(
          track?.title ?? 'Nothing playing',
          maxLines: wide ? 2 : 1,
          overflow: TextOverflow.ellipsis,
          textAlign: align,
          style: TextStyle(
            fontSize: wide ? 27 : 16,
            fontWeight: FontWeight.w800,
          ),
        ),
        if (artist.isNotEmpty) ...[
          SizedBox(height: wide ? 7 : 2),
          Text(
            artist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: align,
            style: TextStyle(
              fontSize: wide ? 17 : 12,
              color: _colors.onSurfaceVariant,
            ),
          ),
        ],
        if (wide && source.isNotEmpty && source != artist) ...[
          const SizedBox(height: 5),
          Text(
            source,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: align,
            style: TextStyle(fontSize: 14, color: _colors.onSurfaceVariant),
          ),
        ],
        if (wide && format != null) ...[
          const SizedBox(height: 12),
          DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: _colors.outlineVariant),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Text(format, style: const TextStyle(fontSize: 10)),
            ),
          ),
        ],
      ],
    );
  }

  Widget _artworkPane() => Padding(
    padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
    child: LayoutBuilder(
      builder: (context, box) {
        final scale = MediaQuery.textScalerOf(context);
        final metadata = scale.scale(164);
        final size = math.min(
          660.0,
          math.min(
            box.maxWidth * .80,
            math.max(56.0, box.maxHeight - metadata),
          ),
        );
        return Center(
          child: SingleChildScrollView(
            primary: false,
            child: SizedBox(
              width: size,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _cover(size: size, radius: 18),
                  const SizedBox(height: 20),
                  _trackDetails(wide: true),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );

  Widget _playButton(bool reduced) {
    final player = widget.player, audio = player.audio;
    const size = 44.0;
    return SizedBox(
      width: size,
      height: size,
      child: IconButton.filled(
        key: const ValueKey('lyrics-play-pause'),
        tooltip: audio.playing ? 'Pause' : 'Play',
        style:
            IconButton.styleFrom(
              backgroundColor: _colors.onSurface,
              foregroundColor: _colors.surface,
              disabledBackgroundColor: _colors.onSurface.withValues(alpha: .35),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(
                  audio.playing ? 20 : size / 2,
                ),
              ),
            ).copyWith(
              animationDuration: Duration(milliseconds: reduced ? 0 : 220),
            ),
        onPressed: _track == null || player.loading
            ? null
            : () async {
                try {
                  await player.togglePlayback();
                } catch (_) {
                  if (mounted) {
                    showAuralisNotice(context, 'Could not change playback.');
                  }
                }
              },
        icon: AnimatedSwitcher(
          duration: Duration(milliseconds: reduced ? 0 : 180),
          transitionBuilder: (child, animation) => ScaleTransition(
            scale: animation,
            child: FadeTransition(opacity: animation, child: child),
          ),
          child: player.loading || audio.buffering
              ? const SizedBox(
                  key: ValueKey('lyrics-buffering'),
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(
                  audio.playing
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  key: ValueKey(audio.playing),
                  size: 28,
                ),
        ),
      ),
    );
  }

  Widget _seekBar(bool reduced) => ListenableBuilder(
    listenable: widget.player,
    builder: (_, _) => _buildSeekBar(reduced),
  );

  Widget _buildSeekBar(bool reduced) {
    final player = widget.player, audio = player.audio;
    final duration = audio.duration.inMilliseconds;
    final timeWidth = MediaQuery.textScalerOf(context)
        .scale(40)
        .clamp(40.0, 80.0);
    final progress = duration <= 0
        ? 0.0
        : (audio.position.inMilliseconds / duration).clamp(0.0, 1.0);
    return Row(
      children: [
        SizedBox(
          width: timeWidth,
          child: Text(
            clockText(audio.position),
            maxLines: 1,
            style: TextStyle(fontSize: 10, color: _colors.onSurfaceVariant),
          ),
        ),
        Expanded(
          child: DecoratedBox(
            key: const ValueKey('lyrics-seek-pill'),
            decoration: BoxDecoration(
              color: _colors.onSurface.withValues(alpha: .06),
              borderRadius: BorderRadius.circular(40),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: WaveSeekBar(
                value: progress,
                playing: audio.playing && !audio.buffering && _track != null,
                reducedMotion: reduced,
                format: (value) => clockText(
                  Duration(milliseconds: (value * duration).round()),
                ),
                onChanged: duration <= 0
                    ? null
                    : (value) async {
                        try {
                          await player.seek(
                            Duration(milliseconds: (value * duration).round()),
                          );
                        } catch (_) {
                          if (mounted) {
                            showAuralisNotice(
                              context,
                              'Could not seek to this position.',
                            );
                          }
                        }
                      },
              ),
            ),
          ),
        ),
        SizedBox(
          width: timeWidth,
          child: Text(
            clockText(audio.duration),
            maxLines: 1,
            textAlign: TextAlign.right,
            style: TextStyle(fontSize: 10, color: _colors.onSurfaceVariant),
          ),
        ),
      ],
    );
  }

  Widget _transportDock({required bool reduced, required bool wide}) {
    final player = widget.player;
    final canPlay = _track != null && !player.restoringData;
    final showModes = _lyrics != null && !_lyrics!.instrumental;
    final scale = MediaQuery.textScalerOf(context);
    final stackModes =
        showModes &&
        (wide
            ? scale.scale(14) > 23
            : MediaQuery.sizeOf(context).width < 205 + scale.scale(106));
    final controls = Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (wide)
          IconButton(
            tooltip: 'Shuffle',
            isSelected: player.shuffleEnabled,
            selectedIcon: Icon(Icons.shuffle_rounded, color: _colors.primary),
            icon: const Icon(Icons.shuffle_rounded),
            onPressed: canPlay ? player.shuffle : null,
          ),
        IconButton(
          tooltip: 'Previous track',
          onPressed: canPlay ? player.previous : null,
          icon: const Icon(Icons.skip_previous_rounded),
        ),
        _playButton(reduced),
        IconButton(
          tooltip: 'Next track',
          onPressed: canPlay ? player.next : null,
          icon: const Icon(Icons.skip_next_rounded),
        ),
        if (wide)
          IconButton(
            tooltip: 'Repeat',
            isSelected: player.repeat,
            selectedIcon: Icon(
              player.repeatMode == PlaybackRepeat.one
                  ? Icons.repeat_one_rounded
                  : Icons.repeat_rounded,
              color: _colors.primary,
            ),
            icon: const Icon(Icons.repeat_rounded),
            onPressed: canPlay ? player.toggleRepeat : null,
          ),
      ],
    );
    final modes = showModes
        ? Row(children: [_mode(true), _mode(false)])
        : const SizedBox.shrink();
    final dock = Material(
      key: const ValueKey('lyrics-transport'),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: BorderSide(color: _colors.outlineVariant.withValues(alpha: .4)),
      ),
      elevation: 6,
      shadowColor: _colors.shadow.withValues(alpha: .4),
      clipBehavior: Clip.antiAlias,
      color: Color.alphaBlend(
        Colors.black.withValues(alpha: .40),
        _colors.surfaceContainerLowest,
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(wide ? 22 : 12, 4, wide ? 22 : 12, 4),
        child: wide && !stackModes
            ? Row(
                children: [
                  if (showModes) const Spacer(),
                  Expanded(
                    flex: 3,
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 540),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [controls, _seekBar(reduced)],
                        ),
                      ),
                    ),
                  ),
                  if (showModes)
                    Expanded(
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 190),
                          child: modes,
                        ),
                      ),
                    ),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (stackModes) ...[
                    controls,
                    Align(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 360),
                        child: modes,
                      ),
                    ),
                  ] else
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        controls,
                        if (showModes) ...[
                          const SizedBox(width: 4),
                          Flexible(child: modes),
                        ],
                      ],
                    ),
                  _seekBar(reduced),
                ],
              ),
      ),
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(wide ? 24 : 10, 6, wide ? 24 : 10, 8),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: dock,
        ),
      ),
    );
  }

  Widget _layout({required bool reduced, required bool wide}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (!_expandedVisualizer) _header(wide: wide),
      Expanded(
        key: const ValueKey('lyrics-panel-area'),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (wide && !_expandedVisualizer)
              Expanded(
                key: const ValueKey('lyrics-artwork-pane'),
                child: _artworkPane(),
              ),
            Expanded(
              key: const ValueKey('lyrics-content-pane'),
              child: Padding(
                padding: wide
                    ? const EdgeInsets.fromLTRB(14, 0, 28, 12)
                    : const EdgeInsets.symmetric(horizontal: 4),
                child: _contentPane(wide: wide),
              ),
            ),
          ],
        ),
      ),
      _transportDock(reduced: reduced, wide: wide),
    ],
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.player.viewChanges,
    builder: (context, _) => _buildPlayer(context),
  );

  Widget _buildPlayer(BuildContext context) {
    final reduced =
        widget.player.settings.reducedMotion ||
        MediaQuery.disableAnimationsOf(context);
    return Material(
      key: const ValueKey('lyrics-immersive'),
      color: widget.backgroundColor ?? _colors.surface,
      child: LayoutBuilder(
        builder: (context, box) {
          // A dialog owns keyboard avoidance. Keep the covered player at its
          // original height instead of squeezing its header and transport.
          // Scaffold removes consumed insets from its body's MediaQuery.
          final view = View.of(context);
          final keyboard = view.viewInsets.bottom / view.devicePixelRatio;
          final height =
              keyboard > 0 && !(ModalRoute.isCurrentOf(context) ?? true)
              ? math.min(
                  MediaQuery.sizeOf(context).height,
                  box.maxHeight + keyboard,
                )
              : box.maxHeight;
          final wide = box.maxWidth >= 760 && height >= 520;
          return ClipRect(
            child: OverflowBox(
              alignment: Alignment.topCenter,
              minHeight: height,
              maxHeight: height,
              child: _layout(reduced: reduced, wide: wide),
            ),
          );
        },
      ),
    );
  }
}

class _SyncedLyrics extends StatefulWidget {
  const _SyncedLyrics({
    super.key,
    required this.lyrics,
    required this.player,
    required this.wide,
  });
  final Lyrics lyrics;
  final PlayerController player;
  final bool wide;
  @override
  State<_SyncedLyrics> createState() => _SyncedLyricsState();
}

class _SyncedLyricsState extends State<_SyncedLyrics>
    with SingleTickerProviderStateMixin {
  ColorScheme get _colors => Theme.of(context).colorScheme;
  late final _lineMotion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 480),
    value: 1,
  );
  final _scroll = ScrollController();
  bool _follow = true;
  int? _lastActive;
  int _active = -1;
  Duration? _position;
  bool _waiting = true, _playing = false;
  bool _visible = false;
  double? _width, _height;
  TextScaler? _scaler;
  TextStyle? _style;
  TextDirection? _direction;
  final _heights = <double>[], _offsets = <double>[];

  Widget _lyricText(LyricLine line, bool current) {
    if (!current || line.segments.isEmpty) {
      return Text(line.text.isEmpty ? '♪' : line.text, textAlign: TextAlign.center);
    }
    return _WordLyricsText(line: line, player: widget.player);
  }

  @override
  void initState() {
    super.initState();
    widget.player.addListener(_playbackChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled;
    if (_visible) _playbackChanged();
  }

  @override
  void didUpdateWidget(covariant _SyncedLyrics oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.player != widget.player) {
      oldWidget.player.removeListener(_playbackChanged);
      widget.player.addListener(_playbackChanged);
    }
    if (oldWidget.player != widget.player ||
        oldWidget.lyrics != widget.lyrics) {
      _position = null;
      _width = null;
      _active = -2;
      _playbackChanged();
    }
  }

  void _playbackChanged() {
    if (!_visible) return;
    final audio = widget.player.audio;
    final playing = audio.playing && !audio.buffering;
    final playingChanged = playing != _playing;
    _playing = playing;
    if (_position != audio.position) {
      _position = audio.position;
      final active = widget.lyrics.activeAt(audio.position);
      if (active != _active) {
        setState(() {
          _active = active;
          _waiting =
              active < 0 || widget.lyrics.lines[active].text.trim().isEmpty;
        });
        return;
      }
    }
    if (_waiting && playingChanged) setState(() {});
  }

  @override
  void dispose() {
    widget.player.removeListener(_playbackChanged);
    _lineMotion.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final active = _active, waiting = _waiting;
      final scaler = MediaQuery.textScalerOf(context);
      final reduced =
          widget.player.settings.reducedMotion ||
          MediaQuery.disableAnimationsOf(context);
      if (reduced && _lineMotion.isAnimating) _lineMotion.stop();
      final direction = Directionality.of(context);
      final linePadding = widget.wide ? 10.0 : 8.0;
      final style = TextStyle(
        fontSize: widget.wide ? 25 : 21,
        height: 1.35,
        fontWeight: FontWeight.w700,
        fontFamily: Theme.of(context).textTheme.bodyLarge?.fontFamily,
      );
      final wrapsChanged =
          _width != box.maxWidth ||
          _scaler != scaler ||
          _style != style ||
          _direction != direction;
      final viewportChanged = _height != box.maxHeight;
      _height = box.maxHeight;
      if (wrapsChanged) {
        _width = box.maxWidth;
        _scaler = scaler;
        _style = style;
        _direction = direction;
        _heights.clear();
        _offsets.clear();
        final measured = <String, double>{};
        final painter = TextPainter(
          textDirection: direction,
          textScaler: scaler,
        );
        final maxWidth = math.max(1.0, box.maxWidth - 48);
        try {
          var offset = 0.0;
          for (final line in widget.lyrics.lines) {
            final text = line.text.isEmpty ? '♪' : line.text;
            final height = measured.putIfAbsent(text, () {
              painter
                ..text = TextSpan(text: text, style: style)
                ..layout(maxWidth: maxWidth);
              return math.max(48.0, painter.height + 2 * linePadding);
            });
            _offsets.add(offset);
            _heights.add(height);
            offset += height;
          }
        } finally {
          painter.dispose();
        }
      }
      if (_follow &&
          (_lastActive != active || wrapsChanged || viewportChanged)) {
        final advancing = _lastActive != null && _lastActive != active;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted ||
              !_follow ||
              !_scroll.hasClients ||
              _lastActive != active) {
            return;
          }
          final target =
              (active < 0 ? 0.0 : _offsets[active] + _heights[active] / 2)
                  .clamp(0.0, _scroll.position.maxScrollExtent);
          if (reduced || !advancing) {
            _lineMotion.stop();
            _lineMotion.value = 1;
            _scroll.jumpTo(target);
          } else {
            if ((target - _scroll.offset).abs() > .5) {
              _lineMotion.forward(from: 0);
            }
            unawaited(
              _scroll.animateTo(
                target,
                duration: const Duration(milliseconds: 480),
                curve: Curves.easeOutCubic,
              ),
            );
          }
        });
      }
      _lastActive = active;
      return Stack(
        children: [
          NotificationListener<UserScrollNotification>(
            onNotification: (notification) {
              if (notification.direction != ScrollDirection.idle && _follow) {
                setState(() {
                  _follow = false;
                  _lineMotion.stop();
                  _lineMotion.value = 1;
                });
              }
              return false;
            },
            // Reuse the lazy viewport during blur ticks; never filter the toolbar.
            child: ClipRect(
              child: AnimatedBuilder(
                animation: _lineMotion,
                builder: (context, child) {
                  final moving = !reduced && _follow && _lineMotion.isAnimating;
                  final blur = moving
                      ? math.sin(math.pi * _lineMotion.value) * 3.5
                      : 0.0;
                  return ImageFiltered(
                    key: const ValueKey('lyrics-motion-blur'),
                    enabled: moving,
                    imageFilter: ui.ImageFilter.blur(
                      sigmaX: blur * .12,
                      sigmaY: blur,
                    ),
                    child: child,
                  );
                },
                child: RepaintBoundary(
                  child: ShaderMask(
                    shaderCallback: (bounds) => const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Colors.white,
                        Colors.white,
                        Colors.transparent,
                      ],
                      stops: [0, .12, .86, 1],
                    ).createShader(bounds),
                    blendMode: BlendMode.dstIn,
                    child: ListView.builder(
                      key: const ValueKey('synced-lyrics'),
                      controller: _scroll,
                      scrollCacheExtent: const ScrollCacheExtent.pixels(800),
                      padding: EdgeInsets.symmetric(
                        vertical: box.maxHeight * .5,
                      ),
                      itemCount: widget.lyrics.lines.length,
                      itemExtentBuilder: (index, _) => _heights[index],
                      itemBuilder: (context, index) {
                        final line = widget.lyrics.lines[index];
                        final current = !waiting && active == index;
                        final distance = (index - active).abs();
                        return Semantics(
                          selected: current,
                          button: true,
                          label: 'Seek to ${clockText(line.time)}',
                          child: InkWell(
                            key: ValueKey('lyric-$index'),
                            onTap: () async {
                              try {
                                final duration = widget.player.audio.duration;
                                final target =
                                    duration > Duration.zero &&
                                        line.time > duration
                                    ? duration
                                    : line.time;
                                await widget.player.seek(target);
                                if (mounted) {
                                  setState(() {
                                    _follow = true;
                                    _lastActive = null;
                                  });
                                }
                              } catch (_) {
                                if (context.mounted) {
                                  showAuralisNotice(
                                    context,
                                    'Could not seek to this lyric.',
                                  );
                                }
                              }
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                              ),
                              child: ImageFiltered(
                                key: ValueKey('lyric-focus-$index'),
                                enabled: !current && _follow,
                                imageFilter: ui.ImageFilter.blur(
                                  sigmaX: waiting ? 5 : .9,
                                  sigmaY: waiting ? 5 : .9,
                                ),
                                child: AnimatedDefaultTextStyle(
                                  duration: Duration(
                                    milliseconds: reduced ? 0 : 240,
                                  ),
                                  curve: Curves.easeOutCubic,
                                  style: style.copyWith(
                                    color: current
                                        ? _colors.onSurface
                                        : _colors.onSurface.withValues(
                                            alpha: waiting && _follow
                                                ? .22
                                                : !_follow
                                                ? .80
                                                : (distance <= 1 ? .54 : .30),
                                          ),
                                  ),
                                  child: Center(child: _lyricText(line, current)),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (waiting && _follow)
            Positioned.fill(
              child: LyricsWaitingIndicator(
                key: const ValueKey('lyrics-waiting'),
                label: active < 0 ? 'Waiting for lyrics' : 'Instrumental break',
                playing: _playing,
                reducedMotion: reduced,
              ),
            ),
          if (!_follow)
            Positioned(
              bottom: 6,
              right: 12,
              child: FilledButton.tonalIcon(
                onPressed: () => setState(() {
                  _follow = true;
                  _lastActive = null;
                }),
                icon: const Icon(Icons.my_location_rounded, size: 16),
                label: const Text('Follow song'),
              ),
            ),
        ],
      );
    },
  );
}
