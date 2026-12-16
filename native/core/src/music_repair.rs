//! Reconcile an existing publication incrementally. Telegram supplies the
//! authoritative search pages. We retain IDs for deletion detection and write
//! only changed media bodies to the established live overlay.
use super::{Position, Result, live, open};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use serde_json::Value;
use std::path::Path;

pub(super) const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS music_repair (
    chat INTEGER PRIMARY KEY, generation INTEGER NOT NULL, published INTEGER NOT NULL,
    active INTEGER NOT NULL, floor INTEGER NOT NULL, phase INTEGER NOT NULL,
    cursor INTEGER NOT NULL, after TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS music_repair_seen (
    chat INTEGER NOT NULL, id TEXT NOT NULL, PRIMARY KEY(chat,id)
) WITHOUT ROWID;";

pub(crate) struct Repair {
    db: Connection,
    chat: i64,
    generation: i64,
    published: i64,
    floor: i64,
    phase: i64,
    cursor: i64,
    after: String,
    visited: usize,
    resume: Option<(bool, i64)>,
    wrapped: bool,
}

pub(super) fn cancel(db: &Connection, chat: i64) -> Result<()> {
    db.execute(
        "UPDATE music_repair SET active=0 WHERE chat=?1 AND active",
        [chat],
    )?;
    db.execute("DELETE FROM music_repair_seen WHERE chat=?1", [chat])?;
    Ok(())
}

impl Repair {
    pub fn begin(path: &Path, chat: i64, title: &str) -> Result<Option<Self>> {
        let mut db = open(path, true)?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let published: Option<i64> = tx
            .query_row(
                "SELECT published FROM music_channel WHERE chat=?1 AND published>0
             AND published_title=?2 AND NOT running",
                params![chat, title],
                |r| r.get(0),
            )
            .optional()?;
        let Some(published) = published else {
            return Ok(None);
        };
        // Only the position is reusable. Edits and removals can happen in
        // pages already visited while the broker is offline.
        let resume: Option<(bool, i64)> = tx
            .query_row(
                "SELECT phase=1,cursor FROM music_repair
                 WHERE chat=?1 AND published=?2 AND phase IN (0,1) AND cursor>0",
                params![chat, published],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .optional()?;
        let (documents, cursor) = resume.unwrap_or_default();
        let phase = i64::from(documents);
        let floor = live::align(&tx, chat, published)?;
        let generation = tx.query_row(
            "INSERT INTO music_repair VALUES(?1,1,?2,1,?3,?4,?5,'')
             ON CONFLICT(chat) DO UPDATE SET generation=generation+1,
               published=excluded.published,active=1,floor=excluded.floor,phase=excluded.phase,
               cursor=excluded.cursor,after=''
             RETURNING generation",
            params![chat, published, floor, phase, cursor],
            |r| r.get(0),
        )?;
        tx.execute("DELETE FROM music_repair_seen WHERE chat=?1", [chat])?;
        tx.execute(
            "UPDATE music_live_clock SET stage_floor=?2 WHERE chat=?1",
            params![chat, floor],
        )?;
        tx.commit()?;
        Ok(Some(Self {
            db,
            chat,
            generation,
            published,
            floor,
            phase,
            cursor,
            after: String::new(),
            visited: 0,
            resume,
            wrapped: false,
        }))
    }

    pub fn position(&self) -> Position {
        Position {
            documents: self.phase == 1,
            cursor: self.cursor,
            ..Position::default()
        }
    }

    pub fn is_resuming(&self) -> bool {
        self.resume.is_some()
    }

    pub fn invalidate_cursor(&self) {
        let _ = self.db.execute(
            "UPDATE music_repair SET cursor=0 WHERE chat=?1 AND generation=?2 AND active",
            params![self.chat, self.generation],
        );
    }

    /// Resume the unvisited tail first, then verify the prefix against current
    /// history. Only this pass contributes seen IDs to deletion detection.
    pub fn accept_page(&mut self, cursor: i64, tracks: Vec<Value>) -> Result<bool> {
        let documents = self.phase == 1;
        let anchor = self.resume.filter(|(filter, _)| *filter == documents);
        let wrap = cursor == 0 && anchor.is_some() && !self.wrapped;
        let filter_done =
            !wrap && (cursor == 0 || (self.wrapped && anchor.is_some_and(|(_, id)| cursor <= id)));
        let first_documents = self.resume.is_some_and(|(filter, _)| filter);
        let both_filters_done = filter_done && documents != first_documents;
        let (next_documents, next_cursor) = if filter_done {
            (!documents, 0)
        } else {
            (documents, cursor)
        };
        self.commit(next_documents, next_cursor, both_filters_done, tracks)?;
        self.wrapped = wrap || (self.wrapped && !filter_done);
        Ok(wrap || filter_done)
    }

    pub fn deleting(&self) -> bool {
        self.phase == 2
    }

    pub fn commit(
        &mut self,
        documents: bool,
        cursor: i64,
        done: bool,
        tracks: Vec<Value>,
    ) -> Result<()> {
        let phase = if done { 2 } else { i64::from(documents) };
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        if tx.execute(
            "UPDATE music_repair SET phase=?3,cursor=?4
             WHERE chat=?1 AND generation=?2 AND active AND phase=?5 AND cursor=?6",
            params![
                self.chat,
                self.generation,
                phase,
                cursor,
                self.phase,
                self.cursor
            ],
        )? != 1
        {
            return Err(rusqlite::Error::InvalidQuery);
        }
        let mut fresh = Vec::with_capacity(tracks.len());
        {
            let mut seen = tx.prepare_cached(
                "INSERT INTO music_repair_seen VALUES(?1,?2) ON CONFLICT DO NOTHING",
            )?;
            for track in tracks {
                let id = track["id"].as_str().ok_or(rusqlite::Error::InvalidQuery)?;
                if seen.execute(params![self.chat, id])? != 0 {
                    fresh.push((id.to_owned(), Some(track)));
                }
            }
        }
        let visited = self.visited + fresh.len();
        if visited > super::MAX_ROWS as usize {
            return Err(rusqlite::Error::InvalidQuery);
        }
        live::repair_rows(&tx, self.chat, self.published, self.floor, fresh)?;
        tx.commit()?;
        self.phase = phase;
        self.cursor = cursor;
        self.visited = visited;
        Ok(())
    }

    pub fn remove_missing(&mut self) -> Result<bool> {
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let current: bool = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM music_repair WHERE chat=?1 AND generation=?2
             AND active AND phase=2 AND after=?3)",
            params![self.chat, self.generation, self.after],
            |row| row.get(0),
        )?;
        if !current {
            return Err(rusqlite::Error::InvalidQuery);
        }
        let ids: Vec<String> = {
            let mut stmt = tx.prepare(
                "WITH missing AS (
                   SELECT t.id FROM music_track t
                   WHERE t.chat=?1 AND t.revision=?2 AND t.id>?4
                     AND NOT EXISTS(SELECT 1 FROM music_live l WHERE l.chat=t.chat AND l.id=t.id)
                   UNION ALL
                   SELECT id FROM music_live
                   WHERE chat=?1 AND seq<=?3 AND body IS NOT NULL AND id>?4
                 )
                 SELECT m.id FROM missing m WHERE NOT EXISTS(
                   SELECT 1 FROM music_repair_seen s WHERE s.chat=?1 AND s.id=m.id)
                 ORDER BY m.id LIMIT 128",
            )?;
            stmt.query_map(
                params![self.chat, self.published, self.floor, self.after],
                |row| row.get(0),
            )?
            .collect::<Result<_>>()?
        };
        let done = ids.len() < 128;
        let after = ids.last().cloned().unwrap_or_else(|| self.after.clone());
        live::repair_rows(
            &tx,
            self.chat,
            self.published,
            self.floor,
            ids.into_iter().map(|id| (id, None)),
        )?;
        if done {
            cancel(&tx, self.chat)?;
            tx.execute(
                "UPDATE music_live_clock SET stage_floor=0 WHERE chat=?1",
                [self.chat],
            )?;
        } else {
            tx.execute(
                "UPDATE music_repair SET after=?2 WHERE chat=?1",
                params![self.chat, after],
            )?;
        }
        tx.commit()?;
        self.after = after;
        Ok(done)
    }
}

impl Drop for Repair {
    fn drop(&mut self) {
        if let Ok(tx) = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)
        {
            let cleared = tx.execute(
                "UPDATE music_repair SET active=0 WHERE chat=?1 AND generation=?2 AND active",
                params![self.chat, self.generation],
            );
            if matches!(cleared, Ok(1)) {
                let _ = tx.execute("DELETE FROM music_repair_seen WHERE chat=?1", [self.chat]);
            }
            let _ = tx.commit();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::music_repository::{Live, Stage, page};
    use serde_json::json;

    #[test]
    fn repair_applies_edits_and_deletions_without_replacing_the_publication() {
        let dir = std::env::temp_dir().join(format!("auralis-repair-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("library.sqlite3");
        let track = |id, title| json!({"id":format!("-10:{id}"),"title":title});
        let mut stage = Stage::begin(&path, -10, "Music", false).unwrap();
        stage
            .commit(
                true,
                0,
                true,
                (1..=300).map(|id| track(id, "Original")).collect(),
            )
            .unwrap();
        drop(stage);

        let mut repair = Repair::begin(&path, -10, "Music").unwrap().unwrap();
        let base = repair.published;
        // Newer events during the reply cycle win even over a stale search response.
        let mut live = Live::open(&path).unwrap();
        live.update(
            "updateDeleteMessages",
            br#"{"chat_id":-10,"message_ids":[2],"is_permanent":true}"#,
        )
        .unwrap();
        live.update("updateNewMessage", br#"{"message":{"id":301,"chat_id":-10,"date":1,
          "content":{"@type":"messageAudio","audio":{"title":"Live addition","audio":{"id":12}}}}}"#).unwrap();

        repair
            .commit(false, 9, false, vec![track(1, "Edited"), track(2, "Stale")])
            .unwrap();
        let partial = page(&path, -10, 0, 0, 1).unwrap().unwrap();
        assert!(partial.tracks[0].get().contains("Edited"));
        assert_eq!(partial.count, 300);
        repair.commit(true, 0, false, vec![]).unwrap();
        repair
            .commit(
                true,
                0,
                true,
                vec![track(1, "Duplicate"), track(302, "New from history")],
            )
            .unwrap();
        assert!(!repair.remove_missing().unwrap());
        assert!(!repair.remove_missing().unwrap());
        assert!(repair.remove_missing().unwrap());
        let visible = page(&path, -10, 0, 0, 32).unwrap().unwrap();
        assert_eq!(visible.count, 3);
        assert_eq!(visible.revision / live::STRIDE, base);
        assert!(
            visible
                .tracks
                .iter()
                .any(|r| r.get().contains("Live addition"))
        );
        assert!(
            visible
                .tracks
                .iter()
                .any(|r| r.get().contains("New from history"))
        );
        assert!(!visible.tracks.iter().any(|r| r.get().contains("Duplicate")));

        let mut first = Repair::begin(&path, -10, "Music").unwrap().unwrap();
        let mut second = Repair::begin(&path, -10, "Music").unwrap().unwrap();
        assert!(first.commit(true, 0, true, vec![]).is_err());
        drop(first);
        assert!(second.commit(true, 0, true, vec![]).is_ok());
        drop((repair, second, live));
        std::fs::remove_dir_all(dir).unwrap();
    }
}
