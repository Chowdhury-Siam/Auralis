//! Provider-independent scoring after the host normalizes title text.
use serde::Deserialize;
use std::collections::HashSet;

#[derive(Deserialize)]
pub struct Candidate<'a> {
    #[serde(borrow)]
    query: std::borrow::Cow<'a, str>,
    year: Option<u32>,
    aliases: Vec<String>,
}

fn words(value: &str) -> impl Iterator<Item = (usize, &str)> {
    value
        .split(|c: char| !c.is_ascii_alphanumeric() && c != '_')
        .filter(|word| !word.is_empty())
        .map(|word| (word.as_ptr() as usize - value.as_ptr() as usize, word))
}

fn digits(value: &str) -> bool {
    value.bytes().all(|byte| byte.is_ascii_digit())
}

fn year(value: &str) -> bool {
    value.len() == 4 && digits(value) && matches!(&value[..2], "19" | "20")
}

fn first_season(value: &str) -> Vec<(usize, usize)> {
    words(value)
        .filter_map(|(at, word)| {
            let end = at + "season 1".len();
            if word == "season"
                && value.get(at..end) == Some("season 1")
                && !value
                    .as_bytes()
                    .get(end)
                    .is_some_and(|b| b.is_ascii_alphanumeric() || *b == b'_')
            {
                Some((at, end))
            } else {
                None
            }
        })
        .collect()
}

fn comparable(value: &str, skip: &[(usize, usize)]) -> String {
    let mut cleaned = value.to_owned();
    for &(start, end) in skip.iter().rev() {
        cleaned.replace_range(start..end, "");
    }
    let mut result = String::new();
    let mut at = 0;
    for (start, word) in words(&cleaned) {
        if matches!(word, "season" | "part") || year(word) {
            result.push_str(&cleaned[at..start]);
            at = start + word.len();
        }
    }
    result.push_str(&cleaned[at..]);
    result.split_whitespace().collect::<Vec<_>>().join(" ")
}

pub(crate) fn score_names(query: &str, year: Option<u32>, aliases: Vec<String>) -> f64 {
    score(&Candidate {
        query: std::borrow::Cow::Borrowed(query),
        year,
        aliases,
    })
}

pub fn score(candidate: &Candidate<'_>) -> f64 {
    let query = &candidate.query;
    if query.is_empty() {
        return 0.0;
    }
    let source_year = words(query).map(|(_, word)| word).find(|word| year(word));
    let candidate_year = candidate.year.map(|year| year.to_string());
    let numbers: HashSet<_> = words(query)
        .map(|(_, word)| word)
        .filter(|word| digits(word) && Some(*word) != source_year)
        .collect();
    let implicit_first = first_season(query);
    let clean = comparable(query, &[]);
    let first = (!implicit_first.is_empty()).then(|| comparable(query, &implicit_first));
    let mut best: f64 = 0.0;
    for alias in candidate.aliases.iter().filter(|value| !value.is_empty()) {
        if alias == query {
            return 1.0;
        }
        if let (Some(year), Some(candidate)) = (source_year, candidate_year.as_deref()) {
            if year != candidate {
                continue;
            }
        }
        let name_numbers: HashSet<_> = words(alias)
            .map(|(_, word)| word)
            .filter(|word| digits(word) && Some(*word) != candidate_year.as_deref())
            .collect();
        let first_release = name_numbers.is_empty() && first.is_some();
        let remaining = numbers
            .iter()
            .copied()
            .filter(|&number| !(first_release && number == "1"));
        if remaining
            .clone()
            .any(|number| !name_numbers.contains(number))
        {
            continue;
        }
        let query = if first_release {
            first.as_deref().unwrap_or(&clean)
        } else {
            &clean
        };
        let name = comparable(alias, &[]);
        let mut value = if query == name {
            1.0
        } else {
            let a: HashSet<_> = query.split(' ').collect();
            let b: HashSet<_> = name.split(' ').collect();
            let initials = name
                .split(' ')
                .filter_map(|word| word.encode_utf16().next());
            if !query.contains(' ')
                && query.encode_utf16().count() >= 3
                && query.encode_utf16().eq(initials)
            {
                0.9
            } else {
                (2 * a.intersection(&b).count()) as f64 / (a.len() + b.len()) as f64
            }
        };
        if remaining.count() == 0 && !name_numbers.is_empty() {
            value *= 0.75;
        }
        best = best.max(value);
    }
    best
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn exact_aliases_implicit_first_year_and_sequels_are_distinct() {
        let eval = |query, alias: &str, year| {
            score(&Candidate {
                query: std::borrow::Cow::Borrowed(query),
                aliases: vec![alias.into()],
                year,
            })
        };
        assert_eq!(eval("sample season 1", "sample", None), 1.0);
        assert_eq!(eval("sample season 2", "sample", None), 0.0);
        assert_eq!(eval("sample", "sample season 2", None), 0.5);
        assert_eq!(eval("sample 2024", "sample", Some(2023)), 0.0);
        assert_eq!(eval("sct", "some classic title", None), 0.9);
        assert_eq!(eval("東京 2", "東京", None), 0.0);
    }
}
