use memchr::memmem::Finder;

pub const MAX_ROWS: usize = 250_000;
pub const MAX_TEXT: usize = 32 * 1024 * 1024;

/// Owns immutable search strings in input order. Callers can share it across threads.
pub struct SearchIndex {
    text: Box<[u8]>,
    ends: Box<[u32]>,
}

impl SearchIndex {
    pub fn new(text: &[u8], ends: &[u32]) -> Option<Self> {
        let mut previous = 0;
        if text.len() > MAX_TEXT
            || ends.len() > MAX_ROWS
            || ends.last().copied().unwrap_or(0) as usize != text.len()
            || ends.iter().any(|&end| {
                let invalid = end < previous || end as usize > text.len();
                previous = end;
                invalid
            })
        {
            return None;
        }
        Some(Self {
            text: text.into(),
            ends: ends.into(),
        })
    }

    pub fn len(&self) -> usize {
        self.ends.len()
    }

    pub fn is_empty(&self) -> bool {
        self.ends.is_empty()
    }

    pub fn matching(&self, query: &[u8], output: &mut [u32]) -> Option<usize> {
        if output.len() < self.len() {
            return None;
        }
        let finder = Finder::new(query);
        let mut start = 0;
        let mut count = 0;
        for (row, &end) in self.ends.iter().enumerate() {
            let end = end as usize;
            if finder.find(&self.text[start..end]).is_some() {
                output[count] = row as u32;
                count += 1;
            }
            start = end;
        }
        Some(count)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn matches_rows_in_order_without_crossing_boundaries() {
        let rows = ["", "a café", "東京 🎵", "🎵", "a"];
        let mut text = Vec::new();
        let mut ends = Vec::new();
        for row in rows {
            text.extend_from_slice(row.as_bytes());
            ends.push(text.len() as u32);
        }
        let index = SearchIndex::new(&text, &ends).unwrap();
        let mut output = [0; 5];
        assert_eq!(index.matching("🎵".as_bytes(), &mut output), Some(2));
        assert_eq!(&output[..2], &[2, 3]);
        assert_eq!(index.matching("fé東".as_bytes(), &mut output), Some(0));
        assert_eq!(index.matching(b"", &mut output), Some(5));
        assert_eq!(index.matching(b"a", &mut output[..4]), None);
        assert!(SearchIndex::new(b"abc", &[2, 1, 3]).is_none());
        assert!(SearchIndex::new(b"abc", &[4, 3]).is_none());
    }
}
