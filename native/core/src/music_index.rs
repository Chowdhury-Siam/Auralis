//! Derived indexes are disposable and keyed to the immutable base publication.
//! The source tables remain readable and writable by older Auralis releases.
use super::{Publication, Result};
use rusqlite::{Connection, Transaction, params};
use std::path::Path;

pub(super) const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS music_index_revision(
    chat INTEGER PRIMARY KEY, published INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS music_index(
    chat INTEGER NOT NULL, ordinal INTEGER NOT NULL, id TEXT NOT NULL,
    title_key BLOB NOT NULL, artist_key BLOB NOT NULL, date INTEGER, duration INTEGER,
    search TEXT NOT NULL, artist TEXT NOT NULL, album TEXT NOT NULL,
    PRIMARY KEY(chat,ordinal)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS music_title ON music_index(chat,title_key,id);
CREATE INDEX IF NOT EXISTS music_artist_title ON music_index(chat,artist_key,title_key,id);
CREATE INDEX IF NOT EXISTS music_newest ON music_index(chat,date DESC,title_key,id);
CREATE INDEX IF NOT EXISTS music_oldest ON music_index(chat,date,title_key,id);
CREATE INDEX IF NOT EXISTS music_duration ON music_index(chat,duration,title_key,id);
CREATE VIRTUAL TABLE IF NOT EXISTS music_search USING fts5(
    search, chat UNINDEXED, ordinal UNINDEXED, tokenize='trigram case_sensitive 1'
);
CREATE TABLE IF NOT EXISTS music_group(
    chat INTEGER NOT NULL, kind INTEGER NOT NULL, key TEXT NOT NULL, name TEXT NOT NULL,
    count INTEGER NOT NULL, latest INTEGER, earliest INTEGER, duration INTEGER,
    PRIMARY KEY(chat,kind,key)
) WITHOUT ROWID;";

pub(super) fn current(db: &Connection, chat: i64, published: i64) -> Result<bool> {
    let exists: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE name='music_search')",
        [],
        |row| row.get(0),
    )?;
    if !exists {
        return Ok(false);
    }
    db.query_row(
        "SELECT EXISTS(SELECT 1 FROM music_index_revision WHERE chat=?1 AND published=?2)",
        params![chat, published],
        |row| row.get(0),
    )
}

fn project(tx: &Transaction<'_>, publication: &Publication) -> Result<()> {
    let values = params![publication.chat, publication.published];
    tx.execute("DELETE FROM music_index WHERE chat=?1", [publication.chat])?;
    tx.execute("DELETE FROM music_group WHERE chat=?1", [publication.chat])?;
    tx.execute("DELETE FROM music_search WHERE chat=?1", [publication.chat])?;
    tx.execute(
        "INSERT INTO music_index
         SELECT chat, ordinal, id,
           music_key(coalesce(body ->> 'title','')),
           music_key(coalesce(body ->> 'artist','')),
           nullif(body ->> 'date',0),nullif(body ->> 'duration_seconds',0),
           music_fold(coalesce(body ->> 'title','')||' '||coalesce(body ->> 'artist','')||' '||coalesce(body ->> 'source','')),
           coalesce(nullif(music_trim(coalesce(body ->> 'artist','')),''),'Unknown artist'),
           music_trim(coalesce(body ->> 'album',''))
         FROM music_track WHERE chat=?1 AND revision=?2 AND ordinal>0",
        values,
    )?;
    tx.execute(
        "INSERT INTO music_search(search,chat,ordinal)
         SELECT search,chat,ordinal FROM music_index WHERE chat=?1",
        [publication.chat],
    )?;
    tx.execute(
        "INSERT INTO music_group
         WITH names AS (
            SELECT 0 kind,artist name,ordinal,date,duration FROM music_index WHERE chat=?1
            UNION ALL
            SELECT 1,album,ordinal,date,duration FROM music_index WHERE chat=?1 AND album<>''
         )
         SELECT ?1,kind,music_fold(name),substr(min(printf('%016x',ordinal)||name),17),
           count(*),max(date),min(date),sum(duration)
         FROM names GROUP BY kind,music_fold(name)",
        [publication.chat],
    )?;
    tx.execute(
        "INSERT INTO music_index_revision VALUES(?1,?2)
         ON CONFLICT(chat) DO UPDATE SET published=excluded.published",
        values,
    )?;
    Ok(())
}

pub(super) fn prepare(path: &Path, chat: i64) -> Result<()> {
    let mut db = super::open(path, true)?;
    super::query::register_keys(&db)?;
    let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
    if let Some(publication) = Publication::open(&tx, chat)?
        && !current(&tx, chat, publication.published)?
    {
        project(&tx, &publication)?;
    }
    tx.commit()
}
