import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'channel_metadata.dart';
import 'library_content.dart';
import 'models.dart';
import 'video_episode_title.dart';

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

const allCatalogueVideos = 'all';
const uncategorizedVideos = 'uncategorized';

final _catalogueId = RegExp(
  r'^(?:auto-[a-f0-9]{64}|custom-[a-f0-9]{32}|uncategorized)$',
);

/// Small, independent records use the existing portable merge protocol.
/// Every assignment is keyed by the original Telegram message.
class VideoCatalogueEdits {
  VideoCatalogueEdits(this.content, this.channel);

  final PortableContent content;
  final int channel;
  final _readRecords =
      <(String, String), ({String key, String? revision, Object? value})>{};

  VideoChannelMode get mode => VideoChannelMode.values.firstWhere(
    (mode) => mode.name == _read('mode', '$channel'),
    orElse: () => VideoChannelMode.automatic,
  );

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

  bool changed() {
    final before = _readRecords.length;
    _readRecords.removeWhere((_, record) {
      return record.revision != content.revision(record.key, complete: true);
    });
    return before != _readRecords.length;
  }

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
    content.stageSmall(
      _key(kind, id),
      value == null ? null : utf8.encode(jsonEncode(value)),
    );
  }

  static String _key(String kind, String id) =>
      PortableContent.key('video-catalogue-$kind', id);
}

extension on String {
  String charactersWithin(int limit) =>
      length > limit ? String.fromCharCodes(runes.take(limit)) : this;
}

final _numberedEpisode = RegExp(
  r'\b(?:s(?:eason)?\s*(\d{1,3})[\s.·–—-]*(?:e(?:p(?:isode)?)?|x)|(?:ep(?:isode)?|e)\.?)[\s.-]*(\d{1,4})\b',
  caseSensitive: false,
);
final _seasonXEpisode = RegExp(
  r'\b(\d{1,3})\s*x\s*(\d{1,4})\b',
  caseSensitive: false,
);
final _titleField = RegExp(
  r'^(?:title|anime|series|show|movie|film|documentary)\s*[:：]\s*(.+)$',
  caseSensitive: false,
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
final _uploader = RegExp(r'^\[[^\[\]\n]{2,32}\]\s*');
final _animeTag = RegExp(
  r'\b(?:anime|ova|oad|ona|subsplease|erai[- ]raws)\b',
  caseSensitive: false,
);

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
  String get searchable =>
      '${track.originalFilename ?? track.title} ${name ?? ''} ${year ?? ''}'
          .toLowerCase();

  String get displayTitle {
    final stem = videoFilenameStem(track.title);
    if (!_generic.hasMatch(stem) || name == null) return stem;
    return episode == null ? name! : 'Episode $episode';
  }

  String get section {
    if (edition != null) return edition!;
    if (season != null) {
      return 'Season $season${part == null ? '' : ' · Part $part'}';
    }
    if (episode != null) return 'Episodes';
    return type == CatalogueType.film ? 'Films' : 'Videos';
  }
}

VideoCatalogueEntry catalogueVideo(Track track) {
  final raw = track.originalFilename ?? track.title;
  final caption = track.videoCaption ?? '';
  final lines = caption
      .charactersWithin(1200)
      .split('\n')
      .take(6)
      .map((line) => line.trim());
  final namedCaption = lines
      .map(_titleField.firstMatch)
      .whereType<RegExpMatch>()
      .firstOrNull;
  final firstLine = lines.where((line) => line.isNotEmpty).firstOrNull;
  final cleaned = formatVideoTitle(raw);
  final fileEpisode =
      _numberedEpisode.firstMatch(cleaned) ??
      _seasonXEpisode.firstMatch(cleaned);
  final fileBare = parseAnimeEpisode(raw);
  final stem = fileEpisode == null
      ? fileBare?.title.name ?? cleaned
      : cleaned.substring(0, fileEpisode.start);
  final looseName = stem.replaceFirst(_uploader, '').replaceAll(_separator, '');
  final generic = looseName.isEmpty || _generic.hasMatch(looseName);
  final captionTitle =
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
  final multiple = animeEpisodeRangeTitle(cleaned) != null;
  final number = multiple
      ? null
      : int.tryParse(marker?[2] ?? '') ?? fileBare?.number;
  var name =
      (captionTitle != null
              ? formatVideoTitle(captionTitle.replaceFirst(_uploader, ''))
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
      int.tryParse(marker?[1] ?? '') ?? fileBare?.title.season ?? parts.season;
  name = parts.name;
  final yearMatch = _releaseYear.firstMatch(name);
  var year = int.tryParse(yearMatch?[1] ?? '');
  if (yearMatch != null && yearMatch.start > 0) {
    name = name.substring(0, yearMatch.start).replaceAll(_separator, '');
  }
  final tags = '$raw ${namedCaption?[0] ?? ''}';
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
            season != null ||
            _seriesTag.hasMatch(namedCaption?[0] ?? '') =>
      CatalogueType.series,
    _
        when year != null ||
            _standaloneTag.hasMatch(namedCaption?[0] ?? '') ||
            edition == 'Films' =>
      CatalogueType.film,
    _ => CatalogueType.other,
  };
  final normalized = cleanChannelTitle(name);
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
    autoKey: known
        ? 'auto-${sha256.convert(utf8.encode(identity))}'
        : uncategorizedVideos,
    type: type,
    strong:
        known &&
        (number != null ||
            multiple ||
            season != null ||
            year != null ||
            namedCaption != null ||
            edition != null ||
            track.duration >= const Duration(minutes: 45)),
    season: season,
    episode: number,
    part: parts.cour,
    year: year,
    edition: edition,
  );
}

class VideoCatalogueGroup {
  const VideoCatalogueGroup(
    this.id,
    this.name,
    this.entries,
    this.type,
    this.year,
    this.pinned,
  );

  final String id, name;
  final List<VideoCatalogueEntry> entries;
  final CatalogueType type;
  final int? year;
  final ChannelTitle? pinned;
  String get query => year == null ? name : '$name $year';
}

class VideoCatalogueIndex {
  VideoCatalogueIndex(this.edits);

  final VideoCatalogueEdits edits;
  final _entries = <String, VideoCatalogueEntry>{};
  final _names = <String, VideoCatalogueEntry>{};
  final _members = <String, List<VideoCatalogueEntry>>{};
  final _groupIds = <String, String>{};
  final _groupViews = <String, VideoCatalogueGroup>{};
  bool? _automatic;

  Iterable<VideoCatalogueEntry> get entries => _entries.values;
  VideoCatalogueEntry? entry(String id) => _entries[id];
  String? groupId(String video) => _groupIds[video];
  VideoChannelMode get mode => edits.mode;
  bool get mixed => switch (mode) {
    VideoChannelMode.automatic => _automatic ??= _detectMixed(),
    VideoChannelMode.singleSeries => false,
    VideoChannelMode.mixedMedia => true,
  };

  void add(Track track) {
    if (_entries.containsKey(track.id)) return;
    final entry = catalogueVideo(track);
    _entries[track.id] = entry;
    if (!_names.containsKey(entry.autoKey) ||
        (entry.episode != null && _names[entry.autoKey]?.episode == null)) {
      _names[entry.autoKey] = entry;
    }
    _place(entry);
    _automatic = null;
  }

  bool refreshEdits() {
    if (!edits.changed()) return false;
    _members.clear();
    _groupIds.clear();
    _groupViews.clear();
    for (final entry in _entries.values) {
      _place(entry);
    }
    _automatic = null;
    return true;
  }

  String destination(String id) {
    final route = <String>[];
    String? next = id;
    while (next != null) {
      final repeated = route.indexOf(next);
      if (repeated >= 0) {
        // Independently saved merges can form a cycle after sync.
        final cycle = route.sublist(repeated)..sort();
        return cycle.first;
      }
      route.add(next);
      next = edits.redirect(next);
    }
    return route.last;
  }

  void _place(VideoCatalogueEntry entry) {
    final id = destination(edits.assignment(entry.track.id) ?? entry.autoKey);
    _groupIds[entry.track.id] = id;
    _members.putIfAbsent(id, () => []).add(entry);
    _groupViews.remove(id);
  }

  Iterable<VideoCatalogueGroup> get groups => _members.keys
      .where((id) => id != uncategorizedVideos)
      .map((id) => group(id)!);

  VideoCatalogueGroup? group(String id) {
    final members = _members[id];
    if (members == null || members.isEmpty) return null;
    return _groupViews.putIfAbsent(id, () {
      final seed = _names[id] ?? members.first;
      final pinned = edits.title(id);
      return VideoCatalogueGroup(
        id,
        id == uncategorizedVideos
            ? 'Uncategorized'
            : edits.label(id) ?? pinned?.title ?? seed.name ?? 'Collection',
        List.unmodifiable(members),
        pinned == null ? seed.type : CatalogueType.fromTitle(pinned, seed.type),
        pinned?.year ?? seed.year,
        pinned,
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
      final key = cleanChannelTitle(edits.label(member.key) ?? seed.name ?? '');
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
