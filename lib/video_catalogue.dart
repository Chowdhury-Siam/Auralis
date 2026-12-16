import 'dart:async';
import 'dart:convert';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'channel_metadata.dart';
import 'library_content.dart';
import 'models.dart';
import 'native/core.dart';
import 'native/video_publication.dart';
import 'storage.dart' show AppSettings;
import 'video_playback_data.dart';
import 'video_anime.dart' show animeCatalogueAliases, animeCatalogueParts;
import 'video_channel_editions.dart' show animeEditionSeasonNumbers;
import 'video_episode_title.dart';

part 'video_catalogue_engine.dart';
part 'video_catalogue_cache.dart';

enum VideoChannelMode {
  automatic('Automatic'),
  singleSeries('Single Series'),
  mixedMedia('Mixed Media');

  const VideoChannelMode(this.label);
  final String label;
}

enum CatalogueType {
  anime('Anime'),
  series('TV series'),
  film('Films'),
  documentary('Documentaries'),
  other('Other');

  const CatalogueType(this.label);
  final String label;

  static CatalogueType fromTitle(ChannelTitle title, CatalogueType fallback) {
    if (title.provider == 'AniList') return anime;
    if (title.genres.any((genre) => genre.toLowerCase() == 'documentary')) {
      return documentary;
    }
    return switch (title.format) {
      'TV series' => series,
      'Film' => film,
      _ => fallback,
    };
  }
}

const uncategorizedVideos = 'uncategorized';

final _catalogueId = RegExp(
  r'^(?:auto-[a-f0-9]{64}|custom-[a-f0-9]{32}|uncategorized)$',
);
final _attachedAnimeEdition = RegExp(
  r'^(.+?)(?:\s*[:：–—]\s*|\s+-\s+|\s+)(the (?:movie|motion picture)\b|ex season\b|(?:ova|oad|specials?|recap)\b)',
  caseSensitive: false,
);
final _numberedFilm = RegExp(
  r'^(.+?)(?:\s*[:：–—]\s*|\s+-\s+|\s+)((?:the )?(?:movie|film)\s+(\d{1,3})(?=$|[\s:：~–—-]).*)$',
  caseSensitive: false,
);
final _editionWords = RegExp(
  r'\b(?:(?:the )?motion picture|(?:the )?movie|film|(?:tv )?special(?: episode)?|ova|oad|ona)\b',
);
final _editionSpaces = RegExp(r'\s+');
final _languageRelease = RegExp(
  r'\b(?:french|german|spanish|portuguese|italian|arabic|russian|korean|chinese|mandarin|cantonese|hindi|bangla|bengali|tamil|telugu|thai|vietnamese|indonesian|turkish)\s+'
  r'(?:audio|dub(?:bed|s)?|sub(?:s|bed|titles?)?)\b',
);

/// A lookup alias leaves the original automatic key available to saved edits.
String? catalogueReleaseAlias(String title) =>
    _releaseAlias(cleanChannelTitle(title));

String? _releaseAlias(String normalized) {
  if (!_languageRelease.hasMatch(normalized)) return null;
  final name = normalized
      .replaceAll(_languageRelease, ' ')
      .replaceAll(_editionSpaces, ' ')
      .trim();
  return name.isEmpty ? null : name;
}

String _editionName(String normalized) => normalized
    .replaceAll(_editionWords, ' ')
    .replaceAll(_editionSpaces, ' ')
    .trim();
final _filmCredit = RegExp(r'\s*(?:~\s*|[-–—]\s+)?@\w.*$');

/// Small, independent records use the existing portable merge protocol.
/// Every assignment is keyed by the original Telegram message.
class VideoCatalogueEdits {
  VideoCatalogueEdits(this.content, this.channel);

  final PortableContent content;
  final int channel;
  final _readRecords =
      <(String, String), ({String key, String? revision, Object? value})>{};
  final _stagedKinds = <String>{};

  VideoChannelMode get mode => VideoChannelMode.values.firstWhere(
    (mode) => mode.name == _read('mode', '$channel'),
    orElse: () => VideoChannelMode.automatic,
  );

  MetadataSources get metadataSources => MetadataSources.values.firstWhere(
    (sources) => sources.name == _read('sources', '$channel'),
    orElse: () => MetadataSources.all,
  );

  int? seasonPin(String id) {
    final value = _read('seasonPin', id);
    if (value case [final String media, final int season]
        when media == id && season >= 1 && season <= 999) {
      return season;
    }
    return null;
  }

  String? assignment(String id) {
    final value = _read('video', id);
    return value is String && _catalogueId.hasMatch(value) ? value : null;
  }

  String? redirect(String id) {
    final value = _read('merge', '$channel:$id');
    return value is String && _catalogueId.hasMatch(value) ? value : null;
  }

  String? label(String id) {
    final value = _read('name', '$channel:$id');
    return value is String && value.isNotEmpty ? value : null;
  }

  ChannelTitle? title(String id) {
    final value = _read('title', '$channel:$id');
    try {
      return value is Map<String, dynamic>
          ? ChannelTitle.fromJson(value)
          : null;
    } on TypeError {
      return null;
    }
  }

  void setMode(VideoChannelMode mode) => _stage('mode', '$channel', mode.name);
  void setMetadataSources(MetadataSources sources) =>
      _stage('sources', '$channel', sources.name);
  void assign(String video, String? group) => _stage('video', video, group);
  void rename(String id, String label) => _stage('name', '$channel:$id', label);
  void merge(String from, String into) =>
      _stage('merge', '$channel:$from', into);
  void setTitle(String id, ChannelTitle? title) {
    if (title == null) {
      _stage('title', '$channel:$id', null);
      return;
    }
    // Reproducible catalogue descriptions can exceed a portable record.
    final data = title.toJson();
    final description = title.description.charactersWithin(1600);
    data['description'] = description;
    data['aliases'] = const <String>[];
    data['genres'] = title.genres
        .take(12)
        .map((s) => s.charactersWithin(48))
        .toList();
    for (final key in ['title', 'status', 'studio', 'nativeTitle', 'format']) {
      final value = data[key];
      if (value is String) data[key] = value.charactersWithin(160);
    }
    for (final key in ['cover', 'banner', 'url']) {
      final value = data[key];
      if (value is String && value.length > 650) data.remove(key);
    }
    if (utf8.encode(jsonEncode(data)).length > 6000) data['description'] = '';
    _stage('title', '$channel:$id', data);
  }

  static String newCollectionId() {
    final random = Random.secure();
    return 'custom-${List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
  }

  Set<String> takeChangedKinds() {
    final changed = {..._stagedKinds};
    _stagedKinds.clear();
    _readRecords.removeWhere((id, record) {
      if (record.revision == content.revision(record.key, complete: true)) {
        return false;
      }
      changed.add(id.$1);
      return true;
    });
    return changed;
  }

  bool changed() => takeChangedKinds().isNotEmpty;

  Object? _read(String kind, String id) {
    return _readRecords.putIfAbsent((kind, id), () {
      final key = _key(kind, id);
      final revision = content.revision(key, complete: true);
      final bytes = revision == null ? null : content.readSmall(key);
      Object? value;
      if (bytes != null) {
        try {
          value = jsonDecode(utf8.decode(bytes));
        } on FormatException {
          // Ignore damaged optional metadata.
        }
      }
      return (key: key, revision: revision, value: value);
    }).value;
  }

  void _stage(String kind, String id, Object? value) {
    final key = _key(kind, id);
    final previous = content.revision(key, complete: true);
    content.stageSmall(
      key,
      value == null ? null : utf8.encode(jsonEncode(value)),
    );
    if (previous == content.revision(key, complete: true)) return;
    _readRecords.remove((kind, id));
    _stagedKinds.add(kind);
    content.settings.catalogueEditsRevision++;
  }

  static String _key(String kind, String id) =>
      PortableContent.key(kind == 'seasonPin' ? 'videoSeasonPin' : 'video-catalogue-$kind', id);
}

extension on String {
  String charactersWithin(int limit) =>
      length > limit ? String.fromCharCodes(runes.take(limit)) : this;
}

final _numberedEpisode = RegExp(
  r'\b(?:s(?:eason)?\s*(\d{1,3})[\s.·–—-]*(?:e(?:p(?:isode)?)?|x)|(?:ep(?:isode)?|e)\.?)[\s.:：-]*(\d{1,4})\b',
  caseSensitive: false,
);
final _seasonXEpisode = RegExp(
  r'\b(\d{1,3})\s*x\s*(\d{1,4})\b',
  caseSensitive: false,
);
final _titleField = RegExp(
  r'^[^\p{L}\p{N}]*'
  r'(?:title|anime|series|show|movie|film|documentary)'
  r'\s*[:：]\s*(.+)$',
  caseSensitive: false,
  unicode: true,
);
final _seriesTag = RegExp(
  r'\b(?:anime|series|tv show)\b',
  caseSensitive: false,
);
final _docTag = RegExp(r'\bdocumentary\b', caseSensitive: false);
final _standaloneTag = RegExp(
  r'\b(?:movie|film|documentary)\b',
  caseSensitive: false,
);
final _editionTag = RegExp(
  r'\b(movie|film|ova|oad|ona|specials?|recap|trailer|bonus|director.s cut|extended(?: cut)?|theatrical cut|uncut)\b',
  caseSensitive: false,
);
final _editionSeparator = RegExp(r'(?:\s[-–—:]\s*|\[|\()$');
final _releaseYear = RegExp(r'\s*[\[(]?\b((?:18|19|20|21)\d{2})\b[\])]?$');
final _separator = RegExp(r'^[\s\[\]().:_–—-]+|[\s\[\]().:_–—-]+$');
final _generic = RegExp(
  r'^(?:(?:telegram\s+)?(?:video|clip|file|document|episode|part|season|untitled|vid|img|dsc|tg)[\s_-]*\d*|(?:s\d+e)?\d+|[0-9a-f]{15,})$',
  caseSensitive: false,
);
final _possibleListNumber = RegExp(
  r'(?:^|[^\p{L}\p{N}])[0-9]{1,3}[.)\s_:\-–—]',
  unicode: true,
);
final _uploader = RegExp(r'^\[[^\[\]\n]{2,32}\]\s*');
final _animeTag = RegExp(
  r'\b(?:anime|ova|oad|ona|subsplease|erai[- .]?raws|horriblesubs|toonshub)\b',
  caseSensitive: false,
);
final _specialNumber = RegExp(
  r'^(.+?)[\s(\[–—-]+(?:s(\d{1,3})[\s._-]*)?'
  r'(?:sp|ova|oad)[\s._-]*(\d{1,3})(?:v\d+)?(?=$|[\s)\]:：–—-])',
  caseSensitive: false,
);
final _joinedSeasonEpisode = RegExp(
  r'(?<=[\p{L})\]])s(\d{1,3})e(\d{1,4})(?:v\d+)?(?![\p{L}\p{N}]|\.\d)',
  caseSensitive: false,
  unicode: true,
);
final _bracketSeries = RegExp(r'^\[([^\[\]\n]{2,80})\][\s._:–—-]*$');
final _uploaderLabel = RegExp(
  r'^@|(?:raws|fansubs|encodes|releases|uploads)$',
  caseSensitive: false,
);
final _bareNumber = RegExp(
  r'\s+(\d{1,3})(?:v\d+)?(?=$|[\s:：–—-])',
  caseSensitive: false,
);
// AniList's official series hashtag is #BORUTO. Older cached results contain
// the full title and translations, without this short name.
const _aniListShortTitles = {'97938': 'Boruto'};

String _automaticKey(String identity) =>
    'auto-${sha256.convert(utf8.encode(identity))}';

class VideoCatalogueEntry {
  const VideoCatalogueEntry({
    required this.track,
    required this.name,
    required this.autoKey,
    required this.type,
    required this.strong,
    this.year,
    this.season,
    this.episode,
    this.part,
    this.edition,
  });

  final Track track;
  final String? name, edition;
  final String autoKey;
  final CatalogueType type;
  final bool strong;
  final int? year, season, episode, part;
  VideoCatalogueEntry _withTrack(Track video) => VideoCatalogueEntry(
    track: video,
    name: name,
    autoKey: autoKey,
    type: type,
    strong: strong,
    year: year,
    season: season,
    episode: episode,
    part: part,
    edition: edition,
  );
  static final _searchTexts = Expando<String>();
  String _searchable() =>
      '${track.originalFilename ?? track.title} ${name ?? ''} ${year ?? ''}'
          .toLowerCase();
  String get searchable => _searchTexts[this] ??= _searchable();

  String get displayTitle {
    final stem = stripVideoListNumber(cleanVideoReleaseTitle(track.title))
        .replaceAll(_editionSpaces, ' ')
        .trim();
    if (name != null && (stem.isEmpty || _generic.hasMatch(stem))) {
      return episode == null ? name! : 'Episode $episode';
    }
    return stem.isEmpty ? 'Video' : stem;
  }

  String get section {
    if (edition != null) return edition!;
    if (season != null) {
      return 'Season $season${part == null ? '' : ' · Part $part'}';
    }
    if (episode != null) return 'Episodes';
    return type == CatalogueType.film ? 'Films' : 'Videos';
  }

  RegExpMatch? get _numberedFilmMatch => edition != 'Films'
      ? null
      : _numberedFilm.firstMatch(name ?? '') ??
            _numberedFilm.firstMatch(
              formatVideoTitle(track.originalFilename ?? track.title),
            );

  ({String key, String label})? get numberedFilm {
    final match = _numberedFilmMatch;
    if (match == null) return null;
    final parent = cleanChannelTitle(match[1]!);
    final number = int.parse(match[3]!);
    return (
      key: 'numbered-film:$parent:$number',
      label: match[2]!.replaceFirst(_filmCredit, '').trimRight(),
    );
  }
}

VideoCatalogueEntry catalogueVideo(Track track) =>
    _catalogueVideo(track, ignoreListNumber: true);

VideoCatalogueEntry _catalogueVideo(
  Track track, {
  required bool ignoreListNumber,
  CaptionHint? captionHint,
}) {
  final raw = track.originalFilename ?? track.title;
  final caption = track.videoCaption ?? '';
  final lines = captionHint == null
      ? caption
            .charactersWithin(1200)
            .split('\n')
            .take(6)
            .map((line) => line.trim())
      : const <String>[];
  final namedCaption = lines
      .map(_titleField.firstMatch)
      .whereType<RegExpMatch>()
      .firstOrNull;
  final captionLabel = captionHint?.label ?? namedCaption?[0];
  final firstLine =
      captionHint?.first ?? lines.where((line) => line.isNotEmpty).firstOrNull;
  final cleaned = formatVideoTitle(raw, ignoreListNumber: ignoreListNumber);
  final fileEpisode =
      _numberedEpisode.firstMatch(cleaned) ??
      _seasonXEpisode.firstMatch(cleaned);
  final fileBare = parseAnimeEpisode(raw, ignoreListNumber: ignoreListNumber);
  final range = animeEpisodeRangeTitle(cleaned);
  final stem =
      range?.name ??
      (fileEpisode == null
          ? fileBare?.title.name ?? cleaned
          : cleaned.substring(0, fileEpisode.start));
  final unstamped = stem.replaceFirst(_uploader, '');
  final looseName =
      (ignoreListNumber ? stripVideoListNumber(unstamped) : unstamped)
          .replaceAll(_separator, '');
  final generic = looseName.isEmpty || _generic.hasMatch(looseName);
  final captionTitle =
      captionHint?.title ??
      namedCaption?[1] ??
      (generic &&
              firstLine != null &&
              !RegExp(
                r'^(?:https?://|[@#]|join\b|download\b|subscribe\b)',
                caseSensitive: false,
              ).hasMatch(firstLine)
          ? firstLine
          : null);
  final captionEpisode =
      _numberedEpisode.firstMatch(caption) ??
      _seasonXEpisode.firstMatch(caption);
  final marker = fileEpisode ?? captionEpisode;
  final multiple = range != null;
  final number = multiple
      ? null
      : int.tryParse(marker?[2] ?? '') ?? fileBare?.number;
  var name =
      (captionTitle != null
              ? formatVideoTitle(
                  captionTitle.replaceFirst(_uploader, ''),
                  ignoreListNumber: ignoreListNumber,
                )
              : looseName)
          .replaceAll(_separator, '');
  if (captionTitle != null) {
    final embedded =
        _numberedEpisode.firstMatch(name) ?? _seasonXEpisode.firstMatch(name);
    if (embedded != null) {
      name = name.substring(0, embedded.start).replaceAll(_separator, '');
    }
  }
  final parts = animeTitleParts(name);
  final season =
      int.tryParse(marker?[1] ?? '') ??
      range?.season ??
      fileBare?.title.season ??
      parts.season;
  name = parts.name;
  final yearMatch = _releaseYear.firstMatch(name);
  var year = int.tryParse(yearMatch?[1] ?? '');
  if (yearMatch != null && yearMatch.start > 0) {
    name = name.substring(0, yearMatch.start).replaceAll(_separator, '');
  }
  final tags = '$raw ${captionLabel ?? ''}';
  final format = _editionTag.firstMatch(cleaned)?.group(1)?.toLowerCase();
  final edition = switch (format) {
    'movie' || 'film' => 'Films',
    'ova' ||
    'oad' ||
    'ona' ||
    'special' ||
    'specials' ||
    'recap' ||
    'bonus' => 'Specials',
    'trailer' => 'Trailers',
    "director's cut" || 'directors cut' => 'Director’s cut',
    'extended' || 'extended cut' => 'Extended editions',
    'theatrical cut' => 'Theatrical editions',
    'uncut' => 'Uncut editions',
    _ => null,
  };
  // An explicit separator distinguishes a franchise edition from titles
  // such as "The Lego Movie", where the last word is part of the name.
  final namedEdition = _editionTag.firstMatch(name);
  final parent = namedEdition == null
      ? ''
      : name.substring(0, namedEdition.start);
  final attached = _editionSeparator.hasMatch(parent.trimRight());
  int? parentYear;
  if (attached) {
    name = parent.replaceAll(_separator, '');
    final match = _releaseYear.firstMatch(name);
    if (match != null && match.start > 0) {
      parentYear = int.tryParse(match[1]!);
      year = parentYear ?? year;
      name = name.substring(0, match.start).replaceAll(_separator, '');
    }
  }
  final isCut = switch (edition) {
    'Director’s cut' ||
    'Extended editions' ||
    'Theatrical editions' ||
    'Uncut editions' => true,
    _ => false,
  };
  final type = switch (tags) {
    _ when _docTag.hasMatch(tags) => CatalogueType.documentary,
    _ when _animeTag.hasMatch(tags) => CatalogueType.anime,
    _
        when number != null ||
            multiple ||
            season != null ||
            _seriesTag.hasMatch(captionLabel ?? '') =>
      CatalogueType.series,
    _
        when year != null ||
            _standaloneTag.hasMatch(captionLabel ?? '') ||
            edition == 'Films' =>
      CatalogueType.film,
    _ => CatalogueType.other,
  };
  final normalized = cleanChannelTitle(
    name,
    ignoreListNumber: ignoreListNumber,
  );
  final known =
      normalized.isNotEmpty &&
      !_generic.hasMatch(normalized) &&
      !name.contains('https://') &&
      !name.startsWith('@');
  final identity = [
    normalized,
    if ((!attached || parentYear != null || isCut) &&
        year != null &&
        season == null &&
        number == null &&
        type != CatalogueType.series &&
        type != CatalogueType.anime)
      '$year',
  ].join(':');
  return VideoCatalogueEntry(
    track: track,
    name: known ? name : null,
    autoKey: known ? _automaticKey(identity) : uncategorizedVideos,
    type: type,
    strong:
        known &&
        (number != null ||
            multiple ||
            season != null ||
            year != null ||
            captionLabel != null ||
            edition != null ||
            track.duration >= const Duration(minutes: 45)),
    season: season,
    episode: number,
    part: range?.cour ?? parts.cour,
    year: year,
    edition: edition,
  );
}

typedef _EpisodeCandidate = ({VideoCatalogueEntry entry, bool explicit});

typedef _PreparedCatalogueEntry = ({
  VideoCatalogueEntry entry,
  List<_EpisodeCandidate> candidates,
  String? previousKey,
  (String, String)? namedExtra,
});

class PreparedVideoCatalogueBatch {
  const PreparedVideoCatalogueBatch._(this._entries);

  final List<_PreparedCatalogueEntry> _entries;

  static Future<PreparedVideoCatalogueBatch> parse(
    List<Track> tracks, {
    bool useNative = true,
  }) => tracks.length < 16
      ? Future.value(_parse(tracks, useNative: useNative))
      : Isolate.run(
          () => _parse(tracks, useNative: useNative),
          debugName: 'Video catalogue parsing',
        );

  static PreparedVideoCatalogueBatch _parse(
    Iterable<Track> tracks, {
    bool useNative = true,
  }) => Timeline.timeSync('VideoCatalogue.parse', () {
    final rows = tracks.toList(growable: false);
    final native = !useNative || rows.length < 16
        ? null
        : NativeCore.instance?.identifyMedia([
            for (final track in rows)
              (track.originalFilename ?? track.title, track.videoCaption ?? ''),
          ]);
    return PreparedVideoCatalogueBatch._([
      for (final (slot, track) in rows.indexed)
        _prepare(track, hint: native?[slot]),
    ]);
  });

  static _PreparedCatalogueEntry _prepare(Track track, {MediaHint? hint}) {
    final native = hint?.episode;
    final entry = native == null
        ? _catalogueVideo(
            track,
            ignoreListNumber: true,
            captionHint: hint?.caption,
          )
        : _explicitRelease(track, native);
    final previous =
        native == null &&
            (_possibleListNumber.hasMatch(
                  track.originalFilename ?? track.title,
                ) ||
                _possibleListNumber.hasMatch(track.videoCaption ?? ''))
        ? _catalogueVideo(
            track,
            ignoreListNumber: false,
            captionHint: hint?.caption,
          ).autoKey
        : null;
    final film = entry._numberedFilmMatch;
    final extra = film ?? _attachedAnimeEdition.firstMatch(entry.name ?? '');
    return (
      entry: entry,
      candidates: _episodeCandidates(entry),
      previousKey: previous == entry.autoKey || previous == uncategorizedVideos
          ? null
          : previous,
      namedExtra: extra == null
          ? null
          : (
              _automaticKey(cleanChannelTitle(extra[1]!)),
              film != null || extra[2]!.toLowerCase().startsWith('the ')
                  ? 'Films'
                  : 'Specials',
            ),
    );
  }

  static VideoCatalogueEntry _explicitRelease(Track track, EpisodeHint hint) {
    final identity = cleanChannelTitle(hint.name);
    final known = identity.isNotEmpty && !_generic.hasMatch(identity);
    return VideoCatalogueEntry(
      track: track,
      name: known ? hint.name : null,
      autoKey: known ? _automaticKey(identity) : uncategorizedVideos,
      type: hint.anime
          ? CatalogueType.anime
          : hint.episode != null || hint.batch
          ? CatalogueType.series
          : hint.edition == 'Films'
          ? CatalogueType.film
          : CatalogueType.other,
      strong: known,
      edition: hint.edition,
      season: hint.season,
      episode: hint.episode,
    );
  }
}

List<_EpisodeCandidate> _episodeCandidates(VideoCatalogueEntry entry) {
  final name = entry.name;
  if (entry.year != null ||
      entry.type == CatalogueType.film ||
      entry.type == CatalogueType.documentary) {
    return const [];
  }
  _EpisodeCandidate? candidate(
    String prefix,
    String number, {
    int? season,
    bool special = false,
    bool explicit = false,
  }) {
    final parts = animeTitleParts(prefix.replaceAll(_separator, ''));
    final identity = cleanChannelTitle(parts.name);
    final episode = int.tryParse(number);
    if (episode == null ||
        episode == 0 ||
        identity.isEmpty ||
        _generic.hasMatch(identity)) {
      return null;
    }
    return (
      explicit: explicit,
      entry: VideoCatalogueEntry(
        track: entry.track,
        name: parts.name,
        autoKey: _automaticKey(identity),
        type: special ? CatalogueType.anime : CatalogueType.series,
        strong: true,
        season: season ?? parts.season,
        part: parts.cour,
        episode: episode,
        edition: special ? 'Specials' : null,
      ),
    );
  }

  if (name == null) {
    final episode = entry.episode;
    if (episode == null || entry.edition != null) return const [];
    final cleaned = formatVideoTitle(
      entry.track.originalFilename ?? entry.track.title,
    );
    final marker = _numberedEpisode.firstMatch(cleaned);
    if (marker == null) return const [];
    final bracket = _bracketSeries.firstMatch(
      cleaned.substring(0, marker.start),
    );
    return bracket == null || _uploaderLabel.hasMatch(bracket[1]!)
        ? const []
        : [?candidate(bracket[1]!, '$episode', season: entry.season)];
  }
  if (entry.episode != null || entry.season != null) return const [];
  if (_specialNumber.firstMatch(name) case final mark?) {
    return [
      ?candidate(
        mark[1]!,
        mark[3]!,
        season: int.tryParse(mark[2] ?? ''),
        special: true,
        explicit: true,
      ),
    ];
  }
  final editionMarker = entry.edition == null
      ? null
      : _editionTag.firstMatch(name);
  if (entry.edition != null &&
      (entry.edition != 'Specials' || editionMarker == null)) {
    return const [];
  }
  final joined = _joinedSeasonEpisode.allMatches(name).iterator;
  if (joined.moveNext()) {
    final marker = joined.current;
    if (!joined.moveNext()) {
      final season = int.tryParse(marker[1]!);
      if (season == null) return const [];
      return [
        ?candidate(
          name.substring(0, marker.start),
          marker[2]!,
          season: season,
          special: season == 0,
          explicit: true,
        ),
      ];
    }
    return const [];
  }
  // An unmarked number is only a candidate until a series with the exact
  // prefix is known or a local run confirms it. Try longer prefixes first.
  if (entry.track.duration >= const Duration(minutes: 45)) return const [];
  return [
    for (final mark in _bareNumber.allMatches(name).toList().reversed)
      if (editionMarker == null || mark.end < editionMarker.start)
        ?candidate(name.substring(0, mark.start), mark[1]!),
  ];
}

class VideoCatalogueGroup {
  const VideoCatalogueGroup(
    this.id,
    this.name,
    this.entries,
    this.type,
    this.year,
    this.pinned, {
    this.manualName,
    this.pinnedSourceId,
    String? sourceName,
    CatalogueType? sourceType,
    int? sourceYear,
  }) : sourceName = sourceName ?? name,
       sourceType = sourceType ?? type,
       sourceYear = sourceName == null ? year : sourceYear;

  final String id, name;
  final List<VideoCatalogueEntry> entries;
  final CatalogueType type;
  final int? year;
  final ChannelTitle? pinned;
  final String? manualName, pinnedSourceId;
  final String sourceName;
  final CatalogueType sourceType;
  final int? sourceYear;
  VideoCatalogueGroup _withEntries(List<VideoCatalogueEntry> entries) =>
      VideoCatalogueGroup(
        id,
        name,
        entries,
        type,
        year,
        pinned,
        manualName: manualName,
        pinnedSourceId: pinnedSourceId,
        sourceName: sourceName,
        sourceType: sourceType,
        sourceYear: sourceYear,
      );
  String get query =>
      sourceYear == null ? sourceName : '$sourceName $sourceYear';
  Track? get thumbnailTrack => entries
      .map((entry) => entry.track)
      .where((track) => track.coverFileId != null || track.coverPreview != null)
      .firstOrNull;
}

/// Local evidence needed by the provider matcher and preview scheduler.
class CatalogueMatchEvidence {
  const CatalogueMatchEvidence({
    required this.id,
    required this.sourceName,
    required this.sourceType,
    required this.sourceYear,
    required this.singleDuration,
    required this.hasEpisodes,
    required this.explicitlyFilm,
    required this.hasRegularMembers,
    required this.maxEpisode,
  });

  factory CatalogueMatchEvidence.fromGroup(VideoCatalogueGroup group) {
    var hasEpisodes = group.sourceType == CatalogueType.series;
    var explicitlyFilm = true;
    var hasRegularMembers = false;
    int? maxEpisode;
    for (final entry in group.entries) {
      hasEpisodes |= entry.episode != null || entry.season != null;
      explicitlyFilm &= entry.edition == 'Films';
      hasRegularMembers |= entry.edition == null;
      final episode = entry.episode ?? 1;
      if (maxEpisode == null || episode > maxEpisode) maxEpisode = episode;
    }
    return CatalogueMatchEvidence(
      id: group.id,
      sourceName: group.sourceName,
      sourceType: group.sourceType,
      sourceYear: group.sourceYear,
      singleDuration: group.entries.singleOrNull?.track.duration,
      hasEpisodes: hasEpisodes,
      explicitlyFilm: explicitlyFilm,
      hasRegularMembers: hasRegularMembers,
      maxEpisode: maxEpisode,
    );
  }

  final String id, sourceName;
  final CatalogueType sourceType;
  final int? sourceYear, maxEpisode;
  final Duration? singleDuration;
  final bool hasEpisodes, explicitlyFilm, hasRegularMembers;

  String get query =>
      sourceYear == null ? sourceName : '$sourceName $sourceYear';
}

/// Use the local release year and episode markers to distinguish catalogue
/// entries that share a title or synonym.
ChannelTitle? matchVideoCatalogueTitle(
  VideoCatalogueGroup group,
  Iterable<ChannelTitle> candidates, {
  bool moviesOnly = false,
  String? alternateName,
}) => matchVideoCatalogueEvidence(
  CatalogueMatchEvidence.fromGroup(group),
  candidates,
  moviesOnly: moviesOnly,
  alternateName: alternateName,
);

ChannelTitle? matchVideoCatalogueEvidence(
  CatalogueMatchEvidence group,
  Iterable<ChannelTitle> candidates, {
  bool moviesOnly = false,
  String? alternateName,
}) {
  final query = alternateName == null
      ? group.query
      : [
          alternateName,
          if (group.sourceYear != null) '${group.sourceYear}',
        ].join(' ');
  final hasEpisodes = group.hasEpisodes;
  final explicitlyFilm = group.explicitlyFilm;
  final eligible = candidates.where((title) {
    if ((moviesOnly || explicitlyFilm) && !title.isMovie) return false;
    if (hasEpisodes && !explicitlyFilm && title.isMovie) return false;
    if (group.sourceYear != null &&
        title.year != null &&
        title.year != group.sourceYear) {
      return false;
    }
    if (hasEpisodes &&
        title.provider == 'AniList' &&
        const {'OVA', 'OAD', 'SPECIAL', 'TV_SPECIAL'}.contains(title.format) &&
        group.hasRegularMembers) {
      // A short extra can also be numbered. Require its exact catalogue name
      // and reject an extra whose episode count conflicts with the files.
      final name = cleanChannelTitle(alternateName ?? group.sourceName);
      return animeCatalogueAliases(title)
              .map(cleanChannelTitle)
              .contains(name) &&
          title.episodes != null &&
          (group.maxEpisode == null || group.maxEpisode! <= title.episodes!);
    }
    return true;
  });
  final ranking = ChannelTitleMatcher.ranked(query, eligible);
  final yearMatches = group.sourceYear == null
      ? const <ChannelTitle>[]
      : ranking.where((title) => title.year == group.sourceYear).toList();
  final confident =
      ChannelTitleMatcher.confident(query, yearMatches) ??
      ChannelTitleMatcher.confident(query, ranking);
  if (confident != null || (!moviesOnly && !explicitlyFilm)) return confident;
  final edition = _editionName(
    cleanChannelTitle(alternateName ?? group.sourceName),
  );
  if (edition.isEmpty) return null;
  return ranking
      .where(
        (title) => animeCatalogueAliases(title)
            .any((alias) => _editionName(cleanChannelTitle(alias)) == edition),
      )
      .singleOrNull;
}

class VideoCatalogueIndex {
  VideoCatalogueIndex(this.edits);

  final VideoCatalogueEdits edits;
  final _entries = <String, VideoCatalogueEntry>{};
  final _prepared = <String, _PreparedCatalogueEntry>{};
  final _placed = <String, VideoCatalogueEntry>{};
  final _names = <String, VideoCatalogueEntry>{};
  final _normalizedNames = <String, String>{};
  final _members = <String, List<VideoCatalogueEntry>>{};
  final _groupIds = <String, String>{};
  final _groupViews = <String, VideoCatalogueGroup>{};
  final _workerEpisodeOrder = <String, List<VideoCatalogueEntry>>{};
  Map<String, ChannelTitle>? _workerFamilyByVideo;
  bool? _workerMixed;
  final _groupAliases = <String, Set<String>>{};
  final _previousKeys = <String, String>{};
  final _renumberedKeys = <String, String>{};
  final _numberedCandidates = <String, List<_EpisodeCandidate>>{};
  final _episodeRuns = <(String, int?), Set<int>>{};
  final _candidateSeriesKeys = <String>{};
  final _seriesKeys = <String>{};
  final _animeMatches = <String, ChannelTitle>{};
  final _animeRelations = <String, AnimeEditions>{};
  final _normalizedTitleNames = Expando<List<String>>();
  final _animeRouteKeys = Expando<({String preferred, List<String> aliases})>();
  final _rawKeys = <String>{};
  final _namedExtras = <String, (String, String)>{};
  final _extraParents = <String>{};
  Map<String, (String, ChannelTitle, int?)> _families = {};
  Map<String, ChannelTitle> _familyTitles = {};
  Map<String, String> _animeRoutes = {};
  Map<String, ChannelTitle> _recognizedTitles = {};
  bool? _automatic;
  int _revision = 0;
  int get revision => _revision;

  Iterable<VideoCatalogueEntry> get entries => _placed.values;
  VideoCatalogueEntry? entry(String id) => _placed[id];

  List<VideoCatalogueEntry> orderedEpisodes(VideoCatalogueGroup group) =>
      _workerEpisodeOrder[group.id] ??
      (group.entries.toList()..sort(compareCatalogueEpisodes));

  ChannelTitle? familyEdition(String id) {
    if (_workerFamilyByVideo case final families?) return families[id];
    final placed = _placed[id];
    if (placed == null) return null;
    final family = _families[placed.autoKey];
    return family != null &&
            _groupIds[id] == family.$1 &&
            edits.assignment(id) == null
        ? family.$2
        : null;
  }

  String? groupId(String video) => _groupIds[video];
  ChannelTitle? recognizedTitle(String group) =>
      _familyTitles[group] ?? _recognizedTitles[group];
  VideoChannelMode get mode => edits.mode;
  bool get mixed => switch (mode) {
    VideoChannelMode.automatic =>
      _workerMixed ?? (_automatic ??= _detectMixed()),
    VideoChannelMode.singleSeries => false,
    VideoChannelMode.mixedMedia => true,
  };

  void add(Track track) => addAll([track]);

  void addAll(Iterable<Track> tracks) => addPrepared(
    PreparedVideoCatalogueBatch._parse(
      tracks.where((track) => !_entries.containsKey(track.id)),
    ),
  );

  VideoCatalogueIndex reconcile(
    Iterable<Track> tracks,
    PreparedVideoCatalogueBatch changes,
  ) {
    final updated = {
      for (final item in changes._entries) item.entry.track.id: item,
    };
    final next = VideoCatalogueIndex(edits);
    next.addPrepared(
      PreparedVideoCatalogueBatch._([
        for (final track in tracks)
          updated[track.id] ??
              _prepared[track.id] ??
              PreparedVideoCatalogueBatch._prepare(track),
      ]),
    );
    next.acceptAnimeMatches(_animeMatches, relations: _animeRelations);
    return next;
  }

  void addPrepared(PreparedVideoCatalogueBatch batch) {
    final added = <VideoCatalogueEntry>[];
    var rebuild = false;
    var newSeries = false;
    var newKey = false;
    void rememberSeries(VideoCatalogueEntry entry) {
      final key = entry.autoKey;
      if (key == uncategorizedVideos ||
          !_regularEpisode(entry) ||
          !_seriesKeys.add(key)) {
        return;
      }
      newSeries = true;
      newKey = _rawKeys.add(key) || newKey;
      _rememberName(key, entry);
      rebuild =
          _candidateSeriesKeys.contains(key) ||
          _extraParents.contains(key) ||
          _namedExtras.containsKey(key) ||
          rebuild;
    }

    for (final parsed in batch._entries) {
      final entry = parsed.entry;
      final track = entry.track;
      if (_entries.containsKey(track.id)) continue;
      _entries[track.id] = entry;
      _prepared[track.id] = parsed;
      newKey = _rawKeys.add(entry.autoKey) || newKey;
      _rememberName(entry.autoKey, entry);
      added.add(entry);
      if (parsed.previousKey case final old?) {
        rebuild = _rememberPreviousKey(entry, old) || rebuild;
      }
      rememberSeries(entry);
      if (parsed.namedExtra case final extra?) {
        _extraParents.add(extra.$1);
        _namedExtras[entry.autoKey] = extra;
      }
      final candidates = parsed.candidates;
      if (candidates.isNotEmpty) {
        _numberedCandidates[track.id] = candidates;
        for (final candidate in candidates) {
          if (candidate.explicit || _confirmsEpisodeRun(candidate.entry)) {
            rememberSeries(candidate.entry);
            if (candidate.entry.edition != null) {
              newKey = _rawKeys.add(candidate.entry.autoKey) || newKey;
              _rememberName(candidate.entry.autoKey, candidate.entry);
            }
          }
          _candidateSeriesKeys.add(candidate.entry.autoKey);
        }
      }
    }
    if (added.isEmpty) return;
    _revision++;
    final routesChanged = newSeries && _refreshAnimeRoutes();
    final familyChanged = (newKey || newSeries) && _refreshFamilies();
    if (rebuild || routesChanged || familyChanged) {
      _rebuildGroups();
    } else {
      for (final entry in added) {
        _place(entry);
      }
    }
    _automatic = null;
  }

  bool _confirmsEpisodeRun(VideoCatalogueEntry entry) {
    final id = entry.autoKey;
    if (_seriesKeys.contains(id)) return false;
    final n = entry.episode!;
    final numbers = _episodeRuns.putIfAbsent((id, entry.season), () => {});
    // Distinct consecutive numbers distinguish a local run from a title
    // that happens to contain a number or from repeated copies of one file.
    return numbers.add(n) &&
        ((numbers.contains(n - 2) && numbers.contains(n - 1)) ||
            (numbers.contains(n - 1) && numbers.contains(n + 1)) ||
            (numbers.contains(n + 1) && numbers.contains(n + 2)));
  }

  bool _regularEpisode(VideoCatalogueEntry entry) =>
      entry.edition == null &&
      (entry.episode != null || entry.season != null) &&
      entry.type != CatalogueType.documentary &&
      entry.type != CatalogueType.film;

  VideoCatalogueEntry _classify(VideoCatalogueEntry entry) {
    final candidates = _numberedCandidates[entry.track.id];
    return candidates
            ?.where(
              (candidate) =>
                  candidate.explicit ||
                  _seriesKeys.contains(candidate.entry.autoKey) ||
                  _animeRoutes.containsKey(candidate.entry.autoKey),
            )
            .firstOrNull
            ?.entry ??
        entry;
  }

  /// Aliases and official franchise links join automatic collections only.
  void acceptAnimeMatches(
    Map<String, ChannelTitle> matches, {
    Map<String, AnimeEditions> relations = const {},
  }) {
    var matchesChanged = false;
    for (final update in matches.entries) {
      final title = update.value;
      if (title.provider != 'AniList' ||
          !_rawKeys.contains(update.key) ||
          !(_tv(title) || _extra(title)) ||
          _animeMatches[update.key]?.key == title.key) {
        continue;
      }
      _animeMatches[update.key] = title;
      matchesChanged = true;
    }
    var relationsChanged = false;
    for (final update in relations.entries) {
      if (identical(_animeRelations[update.key], update.value)) continue;
      _animeRelations[update.key] = update.value;
      relationsChanged = true;
    }
    if (!matchesChanged && !relationsChanged) return;
    _revision++;
    final aliases = matchesChanged && _refreshAnimeRoutes();
    if (_refreshFamilies() || aliases) _rebuildGroups();
  }

  static bool _tv(ChannelTitle title) =>
      const {'TV', 'TV_SHORT', 'ONA'}.contains(title.format);
  static bool _extra(ChannelTitle title) => const {
    'MOVIE',
    'OVA',
    'OAD',
    'SPECIAL',
    'TV_SPECIAL',
  }.contains(title.format);

  List<String> _titleNames(ChannelTitle title) =>
      _normalizedTitleNames[title] ??= animeCatalogueAliases(title)
          .map(cleanChannelTitle)
          .where((s) => s.isNotEmpty)
          .toList();

  String _normalizedName(String key) => _normalizedNames.putIfAbsent(
    key,
    () => cleanChannelTitle(_names[key]?.name ?? ''),
  );

  Map<String, AnimeEditions> get animeRelations =>
      Map.unmodifiable(_animeRelations);
  Iterable<ChannelTitle> get familyEditions =>
      _workerFamilyByVideo?.values ??
      _families.values.map((family) => family.$2);

  Map<String, ChannelTitle> get animeMatches => Map.unmodifiable(_animeMatches);

  void acceptAnimeRelations(Map<String, AnimeEditions> relations) =>
      acceptAnimeMatches(const {}, relations: relations);

  bool _refreshFamilies() {
    if (_animeMatches.isEmpty) return false;
    bool automatic(String id) => _automaticGroup(id);
    final titles = <String, ChannelTitle>{
      for (final relation in _animeRelations.values)
        for (final title in relation.related)
          if (title.provider == 'AniList') title.id: title,
      for (final title in _animeMatches.values) title.id: title,
    };
    final exact = <String, Set<String>>{};
    final editionNames = <String, Set<String>>{};
    for (final title in titles.values.where((t) => _tv(t) || _extra(t))) {
      for (final name in _titleNames(title)) {
        exact.putIfAbsent(name, () => {}).add(title.id);
        if (_extra(title) || title.format == 'ONA') {
          editionNames.putIfAbsent(_editionName(name), () => {}).add(title.id);
        }
      }
    }
    // Some releases use the English franchise name with a shortened subtitle
    // while AniList uses both English and romaji. Generate those aliases only
    // for editions with a confirmed relation to that franchise.
    for (final (id, relations) in _animeRelations.entries.map(
      (e) => (e.key, e.value),
    )) {
      final source = titles[id];
      if (source == null || !_tv(source)) continue;
      final names = _titleNames(source);
      final alternatives = {
        ...names,
        for (final alias in animeCatalogueAliases(source))
          if (alias.indexOf(':') case final colon when colon >= 5)
            cleanChannelTitle(alias.substring(0, colon)),
      }..remove('');
      for (final related in relations.related.where(
        (title) => _extra(title) || title.format == 'ONA',
      )) {
        for (final alias in _titleNames(related)) {
          final prefix = names
              .where((name) => alias.startsWith('$name '))
              .fold<String>(
                '',
                (longest, name) =>
                    name.length > longest.length ? name : longest,
              );
          if (prefix.isEmpty) continue;
          final subtitle = _editionName(alias.substring(prefix.length));
          if (subtitle.isEmpty) continue;
          for (final alternative in alternatives) {
            editionNames
                .putIfAbsent('$alternative $subtitle', () => {})
                .add(related.id);
          }
        }
      }
    }
    final matched = <String, ChannelTitle>{};
    for (final key in _rawKeys.where(automatic)) {
      if (_animeMatches[key] case final title?) {
        matched[key] = title;
      } else if (_names[key] case final entry?) {
        final local = _normalizedName(key);
        final mayBeEdition =
            entry.edition != null ||
            entry.track.duration >= const Duration(minutes: 45);
        final alias = _releaseAlias(local);
        final choices =
            exact[local] ??
            exact[alias] ??
            (mayBeEdition ? editionNames[_editionName(local)] : null);
        final eligible = choices
            ?.map((id) => titles[id]!)
            .where(
              (t) =>
                  (!_seriesKeys.contains(key) ||
                      !t.isMovie ||
                      entry.edition == 'Films') &&
                  (entry.edition != 'Films' || t.isMovie) &&
                  (entry.episode == null ||
                      t.episodes == null ||
                      entry.episode! <= t.episodes!) &&
                  (entry.year == null ||
                      t.year == null ||
                      entry.year == t.year),
            );
        if (eligible?.length == 1) matched[key] = eligible!.single;
      }
    }
    final sequenceEdges = <(String, String)>[];
    final before = <String, Set<String>>{};
    bool supported(ChannelTitle? title) =>
        title != null && (_tv(title) || _extra(title));

    void sequence(String a, String b) {
      if (a == b || !supported(titles[a]) || !supported(titles[b])) return;
      sequenceEdges.add((a, b));
      before.putIfAbsent(b, () => {}).add(a);
    }

    int byMainTitle(ChannelTitle a, ChannelTitle b) {
      int priority(ChannelTitle title) => _tv(title)
          ? (title.format == 'ONA' ? 1 : 0)
          : (title.isMovie ? 2 : 3);
      final format = priority(a).compareTo(priority(b));
      if (format != 0) return format;
      final year = (a.year ?? 9999).compareTo(b.year ?? 9999);
      return year == 0 ? a.id.compareTo(b.id) : year;
    }

    final parentLinks = <(String, String)>{};
    for (final item in _animeRelations.entries) {
      final source = titles[item.key];
      if (source == null || !supported(source)) continue;
      for (final id in item.value.prequels) {
        sequence(id, source.id);
      }
      for (final id in item.value.sequels) {
        sequence(source.id, id);
      }
      for (final other in item.value.related) {
        if (!supported(other) || source.id == other.id) continue;
        final types = item.value.relationTypes;
        if (types?[other.id] == 'PREQUEL') sequence(other.id, source.id);
        if (types?[other.id] == 'SEQUEL') sequence(source.id, other.id);
        final link = switch (types?[other.id]) {
          'PARENT' || 'CONTAINS' => (source.id, other.id),
          'SIDE_STORY' ||
          'SPIN_OFF' ||
          'SUMMARY' ||
          'COMPILATION' => (other.id, source.id),
          'ALTERNATIVE' =>
            byMainTitle(source, other) <= 0
                ? (other.id, source.id)
                : (source.id, other.id),
          null when types == null && _tv(source) && _extra(other) => (
            other.id,
            source.id,
          ),
          null when types == null && _extra(source) && _tv(other) => (
            source.id,
            other.id,
          ),
          _ => null,
        };
        if (link != null) parentLinks.add(link);
      }
    }
    // Different AniList IDs can still explicitly name their seasons. Require
    // one unambiguous base TV title, not just a fuzzy prefix or a shared word.
    final bases = <String, Set<String>>{};
    final editions = <(ChannelTitle, Set<String>)>[];
    for (final title in matched.values.where(_tv)) {
      final parts = animeCatalogueParts(title);
      if ((parts.season ?? 1) == 1 && parts.cour == null) {
        for (final name in _titleNames(title)) {
          bases.putIfAbsent(name, () => {}).add(title.id);
        }
      } else if ((parts.season ?? 1) > 1 || parts.cour != null) {
        editions.add((
          title,
          {
            for (final alias in animeCatalogueAliases(title))
              if (animeTitleParts(alias)
                  case (name: final name, season: final s, cour: final c)
                  when (s ?? 1) > 1 || c != null)
                cleanChannelTitle(name),
          },
        ));
      }
    }
    final linked = editions.isEmpty
        ? null
        : NativeCore.instance?.franchiseAliasParents({
            'bases': bases.map((key, ids) => MapEntry(key, ids.toList())),
            'years': titles.map((id, title) => MapEntry(id, title.year)),
            'editions': [
              for (final (title, aliases) in editions)
                [title.id, aliases.toList(), title.year],
            ],
          });
    for (final (index, (title, aliases)) in editions.indexed) {
      if (linked != null && linked.length == editions.length) {
        if (linked[index] case final first?) sequence(first, title.id);
      } else {
        final candidates = <String>{
          for (final alias in aliases) ...?bases[alias],
        }..remove(title.id);
        if (candidates.length == 1) {
          final first = titles[candidates.single]!;
          if (first.year == null ||
              title.year == null ||
              first.year! <= title.year!) {
            sequence(first.id, title.id);
          }
        }
      }
    }
    // A crossover or compilation that belongs to two disconnected franchises
    // cannot be used to connect them. Follow only a unique parent lineage.
    final ids = {
      ...titles.keys,
      ...matched.values.map((title) => title.id),
      for (final (child, primary) in parentLinks) ...[child, primary],
    }.toList();
    final slots = {for (final (slot, id) in ids.indexed) id: slot};
    final graph = NativeCore.instance?.franchise(
      nodes: ids.length,
      sequence: [for (final (a, b) in sequenceEdges) (slots[a]!, slots[b]!)],
      parents: [for (final (a, b) in parentLinks) (slots[a]!, slots[b]!)],
    );
    final String Function(String) root;
    if (graph != null) {
      root = (id) => ids[graph.roots[slots[id]!]];
    } else {
      final parent = <String, String>{};
      String fallbackRoot(String id) {
        var current = id;
        while (true) {
          final next = parent[current];
          if (next == null) break;
          current = next;
        }
        if (current != id) parent[id] = current;
        return current;
      }

      void join(String a, String b) {
        final x = fallbackRoot(a), y = fallbackRoot(b);
        if (x != y) parent[y] = x;
      }

      for (final (a, b) in sequenceEdges) {
        join(a, b);
      }
      final parents = <String, Set<String>>{};
      for (final (child, primary) in parentLinks) {
        final from = fallbackRoot(child), to = fallbackRoot(primary);
        if (from != to) parents.putIfAbsent(from, () => {}).add(to);
      }
      final children = <String, Set<String>>{};
      final unresolved = <String, int>{};
      for (final entry in parents.entries) {
        unresolved[entry.key] = entry.value.length;
        for (final primary in entry.value) {
          children.putIfAbsent(primary, () => {}).add(entry.key);
        }
      }
      final ready = children.keys
          .where((id) => !parents.containsKey(id))
          .toList();
      final lineages = <String, String?>{for (final id in ready) id: id};
      for (var offset = 0; offset < ready.length; offset++) {
        final id = ready[offset];
        for (final child in children[id] ?? const <String>{}) {
          final primary = lineages[id];
          if (!lineages.containsKey(child)) {
            lineages[child] = primary;
          } else if (lineages[child] != primary) {
            lineages[child] = null;
          }
          if (unresolved.update(child, (count) => count - 1) == 0) {
            ready.add(child);
          }
        }
      }
      for (final link in lineages.entries) {
        if (link.value case final primary? when unresolved[link.key] == 0) {
          join(primary, link.key);
        }
      }

      root = fallbackRoot;
    }

    final available = <String, List<MapEntry<String, ChannelTitle>>>{};
    for (final entry in matched.entries) {
      available.putIfAbsent(root(entry.value.id), () => []).add(entry);
    }
    final routes = <String, (String, ChannelTitle, int?)>{};
    final recognized = <String, ChannelTitle>{};
    final knownSeasons = animeEditionSeasonNumbers(titles, _animeRelations);
    final sideTitles = parentLinks.map((link) => link.$1).toSet();
    for (final matches in available.values) {
      if (matches.length < 2) continue;
      matches.sort((a, b) {
        final regular = (_tv(b.value) ? 1 : 0).compareTo(_tv(a.value) ? 1 : 0);
        if (regular != 0) return regular;
        final side = (sideTitles.contains(a.value.id) ? 1 : 0).compareTo(
          sideTitles.contains(b.value.id) ? 1 : 0,
        );
        if (side != 0) return side;
        final first = (before[a.value.id]?.isNotEmpty == true ? 1 : 0)
            .compareTo(before[b.value.id]?.isNotEmpty == true ? 1 : 0);
        if (first != 0) return first;
        final aSeason = knownSeasons[a.value.id];
        final bSeason = knownSeasons[b.value.id];
        final season = (aSeason ?? 1).compareTo(bSeason ?? 1);
        if (season != 0) return season;
        final title = byMainTitle(a.value, b.value);
        if (title != 0) return title;
        final preferred =
            (_normalizedName(a.key) == _titleNames(a.value).firstOrNull ? 0 : 1)
                .compareTo(
                  _normalizedName(b.key) == _titleNames(b.value).firstOrNull
                      ? 0
                      : 1,
                );
        if (preferred != 0) return preferred;
        return a.key.compareTo(b.key);
      });
      final anchor = matches.first;
      final target = _animeRoutes[anchor.key] ?? anchor.key;
      if (!automatic(target)) continue;
      recognized[target] = anchor.value;
      for (final match in matches) {
        final id = match.value.id;
        final season = _tv(match.value)
            ? knownSeasons[id] ??
                  (id == anchor.value.id && before[id] == null ? 1 : null)
            : null;
        routes[match.key] = (target, match.value, season);
      }
    }
    final changed =
        routes.length != _families.length ||
        routes.entries.any((e) => _families[e.key] != e.value);
    _families = routes;
    _familyTitles = recognized;
    return changed;
  }

  VideoCatalogueEntry _editionsEntry(
    VideoCatalogueEntry entry,
    ChannelTitle title,
    int? season, {
    required bool isMainEdition,
  }) => VideoCatalogueEntry(
    track: entry.track,
    name: entry.name,
    autoKey: entry.autoKey,
    type: CatalogueType.anime,
    strong: entry.strong,
    // Separate season uploads sometimes restart their own numbering at S01.
    // Keep explicit season numbers inside the main release's combined files.
    season: !isMainEdition && entry.season == 1 && season != null && season > 1
        ? season
        : entry.season ?? season,
    episode: entry.episode,
    part: entry.part ?? animeCatalogueParts(title).cour,
    year: entry.year ?? title.year,
    edition: switch (title.format) {
      _
          when entry.edition != null &&
              !const {'Films', 'Specials', 'ONAs'}.contains(entry.edition) =>
        entry.edition,
      'MOVIE' => 'Films',
      'ONA' => 'ONAs',
      'OVA' || 'OAD' || 'SPECIAL' || 'TV_SPECIAL' => 'Specials',
      _ => entry.edition,
    },
  );

  bool _refreshAnimeRoutes() {
    if (_animeMatches.isEmpty) return false;
    final destinations = <String, String>{};
    final titles = <String, ChannelTitle>{};
    final aliases = <String, Set<String>>{};
    for (final match in _animeMatches.entries) {
      final title = match.value;
      if (!_tv(title) ||
          !_seriesKeys.contains(match.key) ||
          !_automaticGroup(match.key)) {
        continue;
      }
      final keys = _animeRouteKeys[title] ??= (
        preferred: _automaticKey(cleanChannelTitle(title.title)),
        aliases: [
          ..._titleNames(title).map(_automaticKey),
          if (_aniListShortTitles[title.id] case final short?)
            _automaticKey(cleanChannelTitle(short)),
        ],
      );
      final preferred = keys.preferred;
      final preferredMatch = _animeMatches[preferred];
      final preferredYear = _names[preferred]?.year;
      final target = destinations.putIfAbsent(
        title.key,
        () =>
            _seriesKeys.contains(preferred) &&
                (preferredMatch == null || preferredMatch.key == title.key) &&
                (preferredYear == null ||
                    title.year == null ||
                    preferredYear == title.year) &&
                _automaticGroup(preferred)
            ? preferred
            : match.key,
      );
      titles[target] = title;
      for (final alias in keys.aliases) {
        aliases.putIfAbsent(alias, () => {}).add(title.key);
      }
      aliases.putIfAbsent(match.key, () => {}).add(title.key);
    }
    final routes = {
      for (final alias in aliases.entries)
        if (alias.value.length == 1 ||
            destinations.containsKey(_animeMatches[alias.key]?.key))
          alias.key:
              destinations[_animeMatches[alias.key]?.key] ??
              destinations[alias.value.single]!,
    };
    bool affectsEntries(String id, String? before, String? after) =>
        before != after &&
        (before != id || after != id) &&
        (_candidateSeriesKeys.contains(id) ||
            _extraParents.contains(id) ||
            (_seriesKeys.contains(id) &&
                (before != null && before != id ||
                    after != null && after != id)));
    final rebuild = {
      ..._animeRoutes.keys,
      ...routes.keys,
    }.any((id) => affectsEntries(id, _animeRoutes[id], routes[id]));
    _animeRoutes = routes;
    _recognizedTitles = titles;
    return rebuild;
  }

  // Keep existing manual edits addressable when numbering changes a key.
  bool _rememberPreviousKey(VideoCatalogueEntry entry, String old) {
    _previousKeys[entry.track.id] = old;
    _rememberName(old, entry);
    if (_renumberedKeys[old] == entry.autoKey) return false;
    _renumberedKeys[old] = entry.autoKey;
    _destinations.clear();
    return _members.containsKey(old);
  }

  void _rememberName(String key, VideoCatalogueEntry entry) {
    if (!_names.containsKey(key) ||
        (entry.episode != null && _names[key]?.episode == null)) {
      _names[key] = entry;
      _normalizedNames.remove(key);
    }
  }

  bool refreshEdits() {
    final changed = edits.takeChangedKinds();
    if (changed.isEmpty) return false;
    _revision++;
    if (changed.contains('video') || changed.contains('merge') || changed.contains('seasonPin')) {
      _refreshAnimeRoutes();
      _refreshFamilies();
      _rebuildGroups();
    } else {
      _groupViews.clear();
      _automatic = null;
    }
    return true;
  }

  final _destinations = <String, String>{};

  void _resolveDestinations() {
    final core = NativeCore.instance;
    if (core == null) return;
    final edges = <String, String>{};
    final seen = <String>{};
    final pending = [..._rawKeys, ..._renumberedKeys.keys];
    for (var offset = 0; offset < pending.length; offset++) {
      final id = pending[offset];
      if (!seen.add(id)) continue;
      final next = edits.redirect(id) ?? _renumberedKeys[id];
      if (next == null) continue;
      edges[id] = next;
      pending.add(next);
    }
    if (edges.length < 16) return;
    final ids = {...edges.keys, ...edges.values}.toList()..sort();
    final slots = {for (final (index, id) in ids.indexed) id: index};
    final routes = core.collectionDestinations([
      for (final id in ids) slots[edges[id]],
    ]);
    if (routes == null) return;
    _destinations.addEntries([
      for (final (slot, root) in routes.indexed) MapEntry(ids[slot], ids[root]),
    ]);
  }

  void _rebuildGroups() => Timeline.timeSync('VideoCatalogue.rebuild', () {
    _destinations.clear();
    _resolveDestinations();
    _members.clear();
    _groupIds.clear();
    _groupViews.clear();
    _groupAliases.clear();
    _placed.clear();
    for (final entry in _entries.values) {
      _place(entry);
    }
    _automatic = null;
  }, arguments: {'videos': _entries.length});

  bool _automaticGroup(String id) =>
      id.startsWith('auto-') && edits.redirect(id) == null;

  String destination(String id) {
    if (_destinations[id] case final result?) return result;
    final route = <String, int>{};
    var next = id;
    String result;
    while (true) {
      if (_destinations[next] case final target?) {
        result = target;
        break;
      }
      if (route[next] case final repeated?) {
        // Independently saved merges can form a cycle after sync.
        result = route.keys
            .skip(repeated)
            .reduce((a, b) => a.compareTo(b) <= 0 ? a : b);
        break;
      }
      route[next] = route.length;
      final edge = edits.redirect(next) ?? _renumberedKeys[next];
      if (edge == null) {
        result = next;
        break;
      }
      next = edge;
    }
    for (final step in route.keys) {
      _destinations[step] = result;
    }
    return result;
  }

  void _place(VideoCatalogueEntry original) {
    final entry = _classify(original);
    final previous = _previousKeys[entry.track.id];
    final assigned = edits.assignment(entry.track.id);
    final originalId = destination(previous ?? original.autoKey);
    final redirected =
        edits.redirect(previous ?? original.autoKey) != null ||
        (previous != null && edits.redirect(original.autoKey) != null);
    final automatic = assigned == null && !redirected;
    final base = assigned == null
        ? (automatic && entry.autoKey != original.autoKey
              ? destination(entry.autoKey)
              : originalId)
        : destination(assigned);
    final matchedGroup = _animeRoutes[base];
    final matchedYear = _recognizedTitles[matchedGroup]?.year;
    final compatibleYear =
        entry.year == null || matchedYear == null || entry.year == matchedYear;
    final family = automatic && base == entry.autoKey ? _families[base] : null;
    final named =
        automatic && base == entry.autoKey && !_seriesKeys.contains(base)
        ? _namedExtras[base]
        : null;
    final parentKey = named?.$1;
    final parentSeries = _animeRoutes[parentKey] ?? parentKey;
    final namedParent =
        parentKey != null &&
            parentSeries != null &&
            _seriesKeys.contains(parentSeries) &&
            _automaticGroup(parentKey) &&
            _automaticGroup(parentSeries)
        ? _families[parentSeries]?.$1 ?? parentSeries
        : null;
    final id =
        family?.$1 ??
        namedParent ??
        (assigned != null ? _families[base]?.$1 ?? matchedGroup : null) ??
        (automatic &&
                base == entry.autoKey &&
                compatibleYear &&
                (_regularEpisode(entry) || entry.edition == 'Specials')
            ? matchedGroup ?? base
            : base);
    _rememberName(entry.autoKey, entry);
    _groupIds[entry.track.id] = id;
    var placed = family != null
        ? _editionsEntry(
            entry,
            family.$2,
            family.$3,
            isMainEdition: _familyTitles[id]?.key == family.$2.key,
          )
        : namedParent == null
        ? entry
        : VideoCatalogueEntry(
            track: entry.track,
            name: entry.name,
            autoKey: entry.autoKey,
            type: CatalogueType.anime,
            strong: true,
            year: entry.year,
            episode: entry.episode,
            part: entry.part,
            edition: named!.$2,
          );
    if (edits.seasonPin(entry.track.id) case final int season) {
      placed = VideoCatalogueEntry(
        track: placed.track, name: placed.name, autoKey: placed.autoKey,
        type: placed.type, strong: placed.strong, year: placed.year,
        season: season, episode: placed.episode,
      );
    }
    _placed[entry.track.id] = placed;
    _members.putIfAbsent(id, () => []).add(placed);
    if (automatic) {
      for (final key in [previous, original.autoKey, entry.autoKey]) {
        if (key != null && key != id && _automaticGroup(key)) {
          _groupAliases.putIfAbsent(id, () => {}).add(key);
        }
      }
    }
    _groupViews.remove(id);
  }

  Iterable<VideoCatalogueGroup> get groups => _members.keys
      .where((id) => id != uncategorizedVideos)
      .map((id) => group(id)!);

  VideoCatalogueGroup? group(String id) {
    if (_workerMixed != null) return _groupViews[id];
    final members = _members[id];
    if (members == null || members.isEmpty) return null;
    return _groupViews.putIfAbsent(id, () {
      final seed = _names[id] ?? members.first;
      final aliases = _groupAliases[id]?.toList() ?? <String>[];
      aliases.sort();
      final label =
          edits.label(id) ?? aliases.map(edits.label).nonNulls.firstOrNull;
      String? pinnedSourceId;
      ChannelTitle? pinned;
      for (final key in [id, ...aliases]) {
        final saved = edits.title(key);
        if (!edits.metadataSources.allows(saved)) continue;
        pinned = saved;
        pinnedSourceId = key;
        break;
      }
      return VideoCatalogueGroup(
        id,
        id == uncategorizedVideos
            ? 'Uncategorized'
            : stripVideoListNumber(
                label ?? pinned?.title ?? seed.name ?? 'Collection',
              ),
        List.unmodifiable(members),
        pinned == null ? seed.type : CatalogueType.fromTitle(pinned, seed.type),
        pinned?.year ?? seed.year,
        pinned,
        manualName: label,
        pinnedSourceId: pinnedSourceId,
        sourceName: seed.name ?? 'Collection',
        sourceType: seed.type,
        sourceYear: seed.year,
      );
    });
  }

  bool _detectMixed() {
    final roots = <(String, int?)>[];
    for (final member in _members.entries) {
      if (member.key == uncategorizedVideos ||
          !member.value.any((entry) => entry.strong)) {
        continue;
      }
      final seed = _names[member.key] ?? member.value.first;
      final key = cleanChannelTitle(seed.name ?? '');
      if (key.isNotEmpty) {
        roots.add((key, seed.type == CatalogueType.film ? seed.year : null));
      }
    }
    roots.sort((a, b) => a.$1.length.compareTo(b.$1.length));
    if (roots.length < 2) return false;
    final first = roots.first;
    return roots.any(
      (root) => root.$1 == first.$1
          ? root.$2 != null && first.$2 != null && root.$2 != first.$2
          : !root.$1.startsWith('${first.$1} '),
    );
  }
}

int compareCatalogueEpisodes(
  VideoCatalogueEntry left,
  VideoCatalogueEntry right,
) {
  final bySeason = (left.season ?? 0).compareTo(right.season ?? 0);
  if (bySeason != 0) return bySeason;
  final byPart = (left.part ?? 0).compareTo(right.part ?? 0);
  if (byPart != 0) return byPart;
  final byEpisode = (left.episode ?? 0).compareTo(right.episode ?? 0);
  if (byEpisode != 0) return byEpisode;
  final byDate = left.track.date.compareTo(right.track.date);
  return byDate != 0 ? byDate : left.track.id.compareTo(right.track.id);
}
