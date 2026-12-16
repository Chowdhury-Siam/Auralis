#!/usr/bin/env python3
"""Verify native Music, On Device and managed downloads with synthetic fixtures."""
import argparse
import ctypes as c
from contextlib import closing
import hashlib
import json
import shutil
import sqlite3
import tempfile
import wave
from pathlib import Path
from time import perf_counter

from benchmark_music_query import seed


class Core:
    def __init__(self, path):
        self.dll = c.CDLL(str(path.resolve()))
        self.free = self.dll.auralis_bytes_destroy
        self.free.argtypes = c.c_void_p, c.c_size_t
        self.free.restype = None

    def request(self, symbol, path, request):
        send = getattr(self.dll, symbol)
        send.argtypes = c.c_char_p, c.c_char_p, c.c_size_t, c.POINTER(c.c_size_t)
        send.restype = c.c_void_p
        body = json.dumps(request).encode()
        count = c.c_size_t()
        pointer = send(bytes(path), body, len(body), c.byref(count))
        if not pointer:
            return None
        try:
            return json.loads(c.string_at(pointer, count.value))
        finally:
            self.free(pointer, count.value)


def music(core, root):
    path = seed(root, 100_000)
    with closing(sqlite3.connect(path)) as db:
        db.execute("""UPDATE music_track SET body=json_set(body,'$.album',
                       printf('Record %03d',ordinal % 100))""")
        db.commit()

    def call(**wire):
        return core.request("auralis_music_query", path, wire)

    def query(view="songs", sort="title", **overrides):
        return dict(channels=[-1], view=view, sort=sort, search="", limit=64, offset=0) | overrides

    def browse(**wire):
        result = call(**wire)
        assert result is not None and len(result["rows"]) <= 64, wire
        return result

    examples = [
        (query(), 100_000, "-1:1"), (query(sort="newest"), 100_000, "-1:100000"),
        (query(sort="oldest"), 100_000, "-1:1"),
        (query(sort="artist"), 100_000, "-1:700"),
        (query(sort="duration"), 100_000, "-1:180"),
        (query(sort="most_played", plays={"-1:99997": 18}), 100_000, "-1:99997"),
        (query(search="track 010"), 1_000, "-1:10000"),
        (query(artist="artist 007", album="record 007"), 143, "-1:7"),
        (query(view="favorites", ids=["-1:8", "-1:7"]), 2, "-1:7"),
        (query(view="ordered", ids=["-1:8", "-1:7", "-1:8"]), 3, "-1:8"),
    ]
    for wire, expected_count, first in examples:
        page = browse(**wire)
        assert (page["count"], page["rows"][0]["id"]) == (expected_count, first), wire
    assert browse(**query(view="artists"))["count"] == 700
    assert browse(**query(view="albums"))["count"] == 100
    by_artist = browse(**query(view="albums", search="artist 001", limit=5))
    assert by_artist["count"] == 1 and by_artist["rows"][0]["name"] == "Record 001"
    mix = browse(**query(view="mix", mix_seed=77, ids=["-1:7"]))
    assert mix["count"] == 100_000 and mix["familiar"]
    assert all(row["artist"] == "Artist 007" for row in mix["rows"][:8])
    assert browse(**query(view="mix", mix_seed=77, ids=["-1:7"])) == mix
    deep = query(offset=80_000)
    page = browse(**deep)
    chosen = page["rows"][5]["id"]
    queue = call(operation="queue_create", query=deep | {"revision": page["revision"]},
                 selected=80_005, id=chosen)
    assert queue and queue["count"] == 100_000 and queue["selected"] == 80_005
    window = call(operation="queue_window", queue=queue["queue"], offset=80_000, limit=128)
    assert window["rows"][:64] == page["rows"]
    print("Music: six views, six sorts, artist and album filters, deterministic Mix, queue at offset 80000")


def stored_media(core, root, device):
    root.mkdir()
    media = root / "media"
    if device:
        media.mkdir()
        with wave.open(str(media / "Track 00000.wav"), "wb") as audio:
            audio.setparams((1, 1, 8000, 8000, "NONE", "not compressed"))
            audio.writeframes(bytes(8000))

    def call(**request):
        result = core.request("auralis_offline_index", root,
                              {"op": "device", "request": request} if device else request)
        assert result is not None, request
        return result

    selected = {}
    for video in (False, True):
        for index in range(50_000):
            title = f"{'Video' if video else 'Track'} {index:05}"
            if device:
                path = media / (title + (".mkv" if video else ".wav"))
                if path.exists():
                    continue
                path.write_bytes(b"fixture")
            else:
                kind = "video" if video else "music"
                media_id = f"-1:{index + 1}"
                path = root / hashlib.sha256(f"{kind}:{media_id}".encode()).hexdigest()
                path.mkdir()
                (path / "media").write_bytes(b"fixture")
                (path / "track.json").write_text(json.dumps(dict(
                    video=video, id=media_id, title=title, artist="", source="Fixture",
                    mime="video/x-matroska" if video else "audio/wav",
                    size=7, duration=1000, date=1,
                )))
            if index == 40_005:
                selected[video] = path
    start = perf_counter()
    if device:
        call(op="set_folder", path=str(media))
    else:
        assert call(op="refresh")["queues"]
    if device:
        first = call(op="page", video=False, offset=0, limit=1)
        assert first["rows"][0]["duration"] == 1000
    for video in (False, True):
        page = call(op="page", video=video, offset=40_000, limit=64)
        assert page["count"] == 50_000 and len(page["rows"]) == 64
        revision = page["revision"]
        track = page["rows"][5]
        queue = call(op="capture", video=video, revision=revision, id=track["id"])
        assert queue["count"] == 50_000 and queue["selected"] == 40_005
        command = dict(operation="queue_window", queue=queue["queue"], offset=40_000, limit=128)
        window = call(op="queue", command=command)
        assert window["rows"][:64] == page["rows"]
        if device:
            selected[video].unlink()
            call(op="reconcile_files", folder=str(media), paths=[str(selected[video])])
        else:
            shutil.rmtree(selected[video])
            call(op="update", video=video, id=track["id"])
        stale = call(op="page", video=video, offset=40_000, limit=64, revision=revision)
        assert stale == {"stale": True}
        assert call(op="queue", command=command) == window
        assert call(op="page", video=video, offset=0, limit=0)["count"] == 49_999
    print(f"{'On Device' if device else 'Managed downloads'}: {perf_counter() - start:.2f}s "
          "for 100,000-file index, browse, queue capture and incremental removal")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("core", type=Path)
    parser.add_argument("section", choices=["all", "music", "device", "downloads"], default="all", nargs="?")
    args = parser.parse_args()
    core = Core(args.core)
    with tempfile.TemporaryDirectory(prefix="auralis-11d-native-scale-") as temp:
        root = Path(temp)
        if args.section in ("all", "music"):
            music(core, root / "music")
        if args.section in ("all", "device"):
            stored_media(core, root / "device", True)
        if args.section in ("all", "downloads"):
            stored_media(core, root / "downloads", False)
