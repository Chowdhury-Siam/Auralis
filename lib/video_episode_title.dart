const videoExtensions = [
  'mp4',
  'mkv',
  'webm',
  'mov',
  'avi',
  'm4v',
  'mpg',
  'mpeg',
  'ts',
  'm2ts',
  'wmv',
  'flv',
  'ogv',
  '3gp',
];

final _extension = RegExp(
  r'\.(?:' + videoExtensions.join('|') + r')$',
  caseSensitive: false,
);
final _brackets = RegExp(
  r'\[([^\[\]]+)\]|\(([^()]+)\)|\{([^{}]+)\}|【([^【】]+)】|（([^（）]+)）|'
  r'〔([^〔〕]+)〕|⟦([^⟦⟧]+)⟧',
);
final _bracketGlyphs = RegExp(r'[\[\](){}【】（）〔〕⟦⟧]');
final _crc = RegExp(
  r'^(?:crc32[ :=-]+|(?=[0-9a-f]*[a-f]))[0-9a-f]{8}$',
  caseSensitive: false,
);
const _distinctGroup =
    r'(?:kayo[ ._-]?anime|ripcrabby[ ._-]?anime|tenrai[ ._-]?sensei|'
    r'erai[ ._-]?raws|subs[ ._-]?please|horriblesubs)';
const _namedGroup =
    '(?:$_distinctGroup|judas|ember|asw|commie|coalgirls|doki|nyaa|'
    'anime[ ._-]?time|anidl|toonshub|yameii|varyg|animerg|yify|yts|'
    'rarbg|eztv|sav10r)';
final _releaseGroup = RegExp(
  '^(?:db|sa|$_namedGroup|'
  r'[a-z0-9][a-z0-9.-]*[-. ](?:raws|encodes|releases|subs))$',
  caseSensitive: false,
);
final _bareGroup = RegExp(
  r'(?<![\p{L}\p{N}])' + _distinctGroup + r'(?![\p{L}\p{N}])',
  caseSensitive: false,
  unicode: true,
);
final _groupPrefix = RegExp(
  '^$_namedGroup(?:[._]+|\\s*[,|:·–—]\\s*|\\s*-\\s+)(?=\\p{L})',
  caseSensitive: false,
  unicode: true,
);
const _releaseSource =
    r'(?:bd(?:rip|remux|mv|r)|brrip|blu[ ._-]?ray|web[ ._-]?(?:dl|rip)|'
    r'hdtv|(?:tv|sat|dvd)[ ._-]?rip|remux)';
const _source = '(?:$_releaseSource|bd|dvd)';
const _resolution =
    r'(?:(?:144|240|360|480|540|576|720|900|1080|1440|2160|4320)[pi]|'
    r'[248]k|\d{3,4}x\d{3,4})';
const _codec =
    r'(?:[xh][ .-]?26[456]|hevc|av[1c]|vp[89]|xvid|divx|mpeg[ .-]?[24])';
const _trackLabel =
    r'(?:(?:dual|multi(?:ple)?|tri)[ ._-]*(?:audio|lang(?:uage)?s?|'
    r'sub(?:s|bed|titles?)?|dubs?)|'
    r'(?:eng(?:lish)?|jpn|jap(?:anese)?)[ ._-]*(?:audio|sub(?:s|bed|titles?)?|'
    r'dubs?|dubbed)|esubs?)';
const _audio =
    r'(?:jpn[ .-]+eng|'
    r'(?:he[ .-]?)?aac(?:[ .-]?lc)?|flac|opus|e[ .-]?ac[ .-]?3|ac[ .-]?3|'
    r'dd[p+]?|dts(?:[ .-]?hd(?:[ .-]?ma)?)?|true[ .-]?hd|atmos|lpcm|pcm)';
const _audioChannels = r'(?:[257]\.[01])';
const _depth = r'(?:(?:8|10|12)[ ._-]?bits?|hi10p)';
const _range = r'hdr(?:10\+?)?|sdr|dolby[ .-]?vision|hlg';
const _releaseFlag =
    r'(?:dual|tri|multi|audio|subs?|subbed|dub(?:s|bed)?|(?:soft|hard)[ ._-]?subs?|'
    r'raws?|batch|complete|cr|amzn|nf|dsn?p|b[ ._-]?global)';
const _shortTag = r'(?:eng|jpn|jap|cc|web|dv|sa)';
const _technical =
    '(?:$_source(?:$_resolution)?|$_resolution|$_codec|$_trackLabel|'
    '$_audio(?:[ .-]?$_audioChannels)?|$_depth|$_range)';
const _technicalTail =
    '(?:$_technical|$_audioChannels|$_releaseFlag|$_shortTag|$_namedGroup)';
const _techDelimiter = r'[\s._,;|+/·–—-]';
const _techSeparator = '$_techDelimiter+(?!$_techDelimiter)';
const _bracketTag = '(?:$_technicalTail|db)';

// Commit to a complete tag before looking for the next one. For example,
// "Dual Audio" can also match as two separate tags. Backtracking through
// every combination can block the UI while loading Telegram filenames.
String _completeTag(String name, String pattern, String boundary) =>
    '(?=(?<$name>$pattern)$boundary)\\k<$name>';

const _tagEnd = '(?=\$|$_techDelimiter)';
const _inlineEnd = r'(?![\p{L}\p{N}])';
final _bracketToken = _completeTag('bracket', _bracketTag, _tagEnd);
final _tailToken = _completeTag('tail', _technicalTail, _tagEnd);
final _firstToken = _completeTag(
  'first',
  '(?:$_technical|$_namedGroup)',
  _tagEnd,
);
final _technicalGroup = RegExp(
  '^${_completeTag('first', _bracketTag, _tagEnd)}'
  '(?:$_techSeparator$_bracketToken)*\$',
  caseSensitive: false,
);
final _technicalSuffix = RegExp(
  '(?:$_techSeparator$_firstToken|'
  '(?<=[\\p{L})\\]])$_resolution)'
  '(?:$_techSeparator$_tailToken)*\$',
  caseSensitive: false,
  unicode: true,
);
final _onlyRelease = RegExp(
  '^$_firstToken(?:$_techSeparator$_tailToken)*\$',
  caseSensitive: false,
);
final _shortReleaseSuffix = RegExp(
  '($_techSeparator)(?:$_shortTag|$_releaseFlag)'
  '(?:$_techSeparator(?:$_shortTag|$_releaseFlag))*\$',
  caseSensitive: false,
);
// A resolution, source or track label anchors technical metadata inside a name.
// Short tags can also be title words when they stand on their own.
const _inlineAnchor = '(?:$_source?$_resolution|$_releaseSource|$_trackLabel)';
final _inlineBefore = _completeTag('prefix', _technicalTail, _tagEnd);
final _inlineFirst = _completeTag('anchor', _inlineAnchor, _inlineEnd);
final _inlineAfter = _completeTag('suffix', _technicalTail, _inlineEnd);
final _inlineRelease = RegExp(
  r'[._]*(?<![\p{L}\p{N}])'
  '(?:(?!$_inlineAnchor$_inlineEnd)$_inlineBefore$_techSeparator)*'
  '$_inlineFirst(?:$_techSeparator$_inlineAfter)*[._]*',
  caseSensitive: false,
  unicode: true,
);
final _sceneGroup = RegExp(r'-[a-z0-9][a-z0-9._]{1,31}$', caseSensitive: false);
final _audioSuffix = RegExp('[\\s._]+$_audioChannels\$');
final _explicitEpisode = RegExp(
  r'(?<![\p{L}\p{N}])(?:(?:s|(?=\d{1,3}\s*x))(\d{1,3})[ .·–—-]*[ex][ .-]*|'
  r'(?:episodes?|ep\.?|e)[ .-]*|第\s*)(\d{1,4})(?:v\d+)?(?:\s*[話话集])?'
  r'(?![\p{L}\p{N}]|\.\d)',
  caseSensitive: false,
  unicode: true,
);
final _bareEpisode = RegExp(
  r'(?:^|\s*[-–—|·]\s*)(\d{1,4})(?:v\d+)?$',
  caseSensitive: false,
);
final _joinedNumber = RegExp(
  r'(?:_|(?<!\d)\.)(0\d{1,3})(?:v\d+)?$',
  caseSensitive: false,
);
final _paddedNumber = RegExp(r'^0\d{1,3}(?:v\d+)?$', caseSensitive: false);
final _episodeRange = RegExp(r'^[-–—~+&/]\s*(?:e\s*)?\d', caseSensitive: false);
final _subtitleSeparator = RegExp(r'^[-–—|·:：]');
final _uploader = RegExp(
  r'^@?[a-z0-9_]{3,24}(?:\s+|\.)cc$',
  caseSensitive: false,
);
final _displayFormatting = RegExp(
  r'[\u061c\u200b\u200e\u200f\u202a-\u202e\u2060-\u2064\u2066-\u206f\ufeff]',
);
final _releaseTail = RegExp(r'[\s._,;|·–—-]+$');
final _releaseEdges = RegExp(r'^[\s_,;|]+|[\s_,;|]+$');
final _loosePunctuation = RegExp(
  r"""(?<![\p{L}\p{N}'’!])['’!]+(?![\p{L}\p{N}'’!])""",
  unicode: true,
);
final _previousNumber = RegExp(
  r'\s[-–—|·]\s*\d+(?:v\d+)?$',
  caseSensitive: false,
);
final _year = RegExp(r'^(?:18|19|20|21)\d{2}$');
final _edge = RegExp(r'^[\s:|·–—-]+|[\s:|·–—-]+$');
final _spaces = RegExp(r'\s+');
final _wordDots = RegExp(
  r'(?<!\b\p{L})(?<=[\p{L}\p{N}])\.(?=[\p{L}\p{N}])',
  unicode: true,
);
final _letter = RegExp(r'\p{L}', unicode: true);
final _genericChannel = RegExp(
  r'\b(?:archive|collection|library|hub|world|club|cinema|movies|series|'
  r'cartoons|releases|uploads|updates|downloads|telegram|channel|anime|'
  r'watch|streaming|general|playlist|official|multimedia)\b|[@/\\|\n]|'
  r'^(?:videos?|films?|tv|media(?: mix)?|on (?:this|your) device|season\s+\d+)$',
  caseSensitive: false,
);
final _special = RegExp(
  r'\b(?:ova|oad|special|recap|preview|trailer|ncop|nced)\b',
  caseSensitive: false,
);

final _videoListNumber = RegExp(
  r'^(?:[0-9]{1,3}[.)](?:\s+|(?=\p{L}))|'
  r'[0-9]{1,3}(?:_+\s*|\s+[-–—:]\s*|[-–—:]\s+)|0[0-9]{1,2}\s+)(?=\S)',
  unicode: true,
);

/// Strip an apparent list number while keeping numbers that are part of a title.
String stripVideoListNumber(String title) =>
    title.trim().replaceFirst(_videoListNumber, '');

typedef _TitleKey = (String, String?, String?, bool);
final _titles = <_TitleKey, String>{};

String videoFilenameStem(String filename) =>
    filename.trim().replaceFirst(_extension, '');

/// Removes release information without interpreting season or episode numbers.
String cleanVideoReleaseTitle(String filename) =>
    _stripReleaseTags(_filenameForDisplay(filename));

/// Formats a label without changing the original name or the video's ID.
String formatVideoTitle(
  String filename, {
  String? series,
  String? channel,
  bool ignoreListNumber = true,
}) {
  final key = (filename, series, channel, ignoreListNumber);
  if (_titles[key] case final cached?) return cached;
  if (_titles.length >= 8192) _titles.remove(_titles.keys.first);
  return _titles[key] = _format(filename, series, channel, ignoreListNumber);
}

String _cleanEpisodeStem(String stem, {required bool ignoreListNumber}) {
  var stripped = _stripReleaseTags(stem);
  if (ignoreListNumber) stripped = stripVideoListNumber(stripped);
  final unwrapped = stripped.replaceAllMapped(_brackets, (match) {
    final value = _bracketText(match);
    if (_explicitEpisode.matchAsPrefix(value)?.end == value.length) {
      return ' $value ';
    }
    if (match[1] != null &&
        match.end == stripped.length &&
        match.start > 0 &&
        _paddedNumber.hasMatch(value)) {
      return ' - $value';
    }
    return match[0]!;
  });
  final joined = _joinedNumber.firstMatch(unwrapped);
  final structured = joined == null
      ? unwrapped
      : '${unwrapped.substring(0, joined.start)} - ${joined[1]}';
  return _normalize(structured);
}

String _filenameForDisplay(String filename) => videoFilenameStem(
  filename
      .replaceAll(_displayFormatting, '')
      .replaceAll('［', '[')
      .replaceAll('］', ']'),
);

String _format(
  String filename,
  String? series,
  String? channel,
  bool ignoreListNumber,
) {
  final title = _cleanEpisodeStem(
    _filenameForDisplay(filename),
    ignoreListNumber: ignoreListNumber,
  );
  if (title.isEmpty) return 'Video';

  final markers = _explicitEpisode.allMatches(title).iterator;
  if (markers.moveNext()) {
    final marker = markers.current;
    final tail = title.substring(marker.end).trimLeft();
    if (markers.moveNext() || _episodeRange.hasMatch(tail)) return title;
    final prefix = _part(title.substring(0, marker.start));
    final suffix = _part(tail);
    final number = _number(marker[2]!);
    final season = marker[1];
    final label = season == null ? number : 'S${_number(season)}E$number';
    final knownSeries = prefix.isNotEmpty
        ? prefix
        : _seriesName(series, channel);
    if (knownSeries.isEmpty) {
      return season == null
          ? title
          : [label, if (suffix.isNotEmpty) suffix].join(' - ');
    }
    if (prefix.isEmpty &&
        suffix.isNotEmpty &&
        !_subtitleSeparator.hasMatch(tail)) {
      return title;
    }
    return [
      knownSeries,
      label,
      if (suffix.isNotEmpty && (prefix.isNotEmpty || _special.hasMatch(suffix)))
        suffix,
    ].join(' - ');
  }

  final bare = _bareEpisode.firstMatch(title);
  if (bare == null || _year.hasMatch(bare[1]!)) return title;
  final prefix = _part(title.substring(0, bare.start));
  final number = _number(bare[1]!);
  // A trailing number without a clear separator can be part of the series title.
  if (prefix.isNotEmpty &&
      (!_letter.hasMatch(prefix) ||
          (bare.start > 0 &&
              !_spaces.hasMatch(bare[0]!) &&
              !bare[1]!.startsWith('0')) ||
          _previousNumber.hasMatch(prefix))) {
    return title;
  }
  final knownSeries = prefix.isNotEmpty ? prefix : _seriesName(series, channel);
  if (knownSeries.isEmpty) return number;
  if (knownSeries == title) return title;
  return '$knownSeries - $number';
}

String _stripReleaseTags(String stem) {
  var untagged = stem
      .replaceAllMapped(_brackets, (match) {
        final tag = _bracketText(match);
        final technical = tag
            .replaceAll(_bracketGlyphs, ' ')
            .replaceAll('_', ' ')
            .replaceAll(_loosePunctuation, ' ')
            .replaceAll(_releaseEdges, '');
        return _crc.hasMatch(tag) ||
                technical.isEmpty ||
                _technicalGroup.hasMatch(technical) ||
                _releaseGroup.hasMatch(technical) ||
                (match[1] != null && _uploader.hasMatch(tag))
            ? ' '
            : match[0]!;
      })
      .replaceAll(_loosePunctuation, ' ')
      .replaceAll(_bareGroup, ' ')
      .replaceAll(_releaseEdges, '')
      .replaceFirst(_groupPrefix, '')
      .trim();
  if (untagged != stem) untagged = untagged.replaceFirst(_releaseTail, '');
  if (_onlyRelease.hasMatch(untagged)) return '';
  if (_sceneGroup.firstMatch(untagged) case final group?) {
    final beforeGroup = untagged.substring(0, group.start);
    if (_technicalSuffix.hasMatch(beforeGroup)) untagged = beforeGroup;
  }
  final cleaned = untagged.replaceFirst(_technicalSuffix, '');
  var withoutTags = cleaned.replaceAll(_inlineRelease, ' ').trim();
  if (_shortReleaseSuffix.firstMatch(withoutTags) case final tag?) {
    final before = withoutTags.substring(0, tag.start);
    if (tag[1]!.contains(',') ||
        _explicitEpisode.firstMatch(before)?.end == before.length ||
        _bareEpisode.hasMatch(before)) {
      withoutTags = before;
    }
  }
  if (withoutTags != untagged) {
    return withoutTags
        .replaceFirst(_releaseTail, '')
        .replaceAll(_releaseEdges, '');
  }
  if (_audioSuffix.firstMatch(untagged) case final audio?) {
    final before = untagged.substring(0, audio.start);
    final normalized = _normalize(before);
    final bare = _bareEpisode.firstMatch(normalized);
    if (_explicitEpisode.firstMatch(normalized)?.end == normalized.length ||
        bare != null &&
            !_year.hasMatch(bare[1]!) &&
            _letter.hasMatch(normalized.substring(0, bare.start))) {
      return before;
    }
  }
  return withoutTags;
}

String _bracketText(Match match) =>
    (match[1] ??
            match[2] ??
            match[3] ??
            match[4] ??
            match[5] ??
            match[6] ??
            match[7]!)
        .trim();

String _number(String digits) =>
    (int.tryParse(digits)?.toString() ?? digits).padLeft(2, '0');

String _part(String value) => value.replaceAll(_edge, '');

String _normalize(String value) => value
    .replaceAll('_', ' ')
    .replaceAllMapped(_wordDots, (dot) {
      final left = value.codeUnitAt(dot.start - 1);
      final right = value.codeUnitAt(dot.end);
      return left >= 48 && left <= 57 && right >= 48 && right <= 57 ? '.' : ' ';
    })
    .replaceAll(_spaces, ' ')
    .trim();

String _seriesName(String? series, String? channel) {
  final name = _normalize(
    stripVideoListNumber(cleanVideoReleaseTitle(series ?? '')),
  );
  if (name.isNotEmpty) return name;
  final original = channel?.trim() ?? '';
  if (_genericChannel.hasMatch(original)) return '';
  final fallback = _normalize(
    stripVideoListNumber(_stripReleaseTags(original)),
  );
  return _letter.hasMatch(fallback) && !_genericChannel.hasMatch(fallback)
      ? fallback
      : '';
}

typedef AnimeTitleParts = ({String name, int? season, int? cour});

final _seasonLabel = RegExp(
  r'(?:^|[\s:|·–—-])(?:season\s*(\d{1,3})|s(\d{1,3})|(\d{1,3})(?:st|nd|rd|th)\s+season)(?=$|[\s)\]:|·–—-])',
  caseSensitive: false,
);
final _courLabel = RegExp(
  r'(?:^|[\s:|·–—-])(?:part|cour)\s*(\d{1,2})(?=$|[\s)\]:|·–—-])',
  caseSensitive: false,
);
final _editionBrackets = RegExp(r'[\s()\[\]{}]+$');
final _looseNumber = RegExp(r'\s+(0\d{1,3})(?:v\d+)?$', caseSensitive: false);
final _taggedNumber = RegExp(r'\s+(\d{1,4})(?:v\d+)?$', caseSensitive: false);
final _numberWithSubtitle = RegExp(
  r'\s[-–—|·]\s*(\d{1,4})(?:v\d+)?(?=\s*[-–—|·:：])',
  caseSensitive: false,
);
final _extraEdition = RegExp(
  r'(?:^|[\s(\[–—-])(?:ova|oad|onas?|specials?|recap|ncop|nced)(?=$|[\s)\]–—-])',
  caseSensitive: false,
);
final _extraLabel = RegExp(
  r'^(?:ova|oad|special|recap|ncop|nced)$',
  caseSensitive: false,
);
final _trailingReleaseTag = RegExp(
  r'\s*(?:\[([^\[\]]+)\]|【([^【】]+)】|〔([^〔〕]+)〕|⟦([^⟦⟧]+)⟧)$',
);
final _possibleUploader = RegExp(
  r'^@?[\p{L}\p{N}_.-]{3,32}(?:[\s_-]+[\p{L}]{1,4})?$',
  unicode: true,
);
final _editionTag = RegExp(
  r'\b(?:season|part|cour|episode|ova|oad|ona|specials?|movie|film|bonus|recap|trailer|preview|ncop|nced|vol(?:ume)?|disc|disk)\b',
  caseSensitive: false,
);

/// Only explicit catalogue labels count as a season or cour. Numbers in a
/// title and release-season fields are not television season numbers.
AnimeTitleParts animeTitleParts(String text) {
  final value = _normalize(text);
  final season = _seasonLabel.firstMatch(
    value.replaceAll('(', ' ').replaceAll('[', ' '),
  );
  final cour = _courLabel.firstMatch(
    value.replaceAll('(', ' ').replaceAll('[', ' '),
  );
  final first = [season?.start, cour?.start].whereType<int>().toList()..sort();
  final name = first.isEmpty
      ? value
      : _part(
          value.substring(0, first.first).replaceFirst(_editionBrackets, ''),
        );
  return (
    name: name,
    season: int.tryParse(season?[1] ?? season?[2] ?? season?[3] ?? ''),
    cour: int.tryParse(cour?[1] ?? ''),
  );
}

typedef AnimeEpisodeNumber = ({
  AnimeTitleParts title,
  int number,
  bool special,
});

final _episodes = <(String, bool, bool), AnimeEpisodeNumber?>{};

/// Analyze a possible unrecognized uploader tag only when the caller can
/// confirm the candidate against the channel's identified anime edition.
AnimeEpisodeNumber? parseAnimeEpisode(
  String filename, {
  bool unrecognizedUploader = false,
  bool ignoreListNumber = true,
}) {
  final key = (filename, unrecognizedUploader, ignoreListNumber);
  if (_episodes.containsKey(key)) return _episodes[key];
  if (_episodes.length >= 4096) _episodes.remove(_episodes.keys.first);
  final stem = _filenameForDisplay(filename);
  if (unrecognizedUploader) {
    return _episodes[key] = _parseTaggedEpisodeCandidate(
      stem,
      ignoreListNumber,
    );
  }
  final uploaderTagged = _brackets
      .allMatches(stem)
      .any((match) => match[1] != null && _uploader.hasMatch(match[1]!.trim()));
  return _episodes[key] = _parseAnimeEpisode(
    _cleanEpisodeStem(stem, ignoreListNumber: ignoreListNumber),
    uploaderTagged: uploaderTagged,
  );
}

/// Group a multi-episode file without presenting it as one numbered episode.
AnimeTitleParts? animeEpisodeRangeTitle(String cleaned) {
  final markers = _explicitEpisode.allMatches(cleaned).toList();
  if (markers.isEmpty) {
    final first = _numberWithSubtitle.firstMatch(cleaned);
    if (first == null ||
        !_episodeRange.hasMatch(cleaned.substring(first.end).trimLeft())) {
      return null;
    }
    return animeTitleParts(_part(cleaned.substring(0, first.start)));
  }
  final first = markers.first;
  if (markers.length == 1 &&
      !_episodeRange.hasMatch(cleaned.substring(first.end).trimLeft())) {
    return null;
  }
  final season = int.tryParse(first[1] ?? '');
  if (markers
      .skip(1)
      .any((other) => other[1] != null && int.tryParse(other[1]!) != season)) {
    return null;
  }
  final title = animeTitleParts(_part(cleaned.substring(0, first.start)));
  return (name: title.name, season: season ?? title.season, cour: title.cour);
}

AnimeEpisodeNumber? _parseTaggedEpisodeCandidate(
  String stem,
  bool ignoreListNumber,
) {
  final cleaned = _stripReleaseTags(stem);
  final trailing = _trailingReleaseTag.firstMatch(cleaned);
  if (trailing == null) return null;
  final tag = (trailing[1] ?? trailing[2] ?? trailing[3] ?? trailing[4]!)
      .trim();
  final normalizedTag = tag.replaceAll(RegExp(r'[\u200c\u200d]'), '');
  final edition = animeTitleParts(normalizedTag);
  if (!_possibleUploader.hasMatch(normalizedTag) ||
      !_letter.hasMatch(normalizedTag) ||
      _bareEpisode.hasMatch(normalizedTag) ||
      _editionTag.hasMatch(normalizedTag.replaceAll('_', ' ')) ||
      _explicitEpisode.hasMatch(normalizedTag) ||
      edition.season != null ||
      edition.cour != null) {
    return null;
  }
  return _parseAnimeEpisode(
    _cleanEpisodeStem(
      cleaned.substring(0, trailing.start).trimRight(),
      ignoreListNumber: ignoreListNumber,
    ),
    uploaderTagged: true,
  );
}

AnimeEpisodeNumber? _parseAnimeEpisode(
  String title, {
  required bool uploaderTagged,
}) {
  final markers = _explicitEpisode.allMatches(title).iterator;
  final RegExpMatch marker;
  final int? explicitSeason;
  final String number;
  if (markers.moveNext()) {
    marker = markers.current;
    if (markers.moveNext() ||
        _episodeRange.hasMatch(title.substring(marker.end).trimLeft())) {
      return null;
    }
    explicitSeason = int.tryParse(marker[1] ?? '');
    number = marker[2]!;
  } else {
    final bare =
        _numberWithSubtitle.firstMatch(title) ??
        _bareEpisode.firstMatch(title) ??
        (uploaderTagged ? _taggedNumber : _looseNumber).firstMatch(title);
    if (bare == null || _year.hasMatch(bare[1]!)) return null;
    if (_episodeRange.hasMatch(title.substring(bare.end).trimLeft())) {
      return null;
    }
    marker = bare;
    explicitSeason = null;
    number = bare[1]!;
  }
  final prefix = _part(title.substring(0, marker.start));
  if (_previousNumber.hasMatch(prefix)) return null;
  final edition = animeTitleParts(prefix);
  final season = explicitSeason ?? edition.season;
  final tail = _part(title.substring(marker.end));
  final episode = int.tryParse(number);
  if (episode == null) return null;
  return (
    title: (name: edition.name, season: season, cour: edition.cour),
    number: episode,
    special:
        season == 0 ||
        _extraEdition.hasMatch(prefix) ||
        _extraLabel.hasMatch(tail),
  );
}

/// Return a series-shaped channel name for an episode-only filename.
String? animeChannelName(String? channel) {
  if (channel == null) return null;
  final value = _seriesName(null, channel);
  return value.isEmpty ? null : value;
}

String animeEpisodeCode(int season, int episode) =>
    'S${_number('$season')}E${_number('$episode')}';

String animeEpisodeLabel(String name, int season, int episode) =>
    '$name - ${animeEpisodeCode(season, episode)}';

String animeUnnumberedSeasonLabel(String name, int episode) =>
    '$name - ${_number('$episode')}';
