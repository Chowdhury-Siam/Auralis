//! Deterministic rules for common release filenames and labelled captions.
//! An unrecognized form returns no hint so the host can apply wider rules.
use serde::Serialize;

#[derive(Serialize)]
pub struct Episode<'a> {
    pub(crate) name: &'a str,
    pub(crate) season: Option<u32>,
    pub(crate) episode: Option<u32>,
    pub(crate) edition: Option<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) batch: Option<bool>,
    pub(crate) anime: bool,
}

const EXTENSIONS: &[&str] = &[
    "mp4", "mkv", "webm", "mov", "avi", "m4v", "mpg", "mpeg", "ts", "m2ts", "wmv", "flv", "ogv",
    "3gp",
];
pub(crate) fn has_video_extension(extension: &str) -> bool {
    EXTENSIONS.contains(&extension)
}

const TECHNICAL: &[&str] = &[
    "144p", "240p", "360p", "480p", "540p", "576p", "720p", "900p", "1080p", "1440p", "2160p",
    "4320p", "hevc", "x264", "x265", "h264", "h265", "av1", "aac", "flac", "web-dl", "webrip",
    "bluray", "bdrip",
];
const AMBIGUOUS: &[&str] = &[
    "documentary",
    "movie",
    "film",
    "ova",
    "oad",
    "ona",
    "special",
    "specials",
    "recap",
    "trailer",
    "bonus",
    "director",
    "directors",
    "extended",
    "theatrical",
    "uncut",
    "cour",
    "season",
    "seasons",
    "part",
    "cut",
    "episode",
    "episodes",
    "subtitle",
    "subtitles",
    "subtitle",
    "subbed",
    "dubbed",
    "raws",
    "dual",
    "multi",
    "multiple",
    "audio",
    "remux",
    "hdtv",
    "avc",
    "hdr",
    "sdr",
    "dolby",
    "vision",
    "hlg",
    "bluray",
    "blurayremux",
    "blueray",
    "bdmv",
    "brrip",
    "dvdrip",
    "satraws",
    "tvrip",
    "satrip",
    "dvd",
    "bd",
    "web",
    "dv",
    "subs",
    "dubs",
    "dub",
    "dts",
    "truehd",
    "atmos",
    "ac",
    "eac",
    "flac",
    "opus",
    "vorbis",
    "aac",
    "lossless",
    "hevc",
    "xvid",
    "divx",
    "mpeg",
    "ntsc",
    "pal",
    "eng",
    "jpn",
    "jap",
    "memorial",
    "english",
    "japanese",
    "judas",
    "ember",
    "asw",
    "commie",
    "coalgirls",
    "doki",
    "nyaa",
    "animetime",
    "anidl",
    "toonshub",
    "yameii",
    "varyg",
    "animerg",
    "yify",
    "yts",
    "rarbg",
    "eztv",
    "sav",
    "animes",
    "horriblesubs",
    "subsplease",
    "erairaws",
    "kayoanime",
    "ripcrabbyanime",
    "tenraisensei",
    "kayo",
    "raw",
    "sensei",
    "cr",
    "amzn",
    "nf",
    "dsnp",
    "source",
    "encodes",
    "releases",
    "dubbed",
    "bit",
    "bits",
    "esubs",
    "fhd",
    "uhd",
    "fullhd",
];
// A joined technical tag can be matched by the full parser even when the
// filename has no punctuation. Send such titles through the full rules.
const TECHNICAL_PREFIXES: &[&str] = &[
    "bdr",
    "blu",
    "brrip",
    "dual",
    "multi",
    "tri",
    "eng",
    "jpn",
    "jap",
    "web",
    "hd",
    "dvd",
    "sat",
    "tvrip",
    "repack",
    "remux",
    "ripcrabby",
    "tenrai",
    "erai",
];

const SHORT_WORDS: &[&str] = &[
    "a", "an", "at", "and", "are", "as", "by", "do", "for", "his", "her", "how", "in", "is", "it",
    "let", "my", "new", "of", "on", "one", "our", "out", "red", "sea", "so", "the", "to", "too",
    "two", "up", "us", "war", "was", "way", "who", "you",
];

fn episode(raw: &str, extended_rules: bool) -> Option<Episode<'_>> {
    if !raw.is_ascii() || raw.len() > 512 || raw.bytes().any(|b| b.is_ascii_control()) {
        return None;
    }
    let mut stem = raw.trim().rsplit_once('.')?;
    if !EXTENSIONS
        .iter()
        .any(|extension| stem.1.eq_ignore_ascii_case(extension))
    {
        return None;
    }
    let mut anime = false;
    if let Some(group) = stem.0.strip_prefix('[') {
        let (group, rest) = group.split_once(']')?;
        if !known_release_group(group) {
            return None;
        }
        anime = true;
        stem.0 = rest.trim();
    }
    while let Some(before) = stem.0.strip_suffix(']') {
        let (main, tag) = before.rsplit_once('[')?;
        if extended_rules && looks_like_episode_code(tag) && main.ends_with(char::is_whitespace) {
            break;
        }
        if tag.is_empty()
            || !(tag.split_whitespace().all(technical_tag)
                || extended_rules && release_checksum(tag))
        {
            return None;
        }
        stem.0 = main.trim_end();
    }
    let stem = stem.0.trim();
    let attached = stem
        .rsplit_once(" - ")
        .or_else(|| extended_rules.then(|| stem.rsplit_once(" : ")).flatten())
        .and_then(|(name, suffix)| {
            let (edition, anime) = match suffix.to_ascii_lowercase().as_str() {
                "movie" | "film" => ("Films", false),
                "ova" | "oad" | "ona" => ("Specials", true),
                "special" | "specials" | "recap" | "bonus" => ("Specials", false),
                "trailer" => ("Trailers", false),
                "director's cut" | "directors cut" => ("Director’s cut", false),
                "extended" | "extended cut" => ("Extended editions", false),
                "theatrical cut" => ("Theatrical editions", false),
                "uncut" => ("Uncut editions", false),
                _ => return None,
            };
            Some((name, edition, anime))
        });
    let (name, marker) = if let Some((name, _, _)) = attached {
        (name, "")
    } else {
        stem.rsplit_once(' ')?
    };
    let name = name.trim_end();
    let words = name.split(' ');
    if name.is_empty()
        || !words.clone().all(|word| {
            let normalized = word.to_ascii_lowercase();
            !word.is_empty()
                && word.bytes().all(|b| b.is_ascii_alphabetic())
                && (word.len() > 3 || SHORT_WORDS.contains(&normalized.as_str()))
                && !AMBIGUOUS.contains(&normalized.as_str())
                && !TECHNICAL_PREFIXES
                    .iter()
                    .any(|prefix| normalized.starts_with(prefix))
        })
    {
        return None;
    }
    anime |= words.clone().any(|word| word.eq_ignore_ascii_case("anime"));
    if let Some((_, edition, animation)) = attached {
        return Some(Episode {
            name,
            season: None,
            episode: None,
            edition: Some(edition),
            batch: None,
            anime: anime || animation,
        });
    }
    let marker = if extended_rules {
        marker
            .strip_prefix('[')
            .and_then(|m| m.strip_suffix(']'))
            .unwrap_or(marker)
    } else {
        marker
    }
    .to_ascii_lowercase();
    let code = marker
        .rsplit_once('v')
        .filter(|(_, version)| extended_rules && parse_marker_number(version, 3).is_some())
        .map_or(marker.as_str(), |(code, _)| code);
    let mut batch = false;
    let (season, episode) = if let Some(explicit) = code.strip_prefix('s') {
        let (season, episode) = explicit.split_once('e')?;
        if let Some((first, last)) = episode.split_once('-') {
            if !extended_rules {
                return None;
            }
            let last = last.strip_prefix('e').unwrap_or(last);
            if let (Some(first), Some(last)) =
                (parse_marker_number(first, 4), parse_marker_number(last, 4))
                && first < last
            {
                // A range describes a batch and must not masquerade as one episode.
            } else {
                return None;
            }
            batch = true;
            (season, first)
        } else {
            (season, episode)
        }
    } else {
        let (season, episode) = code.split_once('x')?;
        // Dimensions like 720x480 are release tags in the full parser.
        if season.len() > 2 || episode.len() > 3 {
            return None;
        }
        (season, episode)
    };
    if !(1..=3).contains(&season.len())
        || !(1..=4).contains(&episode.len())
        || !season
            .bytes()
            .chain(episode.bytes())
            .all(|b| b.is_ascii_digit())
    {
        return None;
    }
    Some(Episode {
        name,
        season: Some(season.parse().ok()?),
        episode: if batch {
            None
        } else {
            Some(episode.parse().ok()?)
        },
        edition: None,
        batch: batch.then_some(true),
        anime,
    })
}

#[derive(Serialize)]
pub struct Caption<'a> {
    first: Option<&'a str>,
    named: Option<(&'a str, &'a str)>,
}

impl Caption<'_> {
    pub(crate) fn has_named_title(&self) -> bool {
        self.named.is_some()
    }
}

pub fn caption(text: &str) -> Option<Caption<'_>> {
    if text.len() > 1200
        || text
            .bytes()
            .any(|b| b.is_ascii_control() && !matches!(b, b'\r' | b'\n' | b'\t'))
    {
        return None;
    }
    let mut lines = text.lines().take(6).map(str::trim);
    let first = lines.clone().find(|line| !line.is_empty());
    let named = lines.find_map(|line| {
        let (prefix, title) = line.split_once(':')?;
        let key = prefix
            .trim_start_matches(|ch: char| !ch.is_ascii_alphanumeric())
            .trim_end();
        let title = title.trim_start();
        if title.is_empty()
            || ![
                "title",
                "anime",
                "series",
                "show",
                "movie",
                "film",
                "documentary",
            ]
            .iter()
            .any(|label| key.eq_ignore_ascii_case(label))
        {
            return None;
        }
        Some((line, title))
    });
    (text.is_ascii() || named.is_some()).then_some(Caption { first, named })
}

#[derive(Serialize)]
pub struct Hints<'a> {
    episode: Option<Episode<'a>>,
    caption: Option<Caption<'a>>,
}

pub fn scan<'a>(file: &'a str, text: &'a str, extended_rules: bool) -> Hints<'a> {
    Hints {
        episode: text
            .is_empty()
            .then(|| episode(file, extended_rules))
            .flatten(),
        caption: (!text.is_empty()).then(|| caption(text)).flatten(),
    }
}

/// Plain explicit releases can be grouped without the wider title cleanup.
/// The other forms still use the existing catalogue policy.
pub(crate) fn plain_series(file: &str) -> Option<(&str, u32, u32, bool)> {
    let hint = episode(file, true)?;
    let (Some(season @ 1..), Some(number @ 1..), None) = (hint.season, hint.episode, hint.edition)
    else {
        return None;
    };
    let name = hint.name;
    is_plain_video_name(name).then_some((name, season, number, hint.anime))
}

/// Release forms represented by the existing native identification hint.
pub(crate) fn plain_edition_or_batch(file: &str) -> Option<Episode<'_>> {
    let hint = episode(file, true)?;
    (is_plain_video_name(hint.name) && (hint.batch == Some(true) || hint.edition.is_some()))
        .then_some(hint)
}

pub(crate) fn is_plain_video_name(name: &str) -> bool {
    // Reject aliases, title labels and release words that the general title
    // cleaner can remove or expand even inside an otherwise explicit name.
    const COMPLEX: &[&str] = &[
        "completed",
        "ongoing",
        "hindi",
        "bangla",
        "telegram",
        "channel",
        "kayo",
        "ripcrabby",
        "tenrai",
        "sensei",
        "anime",
        "global",
        "audio",
        "language",
        "languages",
        "subtitles",
        "subbed",
        "dubs",
        "dubbed",
        "video",
        "clip",
        "file",
        "document",
        "untitled",
        "lpcm",
        "bnha",
        "fmab",
    ];
    !name.is_empty()
        && name.len() <= 512
        && name.split(' ').all(|word| {
            let normalized = word.to_ascii_lowercase();
            !word.is_empty()
                && word.bytes().all(|byte| byte.is_ascii_alphabetic())
                && (word.len() > 3
                    || SHORT_WORDS.contains(&normalized.as_str())
                    || (word.len() >= 2 && word.bytes().all(|byte| byte.is_ascii_uppercase())))
                && !COMPLEX.contains(&normalized.as_str())
                && !AMBIGUOUS.contains(&normalized.as_str())
                && !TECHNICAL_PREFIXES
                    .iter()
                    .any(|prefix| normalized.starts_with(prefix))
        })
        && !(name.len() >= 15 && name.bytes().all(|byte| byte.is_ascii_hexdigit()))
}

fn video_stem(file: &str) -> Option<&str> {
    let (stem, ext) = file.rsplit_once('.')?;
    (file.len() <= 512 && has_video_extension(&ext.to_ascii_lowercase())).then_some(stem)
}

pub(crate) fn plain_generic_video(file: &str) -> bool {
    let Some(stem) = video_stem(file) else {
        return false;
    };
    let stem = stem.to_ascii_lowercase();
    let root = stem.trim_end_matches(|ch: char| ch.is_ascii_digit() || " _-".contains(ch));
    matches!(
        root,
        "video" | "clip" | "file" | "document" | "untitled" | "vid"
    ) || (!stem.is_empty() && stem.bytes().all(|byte| byte.is_ascii_digit()))
}

pub(crate) fn plain_movie_video(file: &str) -> Option<(&str, u32)> {
    let (name, year) = video_release_year(video_stem(file)?)?;
    is_plain_video_name(name).then_some((name, year))
}

pub(crate) fn video_release_year(stem: &str) -> Option<(&str, u32)> {
    let (name, year) = stem.rsplit_once(' ')?;
    let year = year
        .strip_prefix('(')
        .and_then(|year| year.strip_suffix(')'))
        .or_else(|| {
            year.strip_prefix('[')
                .and_then(|year| year.strip_suffix(']'))
        })
        .unwrap_or(year);
    if year.len() != 4 || !year.bytes().all(|byte| byte.is_ascii_digit()) {
        return None;
    }
    let year = year.parse().ok()?;
    (1800..=2199).contains(&year).then_some((name, year))
}

pub(crate) fn multilingual_series(file: &str) -> Option<(&str, u32, u32)> {
    let (name, tag) = video_stem(file)?.rsplit_once(' ')?;
    // These scripts have no case mapping. Keep whitespace and release
    // punctuation rules conservative until the entire title can be normalized.
    if name.is_ascii()
        || !name.split(' ').all(|word| {
            is_plain_video_name(word)
                || (!word.is_empty()
                    && word.chars().all(|ch| {
                        ch.is_alphabetic()
                            && matches!(ch, '\u{3041}'..='\u{3096}' |
                    '\u{30a1}'..='\u{30fa}' | '\u{3400}'..='\u{9fff}' | '\u{ac00}'..='\u{d7a3}')
                    }))
        })
    {
        return None;
    }
    let code = tag.to_ascii_lowercase();
    let (season, episode) = code.strip_prefix('s')?.split_once('e')?;
    if !(1..=3).contains(&season.len())
        || !(1..=4).contains(&episode.len())
        || !season
            .bytes()
            .chain(episode.bytes())
            .all(|byte| byte.is_ascii_digit())
    {
        return None;
    }
    let (season, episode) = (season.parse().ok()?, episode.parse().ok()?);
    (season > 0 && episode > 0).then_some((name, season, episode))
}

/// A guarded fallback for title words that the plain release grammar rejects.
pub(crate) fn explicit_release_episode(file: &str) -> Option<(&str, u32, u32)> {
    let (stem, _) = tagged_release_stem(file)?;
    for (start, _) in stem.match_indices(' ').rev() {
        let name = stem[..start].trim_end_matches([' ', '-', '–', '—', ':']);
        if name.len() < 2
            || name.len() > 512
            || !name.chars().any(char::is_alphabetic)
            || name
                .chars()
                .any(|ch| ch.is_control() || matches!(ch, '[' | ']' | '/' | '\\' | '@' | '|'))
            || name.split_whitespace().any(|word| {
                TECHNICAL
                    .iter()
                    .any(|token| word.eq_ignore_ascii_case(token))
                    || looks_like_episode_code(word)
            })
        {
            continue;
        }
        let marker = stem[start..].trim().to_ascii_lowercase();
        let marker = marker
            .strip_prefix('[')
            .and_then(|marker| marker.strip_suffix(']'))
            .unwrap_or(&marker);
        let Some((season, number)) = marker
            .strip_prefix('s')
            .and_then(|code| code.split_once('e'))
        else {
            continue;
        };
        if let (Some(season @ 1..=999), Some(episode)) = (
            parse_marker_number(season.trim_end(), 3),
            release_number(number.trim_start()),
        ) {
            return Some((name, season, episode));
        }
    }
    None
}

pub(crate) fn plain_numbered_video(file: &str) -> Option<(&str, u32, &str)> {
    let (stem, extension) = file.rsplit_once('.')?;
    if !has_video_extension(&extension.to_ascii_lowercase()) {
        return None;
    }
    let (name, number) = stem.rsplit_once(' ')?;
    let episode: u32 = number.parse().ok()?;
    if !is_plain_video_name(name)
        || !(1..=3).contains(&number.len())
        || !number.bytes().all(|byte| byte.is_ascii_digit())
    {
        return None;
    }
    (episode > 0).then_some((name, episode, stem))
}

pub(crate) fn plain_caption_video(file: &str, text: &str) -> Option<(&'static str, String)> {
    let (file, extension) = file.rsplit_once('.')?;
    if !has_video_extension(&extension.to_ascii_lowercase()) {
        return None;
    }
    let generic = file.to_ascii_lowercase();
    let generic = generic.trim_end_matches(|ch: char| ch.is_ascii_digit() || " _-".contains(ch));
    if !matches!(
        generic,
        "video" | "clip" | "file" | "document" | "untitled" | "vid"
    ) {
        return None;
    }
    let (line, name) = caption(text)?.named?;
    let label = line.split_once(':')?.0.trim().to_ascii_lowercase();
    let label = match label.as_str() {
        "movie" | "film" => "film",
        "documentary" => "documentary",
        _ => return None,
    };
    // Additional caption lines can carry episode cues. Leave those histories
    // with the complete parser until the whole caption can be interpreted.
    (text.trim() == line && is_plain_video_name(name)).then(|| (label, name.to_owned()))
}

const RELEASE_GROUPS: &[&str] = &[
    "subsplease",
    "erai-raws",
    "horriblesubs",
    "toonshub",
    "judas",
    "ember",
    "asw",
    "commie",
    "coalgirls",
    "doki",
    "nyaa",
    "ani-dl",
    "anidl",
    "varyg",
    "kayoanime",
    "ripcrabbyanime",
    "tenraisensei",
];

fn known_release_group(value: &str) -> bool {
    RELEASE_GROUPS
        .iter()
        .any(|group| value.eq_ignore_ascii_case(group))
}

fn release_checksum(value: &str) -> bool {
    value.len() == 8
        && value.bytes().all(|b| b.is_ascii_hexdigit())
        && value.bytes().any(|b| b.is_ascii_alphabetic())
}

fn tagged_release_stem(file: &str) -> Option<(&str, bool)> {
    let mut stem = video_stem(file.trim())?.trim();
    let mut anime = false;
    if let Some((group, rest)) = stem.strip_prefix('[').and_then(|stem| stem.split_once(']'))
        && known_release_group(group.trim())
    {
        stem = rest.trim_start();
        anime = true;
    }
    while let Some((before, tag)) = stem
        .strip_suffix(']')
        .and_then(|stem| stem.rsplit_once('['))
    {
        let tag = tag.trim();
        if tag.is_empty()
            || release_checksum(tag)
            || known_release_group(tag)
            || tag.split_whitespace().all(technical_tag)
        {
            stem = before.trim_end();
        } else {
            break;
        }
    }
    Some((stem, anime))
}

fn release_number(value: &str) -> Option<u32> {
    let versioned = value
        .rsplit_once(['v', 'V'])
        .filter(|(_, version)| parse_marker_number(version, 3).is_some());
    parse_marker_number(versioned.map_or(value, |(number, _)| number), 4)
        .filter(|n| *n > 0 && !(1800..=2199).contains(n))
}

/// A dash-separated release number is explicit. Require a title and leave
/// unknown bracket groups and multiple cue tokens for the compatibility parser.
pub(crate) fn marked_episode(file: &str) -> Option<Episode<'_>> {
    if let Some(hint) = episode(file, true)
        && hint.season == Some(0)
        && hint.episode.is_some()
    {
        return Some(Episode {
            edition: Some("Specials"),
            ..hint
        });
    }
    let (stem, anime) = tagged_release_stem(file)?;
    let mut pieces = stem.splitn(2, ['–', '—', '·']).map(str::trim);
    let (name, cue) = if let Some((name, cue)) = stem.split_once(" - ") {
        (name.trim(), cue.trim())
    } else {
        (pieces.next()?, pieces.next()?)
    };
    if !is_plain_video_name(name) {
        return None;
    }
    let mut words = cue.split_whitespace();
    let marker = words.next()?;
    let rest = cue[marker.len()..].trim_start();
    let (number, batch) = if let Some((first, last)) = marker.split_once(['-', '~']) {
        let first = release_number(first)?;
        let last = release_number(last)?;
        if last <= first || !rest.is_empty() {
            return None;
        }
        (first, true)
    } else {
        let number = release_number(marker)?;
        // An ordinary subtitle may follow the episode number. A second cue
        // or a separated range must not turn into a single episode.
        if !rest.is_empty() {
            let subtitle = rest
                .trim_start_matches(['-', '–', '—', ':', '：', '·', '|'])
                .trim();
            if subtitle.len() == rest.len()
                || subtitle.is_empty()
                || subtitle.starts_with(|ch: char| ch.is_ascii_digit())
                || subtitle.contains(['[', ']'])
                || subtitle.split_whitespace().any(looks_like_episode_code)
            {
                return None;
            }
        }
        (number, false)
    };
    Some(Episode {
        name,
        season: None,
        episode: (!batch).then_some(number),
        edition: None,
        batch: batch.then_some(true),
        anime,
    })
}

fn looks_like_episode_code(word: &str) -> bool {
    let word = word.to_ascii_lowercase();
    word.strip_prefix('s')
        .and_then(|value| value.split_once('e'))
        .is_some_and(|(season, episode)| {
            parse_marker_number(season, 3).is_some() && release_number(episode).is_some()
        })
        || episode_marker(&word).is_some()
}

pub(crate) fn strip_video_list_number(title: &str) -> &str {
    let title = title.trim();
    let digits = title.bytes().take_while(u8::is_ascii_digit).count();
    if !(1..=3).contains(&digits) {
        return title;
    }
    let tail = &title[digits..];
    if let Some(after) = tail.strip_prefix(['.', ')']) {
        if after.starts_with(|ch: char| ch.is_whitespace() || ch.is_alphabetic()) {
            return after.trim_start();
        }
    } else if tail.starts_with('_') {
        return tail.trim_start_matches('_').trim_start();
    } else {
        let trimmed = tail.trim_start();
        if let Some(after) = trimmed.strip_prefix(['-', '–', '—', ':']) {
            if after.len() != after.trim_start().len() || trimmed.len() != tail.len() {
                return after.trim_start();
            }
        } else if digits > 1 && title.starts_with('0') && trimmed.len() != tail.len() {
            return trimmed;
        }
    }
    title
}

/// Normalize scene separators and well-known release suffixes before applying
/// the native episode grammar. Unrecognized bracket content stays intact.
pub(crate) fn scene_release(file: &str) -> Option<String> {
    let (stem, anime) = tagged_release_stem(file)?;
    let original = video_stem(file.trim())?;
    if stem == original && !stem.contains(['.', '_']) && !stem.split_whitespace().any(technical_tag)
    {
        return None;
    }
    let mut words: Vec<_> = stem
        .split(|ch: char| ch == '_' || ch == '.' || ch.is_whitespace())
        .filter(|word| !word.is_empty())
        .collect();
    while words.last().is_some_and(|word| technical_tag(word)) {
        words.pop();
    }
    (!words.is_empty()).then(|| {
        if anime {
            format!("[SubsPlease] {}.mkv", words.join(" "))
        } else {
            format!("{}.mkv", words.join(" "))
        }
    })
}

fn technical_tag(token: &str) -> bool {
    TECHNICAL.iter().any(|tag| token.eq_ignore_ascii_case(tag))
}

pub(crate) fn caption_release(
    file: &str,
    text: &str,
) -> Option<(String, u8, Option<u32>, Option<u32>)> {
    let generic = plain_generic_video(file);
    let hint = caption(text)?;
    let named = hint.named.and_then(|(line, title)| {
        let label = line
            .split_once(':')?
            .0
            .trim_start_matches(|ch: char| !ch.is_ascii_alphanumeric())
            .trim_end();
        Some((label.to_ascii_lowercase(), title))
    });
    let (label, title) = match named {
        Some((label, title)) => (Some(label), title),
        None if generic => (None, hint.first?),
        _ => return None,
    };
    // Interpret an explicit marker in the filename first, then the caption.
    let episode = |file| {
        plain_series(file)
            .map(|(name, season, number, _)| (name, season, number))
            .or_else(|| explicit_release_episode(file))
    };
    let episode_file = episode(file);
    let embedded = format!("{title}.mkv");
    let episode_title = episode(&embedded);
    let caption_episode = text.lines().take(6).find_map(|line| {
        let line = line.trim();
        (line != title)
            .then(|| episode_marker(&line.to_ascii_lowercase()))
            .flatten()
    });
    let parsed = episode_file.or(episode_title);
    let name = episode_title.map_or(title, |(name, _, _)| name);
    let named_unicode = label.is_some()
        && !name.is_ascii()
        && name.len() <= 512
        && name.chars().any(char::is_alphabetic)
        && !name
            .chars()
            .any(|ch| ch.is_control() || matches!(ch, '/' | '\\' | '@' | '|' | '[' | ']'));
    if !is_plain_video_name(name) && !named_unicode {
        return None;
    }
    let season = parsed
        .map(|(_, season, _)| season)
        .or(caption_episode.and_then(|(season, _)| season));
    let number = parsed
        .map(|(_, _, number)| number)
        .or(caption_episode.map(|(_, episode)| episode));
    let kind = match label.as_deref() {
        Some("documentary") => 3,
        Some("anime") => 0,
        _ if season.is_some() || number.is_some() || label.as_deref() == Some("series") => 1,
        Some("film" | "movie") => 2,
        _ => 4,
    };
    Some((name.to_owned(), kind, season, number))
}

fn parse_marker_number(text: &str, maximum: usize) -> Option<u32> {
    if text.is_empty() || text.len() > maximum || !text.bytes().all(|byte| byte.is_ascii_digit()) {
        return None;
    }
    text.parse().ok()
}

pub(crate) fn loose_series(file: &str) -> Option<(&str, Option<u32>, u32)> {
    let stem = video_stem(file)?;
    for (name, marker) in stem
        .match_indices(' ')
        .rev()
        .map(|(at, _)| (&stem[..at], &stem[at + 1..]))
    {
        let name = name.trim_end_matches([' ', '-', ':']);
        if !is_plain_video_name(name) {
            continue;
        }
        let code = marker.to_ascii_lowercase();
        let code = code.trim_end();
        if let Some((season, number)) = code.split_once('x')
            && let (Some(season), Some(number)) = (
                parse_marker_number(season.trim(), 3),
                parse_marker_number(number.trim(), 4),
            )
            && season <= 100
        {
            return Some((name, Some(season), number));
        }
        if let Some((season, number)) = episode_marker(code) {
            return Some((name, season, number));
        }
    }
    None
}

fn episode_marker(code: &str) -> Option<(Option<u32>, u32)> {
    let strip = |ch| matches!(ch, ' ' | '.' | ':' | '-');
    let (season, code) = if let Some(code) = code.strip_prefix("season") {
        let code = code.trim_start_matches(strip);
        let end = code.find(|ch: char| !ch.is_ascii_digit())?;
        let season = parse_marker_number(&code[..end], 3)?;
        (Some(season), code[end..].trim_start_matches(strip))
    } else {
        (None, code)
    };
    for prefix in ["episode", "ep", "e"] {
        if let Some(number) = code
            .strip_prefix(prefix)
            .and_then(|number| release_number(number.trim_start_matches(strip)))
        {
            return Some((season, number));
        }
    }
    None
}

pub(crate) struct SplitEpisode<'a> {
    pub name: &'a str,
    pub season: u32,
    pub cour: u32,
    pub episode: u32,
}

pub(crate) fn split_episode(file: &str) -> Option<SplitEpisode<'_>> {
    let stem = video_stem(file)?;
    let folded = stem.to_ascii_lowercase();
    for (offset, tag) in folded
        .match_indices(" part ")
        .chain(folded.match_indices(" cour "))
    {
        let (part, marker) = folded[offset + tag.len()..].split_once(' ')?;
        let part = parse_marker_number(part, 2).filter(|part| *part > 0)?;
        let before = &stem[..offset];
        let (name, season) = before.rsplit_once(' ')?;
        let season = season.to_ascii_lowercase();
        let season = parse_marker_number(season.strip_prefix('s').unwrap_or(&season), 3)?;
        let name = name
            .strip_suffix(" Season")
            .or_else(|| name.strip_suffix(" season"))
            .unwrap_or(name);
        let (_, number) = episode_marker(marker)?;
        if is_plain_video_name(name) && season > 0 && number > 0 {
            return Some(SplitEpisode {
                name,
                season,
                cour: part,
                episode: number,
            });
        }
    }
    None
}

pub(crate) struct NamedEdition<'a> {
    pub name: &'a str,
    pub section: &'static str,
    pub numbered_film: Option<(&'a str, u32)>,
}

pub(crate) fn named_edition(file: &str) -> Option<NamedEdition<'_>> {
    let stem = video_stem(file)?;
    let mut words = stem.split_whitespace();
    let (marker, section) = words.find_map(|word| {
        let section = match word
            .trim_matches(['[', ']', '(', ')'])
            .to_ascii_lowercase()
            .as_str()
        {
            "movie" | "film" => "Films",
            "ova" | "oad" | "ona" | "special" | "specials" | "recap" | "bonus" => "Specials",
            "trailer" => "Trailers",
            _ => return None,
        };
        Some((word, section))
    })?;
    let (marker_at, _) = stem.match_indices(marker).find(|(index, _)| {
        let tail = &stem[*index + marker.len()..];
        (*index == 0 || stem[..*index].ends_with(char::is_whitespace))
            && (tail.is_empty() || tail.starts_with(char::is_whitespace))
    })?;
    if marker_at == 0 {
        return None;
    }
    let (before, after) = stem.split_at(marker_at);
    let parent = before.trim_end_matches([' ', '-', ':', '(', '[', '–', '—']);
    let suffix_number = after
        .split_whitespace()
        .nth(1)
        .and_then(|word| parse_marker_number(word.trim_end_matches(['~', ':', '-', '–', '—']), 3));
    // A movie word can be part of the title. Only a numbered release or a
    // named special implies a parent without other provider evidence.
    let numbered = if section == "Films" {
        suffix_number
            .filter(|_| is_plain_video_name(parent))
            .map(|number| (parent, number))
    } else {
        None
    };
    let parent_is_plain = is_plain_video_name(parent)
        || parent
            .split(['-', ':', '–', '—'])
            .all(|name| is_plain_video_name(name.trim()));
    if !parent_is_plain {
        return None;
    }
    let name = stem.split(" @").next()?.trim_end_matches([' ', '~']);
    Some(NamedEdition {
        name,
        section,
        numbered_film: numbered,
    })
}

pub(crate) fn numbered_special(file: &str) -> Option<(&str, Option<u32>, u32)> {
    let stem = video_stem(file)?;
    let (name, code) = stem.rsplit_once(' ')?;
    let name = name.trim_end_matches([' ', '-', ':', '–', '—']);
    if !is_plain_video_name(name) {
        return None;
    }
    let code = code.to_ascii_lowercase();
    let (season, kind) = if let Some(rest) = code.strip_prefix('s') {
        let marker = rest.find(|ch: char| !ch.is_ascii_digit())?;
        (
            Some(parse_marker_number(&rest[..marker], 3)?),
            &rest[marker..],
        )
    } else {
        (None, code.as_str())
    };
    let episode = ["sp", "ova", "oad"].iter().find_map(|prefix| {
        parse_marker_number(kind.strip_prefix(prefix)?, 3).filter(|number| *number > 0)
    })?;
    Some((name, season, episode))
}

pub(crate) fn plain_title(file: &str) -> Option<&str> {
    let name = video_stem(file)?;
    is_plain_video_name(name).then_some(name)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn explicit_bracketed_and_versioned_episodes_reject_reversed_batches() {
        assert_eq!(
            plain_series("[Unknown Fixture Group] Archive Adventure [S02E04v2] [FABC1234].mkv"),
            None,
        );
        assert_eq!(
            plain_series("[SubsPlease] Archive Adventure [S02E04v2] [FABC1234].mkv"),
            Some(("Archive Adventure", 2, 4, true)),
        );
        assert_eq!(
            loose_series("Archive Adventure Ep. 04v2.mkv"),
            Some(("Archive Adventure", None, 4))
        );
        assert!(plain_edition_or_batch("Archive Adventure S02E04-E03.mkv").is_none());
        assert_eq!(
            explicit_release_episode("Café 42 [S02 E04v2] [1080p].mkv"),
            Some(("Café 42", 2, 4)),
        );
        assert!(explicit_release_episode("Café 42 S01E01 S02E04.mkv").is_none());
        assert!(explicit_release_episode("Something 2026.mkv").is_none());
    }

    #[test]
    fn marks_known_releases_without_conflating_ranges_years_and_subtitles() {
        let hint = marked_episode(
            "[Erai-Raws] Archive Adventure GT - 07v2 : Premiere [1080p] [57ABCDEF].mkv",
        )
        .unwrap();
        assert_eq!(hint.name, "Archive Adventure GT");
        assert_eq!(hint.episode, Some(7));
        assert!(hint.anime);
        let batch = marked_episode("Archive Adventure — 02-05.mkv").unwrap();
        assert_eq!(batch.batch, Some(true));
        assert_eq!(batch.episode, None);
        assert!(marked_episode("Archive Adventure - 2021.mkv").is_none());
        assert!(marked_episode("Archive Adventure - 07 - 09.mkv").is_none());
        assert!(marked_episode("[Unknown] Archive Adventure - 03.mkv").is_none());
        assert_eq!(
            marked_episode("Archive Adventure S00E03.mkv")
                .unwrap()
                .edition,
            Some("Specials")
        );
    }

    #[test]
    fn common_release_names_and_caption_hints_delegate_ambiguous_forms() {
        let episode = episode(
            "[SubsPlease] Archive Adventure Beacon S01E012 [1080p].mkv",
            true,
        )
        .unwrap();
        assert_eq!(
            (episode.name, episode.season, episode.episode, episode.anime),
            ("Archive Adventure Beacon", Some(1), Some(12), true)
        );
        let batch = super::episode("Archive Adventure S01E01-E04.mkv", true).unwrap();
        assert_eq!(
            (batch.season, batch.episode, batch.batch),
            (Some(1), None, Some(true))
        );
        assert!(super::episode("Archive Adventure S01E01-S02E04.mkv", true).is_none());
        assert!(super::episode("Blade Runner 2049 S01E02.mkv", true).is_none());
        let caption = caption("Join first\n @ Film : Example Title\r\n").unwrap();
        assert_eq!(caption.first, Some("Join first"));
        assert_eq!(
            caption.named,
            Some(("@ Film : Example Title", "Example Title"))
        );
    }
}

#[cfg(test)]
mod labelled_captions {
    use super::*;

    #[test]
    fn explicit_unicode_caption_titles_resolve_without_guessing_free_text() {
        assert_eq!(
            caption_release("Video.mp4", "Series: বাংলা গল্প S02E03"),
            Some(("বাংলা গল্প".to_owned(), 1, Some(2), Some(3),))
        );
        assert_eq!(
            caption_release("Video.mp4", "Movie: 東京の夜"),
            Some(("東京の夜".to_owned(), 2, None, None,))
        );
        assert!(caption_release("Video.mp4", "東京に来てください").is_none());
        assert!(caption_release("Video.mp4", "Title: 東京 / link").is_none());
    }
}
