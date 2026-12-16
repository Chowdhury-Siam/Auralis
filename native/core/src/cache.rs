//! Durable storage and disk accounting for reconstructible cache entries.
use rusqlite::{Connection, params};
use std::{
    fs::{self, File, OpenOptions},
    io::{self, Read, Write},
    path::Path,
    sync::atomic::{AtomicU64, Ordering},
    time::{Duration, SystemTime, UNIX_EPOCH},
};

const MAX_ENTRIES: usize = 150_000;
pub const MAX_OBJECT: usize = 16 * 1024 * 1024;
static TEMP_ID: AtomicU64 = AtomicU64::new(0);

pub fn read(path: &Path, limit: usize) -> io::Result<Option<Vec<u8>>> {
    if limit > MAX_OBJECT {
        return Ok(None);
    }
    let Ok(file) = File::open(path) else {
        return Ok(None);
    };
    let stat = file.metadata()?;
    if !stat.is_file() || stat.len() > limit as u64 {
        return Ok(None);
    }
    let mut bytes = Vec::with_capacity(stat.len() as usize);
    file.take(limit as u64 + 1).read_to_end(&mut bytes)?;
    Ok((bytes.len() <= limit).then_some(bytes))
}

pub fn write(path: &Path, bytes: &[u8]) -> io::Result<()> {
    if bytes.len() > MAX_OBJECT {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "cache object too large",
        ));
    }
    let directory = path.parent().ok_or(io::ErrorKind::InvalidInput)?;
    fs::create_dir_all(directory)?;
    let serial = TEMP_ID.fetch_add(1, Ordering::Relaxed);
    let temp = directory.join(format!(
        ".auralis-cache-{}-{}-{serial}.tmp",
        std::process::id(),
        epoch_now(),
    ));
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temp)?;
    let committed = file.write_all(bytes).and_then(|()| file.sync_all());
    drop(file);
    let committed = committed.and_then(|()| fs::rename(&temp, path));
    if committed.is_err() {
        let _ = fs::remove_file(&temp);
    }
    committed
}

fn epoch_now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

#[derive(Clone, Copy)]
pub enum Kind {
    Artwork,
    Provider,
    TelegramArtwork,
}

impl Kind {
    pub fn from_abi(kind: u32) -> Option<Self> {
        match kind {
            0 => Some(Self::Artwork),
            1 => Some(Self::Provider),
            2 => Some(Self::TelegramArtwork),
            _ => None,
        }
    }

    fn accepts(self, name: &str) -> bool {
        let hex = |text: &str| {
            text.len() == 64
                && text
                    .bytes()
                    .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c))
        };
        match self {
            Self::Artwork => name.strip_suffix(".img").is_some_and(hex),
            Self::TelegramArtwork => name
                .strip_suffix(".art")
                .or_else(|| name.strip_suffix(".art-checked"))
                .is_some_and(hex),
            Self::Provider => {
                let Some(key) = name.strip_suffix(".json") else {
                    return false;
                };
                ["search-", "details-", "catalogue-cover-", "video-cover-"]
                    .into_iter()
                    .any(|prefix| key.strip_prefix(prefix).is_some_and(hex))
                    || key.strip_prefix("anime-editions-").is_some_and(|id| {
                        !id.is_empty() && id.len() <= 16 && id.bytes().all(|b| b.is_ascii_digit())
                    })
            }
        }
    }
}

fn modified(stat: &fs::Metadata) -> u64 {
    stat.modified()
        .ok()
        .and_then(|date| date.duration_since(UNIX_EPOCH).ok())
        .map_or(0, |time| time.as_secs())
}

/// Rebuild the disk index from existing files while honoring recent hits from
/// the host. Only recognized, reconstructible filenames can be evicted.
pub fn trim(
    directory: &Path,
    kind: Kind,
    budget: u64,
    touched: &[String],
) -> Result<usize, Box<dyn std::error::Error>> {
    let Ok(files) = fs::read_dir(directory) else {
        return Ok(0);
    };
    let mut entries = Vec::new();
    let now = epoch_now();
    for item in files {
        let Ok(item) = item else { continue };
        let Some(name) = item.file_name().to_str().map(str::to_owned) else {
            continue;
        };
        if !item.file_type().is_ok_and(|kind| kind.is_file()) {
            continue;
        }
        let Ok(stat) = item.metadata() else { continue };
        if name.starts_with(".auralis-cache-")
            && name.ends_with(".tmp")
            && now.saturating_sub(modified(&stat)) > 86_400
        {
            let _ = fs::remove_file(item.path());
        }
        if kind.accepts(&name) {
            entries.push((name, modified(&stat), stat.len()));
            if entries.len() > MAX_ENTRIES {
                return Ok(0);
            }
        }
    }
    let index = directory.join(".auralis-cache-index.sqlite3");
    if !index.exists()
        && entries.len() < 32
        && entries
            .iter()
            .fold(0u64, |total, (_, _, size)| total.saturating_add(*size))
            <= budget
    {
        return Ok(0);
    }
    let mut db = Connection::open(index)?;
    db.busy_timeout(Duration::from_millis(100))?;
    let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
    tx.execute_batch(
        "CREATE TABLE IF NOT EXISTS cache_entry(
           name TEXT PRIMARY KEY, size INTEGER NOT NULL, modified INTEGER NOT NULL,
           touched INTEGER NOT NULL, present INTEGER NOT NULL
         ) WITHOUT ROWID;
         UPDATE cache_entry SET present=0;",
    )?;
    {
        let mut upsert = tx.prepare(
            "INSERT INTO cache_entry VALUES(?1,?2,?3,?3,1)
             ON CONFLICT(name) DO UPDATE SET size=excluded.size, modified=excluded.modified,
             touched=max(cache_entry.touched,excluded.touched),present=1",
        )?;
        for (name, stamp, size) in &entries {
            upsert.execute(params![name, *size as i64, *stamp as i64])?;
        }
    }
    tx.execute("DELETE FROM cache_entry WHERE present=0", [])?;
    {
        let mut touch =
            tx.prepare("UPDATE cache_entry SET touched=max(touched,?2) WHERE name=?1")?;
        for key in touched.iter().filter(|key| kind.accepts(key)) {
            touch.execute(params![key, now as i64])?;
        }
    }
    let ordered = {
        let mut select = tx.prepare(
            "SELECT name,size,modified FROM cache_entry ORDER BY touched DESC, modified DESC, name",
        )?;
        select
            .query_map([], |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, u64>(1)?,
                    row.get::<_, u64>(2)?,
                ))
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?
    };
    let mut sum = ordered
        .iter()
        .fold(0u64, |total, (_, size, _)| total.saturating_add(*size));
    let touched: std::collections::HashSet<_> = touched.iter().collect();
    let mut removed = 0;
    for (name, size, stamp) in ordered.into_iter().rev() {
        if sum <= budget {
            break;
        }
        // Exclude current hits and brand-new writes since a Flutter decoder may
        // still be opening the file it was just given.
        if touched.contains(&name) || now.saturating_sub(stamp) < 2 {
            continue;
        }
        let path = directory.join(&name);
        if fs::symlink_metadata(&path)
            .is_ok_and(|stat| stat.is_file() && stat.len() == size && modified(&stat) == stamp)
            && fs::remove_file(&path).is_ok()
        {
            tx.execute("DELETE FROM cache_entry WHERE name=?1", [name])?;
            sum = sum.saturating_sub(size);
            removed += 1;
        }
    }
    tx.commit()?;
    Ok(removed)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn write_is_atomic_and_managed_artwork_never_touches_user_data() {
        let dir = std::env::temp_dir().join(format!("auralis-cache-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let art = dir.join(format!("{}.img", "a".repeat(64)));
        let user = dir.join("channel-42.json");
        write(&art, &[1, 2, 3]).unwrap();
        write(&user, &[9, 8]).unwrap();
        let file = File::options().write(true).open(&art).unwrap();
        file.set_modified(UNIX_EPOCH + Duration::from_secs(10))
            .unwrap();
        drop(file);
        assert_eq!(read(&art, 2).unwrap(), None);
        assert_eq!(read(&art, 3).unwrap(), Some(vec![1, 2, 3]));
        assert_eq!(trim(&dir, Kind::Artwork, 1, &[]).unwrap(), 1);
        assert!(user.exists());
        assert!(!art.exists());
        fs::remove_dir_all(dir).unwrap();
    }
}
