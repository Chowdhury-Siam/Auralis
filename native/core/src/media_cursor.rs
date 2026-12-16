//! A consistent, bounded-memory read of a committed Library cache generation.
use crate::snapshot::{MAX_BYTES, SnapshotError, open};
use rusqlite::{Connection, OptionalExtension, Row, params, types::ValueRef};
use std::path::Path;

const MAX_ROWS: usize = 250_000;
const PAGE_ROWS: usize = 512;
const PAGE_BYTES: usize = 4 * 1024 * 1024;

pub struct MediaCursor {
    db: Connection,
    scope: String,
    title: Vec<u8>,
    total: usize,
    next: usize,
}

impl MediaCursor {
    pub fn open(path: &Path, scope: &str, stamp: i64) -> Result<Option<Self>, SnapshotError> {
        if scope.is_empty() || scope.len() > 64 {
            return Err(SnapshotError::Input);
        }
        let db = open(path, false)?;
        db.execute_batch("BEGIN DEFERRED")?;
        let row = db
            .query_row(
                "SELECT title,row_count FROM media_scope WHERE name=?1 AND stamp=?2 AND valid=1",
                params![scope, stamp],
                |row| Ok((row.get::<_, String>(0)?, row.get::<_, usize>(1)?)),
            )
            .optional()?;
        let Some((title, total)) = row else {
            return Ok(None);
        };
        if total > MAX_ROWS || title.len() > MAX_BYTES {
            return Err(SnapshotError::Input);
        }
        Ok(Some(Self {
            db,
            scope: scope.into(),
            title: title.into_bytes(),
            total,
            next: 0,
        }))
    }

    /// A packed page is valid even for a zero-row snapshot. For nonempty
    /// snapshots the caller stops when offset + count is total.
    pub fn page(&mut self) -> Result<Vec<u8>, SnapshotError> {
        let page = self.read_at(self.next, PAGE_ROWS)?;
        self.next += u32::from_le_bytes(page[12..16].try_into().unwrap()) as usize;
        Ok(page)
    }

    /// Read without changing the sequential position, within the same snapshot.
    pub fn read_at(&self, offset: usize, limit: usize) -> Result<Vec<u8>, SnapshotError> {
        if offset > MAX_ROWS || limit > PAGE_ROWS {
            return Err(SnapshotError::Input);
        }
        let offset = offset.min(self.total);
        let mut out = self.header(offset)?;
        if offset == self.total || limit == 0 {
            return Ok(out);
        }
        out.reserve(64 * 1024);
        let mut selected = self.db.prepare_cached(
            "SELECT ordinal,id,title,artist,source,mime,date,size,duration,file,remote,
                    cover,preview,width,height,filename,caption
             FROM media_row WHERE name=?1 AND ordinal>=?2 ORDER BY ordinal LIMIT ?3",
        )?;
        let mut rows = selected.query(params![self.scope, offset, limit])?;
        let mut count = 0;
        while let Some(row) = rows.next()? {
            if count > 0 && out.len() >= PAGE_BYTES {
                break;
            }
            if row.get::<_, usize>(0)? != offset + count || offset + count >= self.total {
                return Err(SnapshotError::Input);
            }
            write_row(&mut out, row)?;
            count += 1;
        }
        if count == 0 {
            return Err(SnapshotError::Input);
        }
        out[12..16].copy_from_slice(&(count as u32).to_le_bytes());
        Ok(out)
    }

    /// Find the first matching row using the persisted media ID index.
    pub fn find(&self, id: &str) -> Result<Option<Vec<u8>>, SnapshotError> {
        if id.is_empty() || id.len() > 512 {
            return Err(SnapshotError::Input);
        }
        let mut statement = self.db.prepare_cached(
            "SELECT ordinal,id,title,artist,source,mime,date,size,duration,file,remote,
                    cover,preview,width,height,filename,caption
             FROM media_row WHERE name=?1 AND id=?2 ORDER BY ordinal LIMIT 1",
        )?;
        let mut rows = statement.query(params![self.scope, id])?;
        let Some(row) = rows.next()? else {
            return Ok(None);
        };
        let offset = row.get::<_, usize>(0)?;
        if offset >= self.total {
            return Err(SnapshotError::Input);
        }
        let mut out = self.header(offset)?;
        write_row(&mut out, row)?;
        out[12..16].copy_from_slice(&1u32.to_le_bytes());
        Ok(Some(out))
    }

    fn header(&self, offset: usize) -> Result<Vec<u8>, SnapshotError> {
        let mut out = Vec::with_capacity(20 + self.title.len());
        write_u32(&mut out, 1);
        write_u32(&mut out, self.total as u32);
        write_u32(&mut out, offset as u32);
        write_u32(&mut out, 0);
        write_string(&mut out, Some(&self.title))?;
        Ok(out)
    }
}

fn write_u32(out: &mut Vec<u8>, value: u32) {
    out.extend_from_slice(&value.to_le_bytes());
}

fn write_string(out: &mut Vec<u8>, bytes: Option<&[u8]>) -> Result<(), SnapshotError> {
    let Some(bytes) = bytes else {
        write_u32(out, u32::MAX);
        return Ok(());
    };
    if bytes.len() > MAX_BYTES || out.len() + bytes.len() > MAX_BYTES {
        return Err(SnapshotError::Input);
    }
    write_u32(out, bytes.len() as u32);
    out.extend_from_slice(bytes);
    Ok(())
}

fn write_row(out: &mut Vec<u8>, row: &Row<'_>) -> Result<(), SnapshotError> {
    let nullable_numbers = [9, 11, 13, 14];
    let mut mask = 0;
    let mut values = [0i64; 4];
    for (bit, column) in nullable_numbers.into_iter().enumerate() {
        if let Some(value) = row.get::<_, Option<i64>>(column)? {
            mask |= 1 << bit;
            values[bit] = value;
        }
    }
    out.push(mask);
    for index in [6, 7, 8] {
        out.extend_from_slice(&row.get::<_, i64>(index)?.to_le_bytes());
    }
    for (bit, value) in values.into_iter().enumerate() {
        if mask & (1 << bit) != 0 {
            out.extend_from_slice(&value.to_le_bytes());
        }
    }
    for index in [1, 2, 3, 4, 5, 10, 12, 15, 16] {
        let text = match row.get_ref(index)? {
            ValueRef::Text(text) => Some(text),
            ValueRef::Null if index > 5 => None,
            _ => return Err(SnapshotError::Input),
        };
        write_string(out, text)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{media_store, snapshot};

    #[test]
    fn cursor_pages_preserve_order_and_reject_old_phase_two_writes() {
        let path =
            std::env::temp_dir().join(format!("auralis-cursor-{}.sqlite", std::process::id()));
        let _ = std::fs::remove_file(&path);
        let rows: Vec<_> = (0..525)
            .map(|i| {
                serde_json::json!({"id":i.to_string(),"title":"fixture","artist":"","source":"",
                "mime":"video/mp4","date":0,"size":10,"duration":0,"file":null})
            })
            .collect();
        let input = serde_json::to_vec(
            &serde_json::json!({"version":1,"title":"Tokyo 東京","tracks":rows}),
        )
        .unwrap();
        media_store::write(&path, "video-1", &input, 42).unwrap();
        assert!(MediaCursor::open(&path, "video-1", 43).unwrap().is_none());
        let mut cursor = MediaCursor::open(&path, "video-1", 42).unwrap().unwrap();
        let u32_at =
            |page: &[u8], at: usize| u32::from_le_bytes(page[at..at + 4].try_into().unwrap());
        let header = cursor.read_at(0, 0).unwrap();
        assert_eq!((u32_at(&header, 4), u32_at(&header, 12)), (525, 0));
        let window = cursor.read_at(523, 32).unwrap();
        assert_eq!((u32_at(&window, 8), u32_at(&window, 12)), (523, 2));
        let found = cursor.find("524").unwrap().unwrap();
        assert_eq!((u32_at(&found, 8), u32_at(&found, 12)), (524, 1));
        assert!(cursor.find("absent").unwrap().is_none());
        assert!(cursor.read_at(0, 513).is_err());
        // A writer can commit while we read the previous generation.
        let newer = br#"{"version":1,"title":"Replaced","tracks":[]}"#;
        media_store::write(&path, "video-1", newer, 42).unwrap();
        let mut updated = MediaCursor::open(&path, "video-1", 42).unwrap().unwrap();
        assert_eq!(u32_at(&updated.page().unwrap(), 4), 0);
        drop(updated);
        assert_eq!(u32_at(&cursor.find("524").unwrap().unwrap(), 8), 524);
        let first = cursor.page().unwrap();
        assert_eq!(
            (u32_at(&first, 4), u32_at(&first, 8), u32_at(&first, 12)),
            (525, 0, 512)
        );
        let last = cursor.page().unwrap();
        assert_eq!((u32_at(&last, 8), u32_at(&last, 12)), (512, 13));
        drop(cursor);
        snapshot::write(&path, "video-1", &input, 42).unwrap();
        assert!(MediaCursor::open(&path, "video-1", 42).unwrap().is_none());
        std::fs::remove_file(path).unwrap();
    }
}
