#!/usr/bin/env python3
"""Exercise the production Music query ABI against a synthetic publication."""
import argparse
import ctypes
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import resource
import sqlite3
import statistics
import tempfile
from threading import Event
from time import perf_counter_ns


def seed(directory, count):
    directory.mkdir(parents=True, exist_ok=True)
    path = directory / "music-history.sqlite3"
    if path.exists():
        raise FileExistsError(path)
    with sqlite3.connect(path) as db:
        db.executescript("""
            PRAGMA user_version=1;
            PRAGMA journal_mode=WAL;
            CREATE TABLE music_channel(
                chat INTEGER PRIMARY KEY, revision INTEGER, published INTEGER,
                published_title TEXT, published_count INTEGER, title TEXT,
                running INTEGER, documents INTEGER, cursor INTEGER, count INTEGER);
            CREATE TABLE music_track(
                chat INTEGER, revision INTEGER, ordinal INTEGER,
                id TEXT, body TEXT, PRIMARY KEY(chat,revision,ordinal),
                UNIQUE(chat,revision,id)) WITHOUT ROWID;
        """)
        db.execute(f"PRAGMA application_id = {0x41554D31}")
        db.execute("INSERT INTO music_channel VALUES(-1,1,1,'Music',?,'Music',0,1,0,?)",
                   (count, count))
        for start in range(1, count + 1, 1000):
            rows = (
                (index, f"-1:{index}", json.dumps({
                    "id": f"-1:{index}",
                    "title": f"Track {index:06}",
                    "artist": f"Artist {index % 700:03}",
                    "source": "Music",
                    "mime": "audio/mpeg",
                    "file": index,
                    "duration_seconds": 120 + (index % 180),
                    "date": index,
                    "size": 64000,
                }))
                for index in range(start, min(start + 1000, count + 1))
            )
            db.executemany("INSERT INTO music_track VALUES(-1,1,?,?,?)", rows)
    return path


def run(db, core_path, queue=False, compare_core=None):
    core = ctypes.CDLL(str(core_path))
    page = core.auralis_music_query
    page.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_size_t,
                     ctypes.POINTER(ctypes.c_size_t))
    page.restype = ctypes.c_void_p
    destroy = core.auralis_bytes_destroy
    destroy.argtypes = (ctypes.c_void_p, ctypes.c_size_t)
    destroy.restype = None
    path = str(db).encode()
    def call(request):
        args = json.dumps(request).encode()
        length = ctypes.c_size_t()
        begin = perf_counter_ns()
        pointer = page(path, args, len(args), ctypes.byref(length))
        native_done = perf_counter_ns()
        assert pointer, request
        try:
            result = json.loads(ctypes.string_at(pointer, length.value))
        finally:
            destroy(pointer, length.value)
        end = perf_counter_ns()
        return result, length.value, (native_done - begin) / 1e6, (end - native_done) / 1e6

    print("View | offset | total median ms | native call median ms | host decode/free median ms | FFI bytes | rows | total")
    cases = (
        ("songs", 0, "title", "", []),
        ("songs", 40000, "title", "", []),
        ("songs", 0, "title", "track 010", []),
        ("artists", 128, "newest", "", []),
        ("favorites", 0, "title", "", [f"-1:{i}" for i in range(1, 100, 3)]),
        ("ordered", 0, "title", "", ["-1:7", "-1:9", "-1:8"]),
    )
    for view, offset, sort, search, ids in cases:
        request = {"channels": [-1], "view": view, "offset": offset, "limit": 64,
                   "search": search, "sort": sort, "ids": ids}
        measurements = [call(request) for _ in range(8)]
        result, size, _, _ = measurements[-1]
        assert result["offset"] == offset and len(result["rows"]) <= 64
        _, _, cold, cold_decode = measurements[0]
        warm = measurements[1:]
        native = statistics.median(sample[2] for sample in warm)
        decode = statistics.median(sample[3] for sample in warm)
        total = statistics.median(sample[2] + sample[3] for sample in warm)
        print(f"{view}{' search' if search else ''} | {offset} | {total:.3f} | {native:.3f}"
              f" | {decode:.3f} | {size} | {len(result['rows'])} | {result['count']}")
        if view == "songs" and offset == 0 and not search:
            print(f"First title request, including any index initialization: {cold + cold_decode:.3f} ms")
    if queue:
        request = {"channels": [-1], "view": "songs", "offset": 0, "limit": 64,
                   "search": "", "sort": "title"}
        result, _, _, _ = call(request)
        request["revision"] = result["revision"]
        snapshot, size, native, decode = call({
            "operation": "queue_create", "query": request, "selected": 0,
            "id": result["rows"][0]["id"],
        })
        assert snapshot["count"] == result["count"]
        queue_id = snapshot["queue"]
        call({"operation": "queue_activate", "queue": queue_id})
        print(f"Complete queue capture: {native + decode:.3f} ms, {size} FFI bytes")
        request = {"operation": "queue_window", "queue": queue_id, "offset": 40000, "limit": 64}
        windows = [call(request) for _ in range(8)]
        assert all(len(window["rows"]) == 64 for window, *_ in windows)
        print(f"Queue page 40000: {statistics.median(n + d for _, _, n, d in windows):.3f} ms"
              f", {windows[-1][1]} FFI bytes")
        if compare_core is not None:
            previous = ctypes.CDLL(str(compare_core))
            old_page = previous.auralis_music_query
            old_page.argtypes = page.argtypes
            old_page.restype = page.restype
            old_destroy = previous.auralis_bytes_destroy
            old_destroy.argtypes = destroy.argtypes
            old_destroy.restype = None
            encoded = json.dumps({"channels": [-1], "view": "songs", "offset": 0,
                                  "limit": 64, "search": "", "sort": "title"}).encode()
            length = ctypes.c_size_t()
            pointer = old_page(path, encoded, len(encoded), ctypes.byref(length))
            assert pointer, "The previous core could not read the upgraded repository"
            try:
                old = json.loads(ctypes.string_at(pointer, length.value))
            finally:
                old_destroy(pointer, length.value)
            assert old == result
            print("Previous core read the upgraded 100,000-row schema and identical first page."
                  if old["count"] == 100_000 else "Previous core read the upgraded schema and identical first page.")
    source = core.auralis_music_repository_page
    source.argtypes = (ctypes.c_char_p, ctypes.c_int64, ctypes.c_int64,
                       ctypes.c_int64, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t))
    source.restype = ctypes.c_void_p

    def source_latency():
        samples = []
        for _ in range(128):
            length = ctypes.c_size_t()
            start = perf_counter_ns()
            data = source(path, -1, 0, 45000, 1, ctypes.byref(length))
            assert data
            destroy(data, length.value)
            samples.append((perf_counter_ns() - start) / 1e6)
        return statistics.median(samples)

    ready = Event()
    request = json.dumps({
        "channels": [-1], "view": "artists", "offset": 128, "limit": 64,
        "search": "", "sort": "newest",
    }).encode()

    def browse():
        for _ in range(3):
            length = ctypes.c_size_t()
            ready.set()
            pointer = page(path, request, len(request), ctypes.byref(length))
            assert pointer
            destroy(pointer, length.value)

    alone = source_latency()
    with ThreadPoolExecutor(max_workers=1) as executor:
        background = executor.submit(browse)
        ready.wait()
        concurrent = source_latency()
        background.result()
    print(f"Source-row lookup median alone/during browse: {alone:.3f}/{concurrent:.3f} ms")
    print(f"Benchmark process peak RSS (KiB): {resource.getrusage(resource.RUSAGE_SELF).ru_maxrss}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("core", type=Path)
    parser.add_argument("rows", type=int, choices=(50_000, 100_000))
    parser.add_argument("--fixture-directory", type=Path,
                        help="Keep the seeded publication for the Flutter integration test")
    parser.add_argument("--queue", action="store_true", help="Exercise v0.1.464 queue capture and paging")
    parser.add_argument("--compare-core", type=Path, help="Read the upgraded fixture using the previous core")
    args = parser.parse_args()
    previous = args.compare_core.resolve() if args.compare_core else None
    if args.fixture_directory is not None:
        run(seed(args.fixture_directory.resolve(), args.rows), args.core.resolve(), args.queue, previous)
    else:
        with tempfile.TemporaryDirectory(prefix="auralis-music-query-") as temp:
            run(seed(Path(temp), args.rows), args.core.resolve(), args.queue, previous)


if __name__ == "__main__":
    main()
