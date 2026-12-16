#!/usr/bin/env python3
"""Check the Phase 11D Video cutover against a synthetic 100,000-row publication."""
import ctypes as C
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import tempfile

from benchmark_music_query import seed

core = C.CDLL(os.environ["AURALIS_CORE_PATH"])
query = core.auralis_music_query
query.argtypes = C.c_char_p, C.c_char_p, C.c_size_t, C.POINTER(C.c_size_t)
query.restype = C.c_void_p
free = core.auralis_bytes_destroy
free.argtypes = C.c_void_p, C.c_size_t
free.restype = None

def call(repository, wire):
    payload = json.dumps(wire).encode()
    size = C.c_size_t()
    data = query(str(repository).encode(), payload, len(payload), C.byref(size))
    assert data, {key: value for key, value in wire.items() if key != "policy"}
    try:
        return json.loads(C.string_at(data, size.value))
    finally:
        free(data, size.value)

def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()

with tempfile.TemporaryDirectory(prefix="auralis-11d-new-video-") as temp:
    folder = Path(temp)
    repository = seed(folder, 100_000)
    with sqlite3.connect(repository) as db:
        db.execute("""
            UPDATE music_track SET body=json_set(body, '$.title',
                CASE WHEN ordinal > 99900 THEN printf('Hidden Valley %d', ordinal-99900)
                     ELSE printf('Archive Adventure S%02dE%03d', (ordinal-1)/1000+1, (ordinal-1)%1000+1) END,
                '$.filename', CASE WHEN ordinal > 99900 THEN printf('Hidden Valley %d.mkv', ordinal-99900)
                     ELSE printf('Archive Adventure S%02dE%03d.mkv', (ordinal-1)/1000+1, (ordinal-1)%1000+1) END,
                '$.source','Video','$.mime','video/x-matroska')
        """)
    projection = folder / "catalogue.sqlite3"
    primary = "auto-" + digest("archive adventure")
    alternate = "auto-" + digest("hidden valley")
    custom = "custom-" + "c" * 32
    single = call(repository, {
        "operation": "video_build_catalogue", "chat": -1, "rules": "a" * 64,
        "force_mixed": False,
        "policy": {
            "single_series": True,
            "edits": {
                "video-catalogue-name:" + digest("-1:" + alternate): "Renamed alternate",
                "video-catalogue-video:" + digest("-1:100000"): custom,
            },
        },
    })
    assert single["count"] == 100_000
    with sqlite3.connect(projection) as db:
        assert db.execute("SELECT count(*) FROM collection_member").fetchone() == (100_000,)
        assert db.execute("SELECT name FROM collection WHERE id=?", (alternate,)).fetchone() == ("Renamed alternate",)
        assert db.execute("SELECT id FROM collection_member WHERE media='-1:100000'").fetchone() == (custom,)

    page = call(repository, {
        "channels": [-1], "revision": [single["revision"]], "offset": 50000,
        "limit": 64, "view": "songs", "sort": "newest", "search": "",
    })
    assert page["count"] == 100_000 and len(page["rows"]) == 64
    ticket = call(repository, {
        "operation": "video_capture_browse", "chat": -1, "revision": single["revision"],
        "media": page["rows"][3]["id"], "position": 50003, "sort": "newest",
    })
    assert ticket["count"] == 100_000 and ticket["selected"] == 50003
    for offset in (49920, 50048):
        window = call(repository, {
            "operation": "queue_window", "queue": ticket["queue"], "offset": offset, "limit": 128,
        })
        assert len(window["rows"]) == 128
        assert window["rows"][0]["date"] == 100_000 - offset

    enriched = call(repository, {
        "operation": "video_build_catalogue", "chat": -1, "rules": "b" * 64,
        "force_mixed": True,
        "policy": {
            "matches": {primary: {"id": "7", "title": "Archive Adventure", "provider": "AniList", "format": "TV"}},
            "aliases": {primary: ["archive adventure", "hidden valley"]},
        },
    })
    assert enriched["revision"] == single["revision"]
    with sqlite3.connect(projection) as db:
        assert db.execute("SELECT count(*) FROM collection").fetchone() == (1,)
        assert db.execute("SELECT count(*) FROM collection_member WHERE id=?", (primary,)).fetchone() == (100_000,)
    bulk = call(repository, {
        "operation": "video_build_catalogue", "chat": -1, "rules": "c" * 64,
        "force_mixed": True,
        "policy": {
            "matches": {primary: {"id": "7", "title": "Archive Adventure", "provider": "AniList", "format": "TV"}},
            "aliases": {primary: ["archive adventure", "hidden valley"]},
            "edits": {
                "video-catalogue-name:" + digest("-1:" + primary): "Renamed provider collection",
                "video-catalogue-video:" + digest("-1:100000"): custom,
                "video-catalogue-video:" + digest("-1:99999"): custom,
            },
        },
    })
    assert bulk["revision"] == enriched["revision"]
    with sqlite3.connect(projection) as db:
        revision = db.execute("SELECT revision FROM catalogue WHERE scope=-1").fetchone()[0]
        assert db.execute("SELECT name FROM collection WHERE id=?", (primary,)).fetchone() == ("Renamed provider collection",)
    browse = core.auralis_catalogue_browse
    browse.argtypes = C.c_char_p, C.c_int64, C.c_char_p, C.c_char_p, C.c_int32, C.POINTER(C.c_size_t)
    browse.restype = C.c_void_p
    size = C.c_size_t()
    lookup = json.dumps({"media_ids": ["-1:100000", "-1:99999", "-1:1", "-1:missing"]}).encode()
    payload = browse(str(projection).encode(), -1, revision.encode(), lookup, 1, C.byref(size))
    assert payload
    try:
        owners = json.loads(C.string_at(payload, size.value))
    finally:
        free(payload, size.value)
    assert owners == {"-1:100000": custom, "-1:99999": custom, "-1:1": primary}
    bad = browse(str(projection).encode(), -1, b"0" * 32, lookup, 1, C.byref(size))
    assert not bad and size.value == 0
    split = "custom-" + "d" * 32
    merged = call(repository, {
        "operation": "video_build_catalogue", "chat": -1, "rules": "d" * 64, "force_mixed": True,
        "policy": {
            "matches": {primary: {"id": "7", "title": "Archive Adventure", "provider": "AniList", "format": "TV"}},
            "aliases": {primary: ["archive adventure", "hidden valley"]},
            "edits": {
                "video-catalogue-merge:" + digest("-1:" + primary): custom,
                "video-catalogue-name:" + digest("-1:" + split): "Split collection",
                "video-catalogue-video:" + digest("-1:99999"): split,
            },
        },
    })
    assert merged["count"] == 100_000
    with sqlite3.connect(projection) as db:
        assert dict(db.execute("SELECT id,count(*) FROM collection_member GROUP BY id")) == {
            custom: 99_999, split: 1,
        }
        assert db.execute("SELECT id FROM collection_member WHERE media='-1:100000'").fetchone() == (custom,)
    print("100,000 Video rows: bounded browse and queue windows, AniList alias reconciliation, provider rename, alias merge, split, batch moves and revision-checked membership.")

