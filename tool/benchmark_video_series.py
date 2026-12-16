#!/usr/bin/env python3
"""Synthetic Linux release-ABI benchmark for a 100,000-video Single Series."""
import argparse
import ctypes
from contextlib import closing
import hashlib
import json
import resource
import sqlite3
import statistics
import tempfile
from pathlib import Path
from time import perf_counter

from benchmark_music_query import seed


def rss_mib():
    for line in Path("/proc/self/smaps_rollup").read_text().splitlines():
        if line.startswith("Rss:"):
            return int(line.split()[1]) / 1024
    raise RuntimeError("RSS not available")


def benchmark(core_path, root):
    repository = seed(root, 100_000)
    with closing(sqlite3.connect(repository)) as db:
        db.execute("""
            UPDATE music_track SET body=json_set(body,'$.title',
                printf('Archive Adventure S%02dE%04d',(ordinal-1)/1000+1,(ordinal-1)%1000+1),
                '$.source','Video','$.mime','video/x-matroska',
                '$.date',CASE WHEN ordinal % 13=0 THEN 0 ELSE ordinal END,
                '$.duration_seconds',CASE WHEN ordinal % 11=0 THEN 0 ELSE ordinal % 300 END)
        """)
        db.commit()
        db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    original_size = repository.stat().st_size
    library = ctypes.CDLL(str(core_path.resolve()))
    query = library.auralis_music_query
    query.argtypes = ctypes.c_char_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t)
    query.restype = ctypes.c_void_p
    free = library.auralis_bytes_destroy
    free.argtypes = ctypes.c_void_p, ctypes.c_size_t
    free.restype = None

    def call(operation, **request):
        wire = json.dumps({"operation": operation, **request}).encode()
        length = ctypes.c_size_t()
        pointer = query(bytes(repository), wire, len(wire), ctypes.byref(length))
        if not pointer:
            return None
        try:
            return json.loads(ctypes.string_at(pointer, length.value))
        finally:
            free(pointer, length.value)

    def timed(operation, **request):
        start = perf_counter()
        result = call(operation, **request)
        assert result is not None, (operation, request)
        return result, round((perf_counter() - start) * 1000, 3)

    binding = call("video_binding", chat=-1)
    publication = {"chat": -1, "revision": binding["revision"]}
    assert binding["count"] == 100_000
    prepare = dict(publication, names=["archive adventure"], providers=[])
    before = rss_mib()
    snapshot, cold = timed("video_series_prepare", **prepare)
    prepared = rss_mib()
    assert len(snapshot["editions"]) == 100
    request = dict(publication, ticket=snapshot["ticket"])
    checks = {}
    browse = {}
    adjustments = {
        "-1:99": [64_000, 19],          # Unknown moves to the very beginning.
        "-1:40002": [64_000, 900_000],  # Moves past the deep edition page.
        "-1:40007": [0, 23],           # Wildcard size.
        "-1:999": [1, 1],              # Conflicting size is ignored.
    }
    for edition, offset in ((None, 0), (None, 80_000), (40, 768)):
        for sort in ("title", "artist", "oldest", "newest", "duration", "adjusted"):
            args = dict(request, edition=edition, offset=offset, limit=64,
                        sort=sort if sort != "adjusted" else "duration")
            if sort == "adjusted":
                args["durations"] = adjustments
            samples = [timed("video_series_page", **args) for _ in range(6)]
            result = samples[-1][0]
            assert result["count"] == (1_000 if edition is not None else 100_000)
            assert len(result["rows"]) == 64
            assert [row["id"] for row in result["rows"]] == [row[0] for row in result["presentation"]]
            label = f"{edition}/{offset}/{sort}"
            browse[label] = round(statistics.median(sample[1] for sample in samples[1:]), 3)
            checks[label] = result

    capture = {}
    for edition, offset, sort in ((None, 80_000, "title"), (40, 768, "title"), (None, 80_000, "adjusted")):
        page = checks[f"{edition}/{offset}/{sort}"]
        selected = page["rows"][13]["id"]
        args = dict(request, edition=edition, media=selected, sort=sort)
        if sort == "adjusted":
            args.update(sort="duration", durations=adjustments)
        queue, elapsed = timed("video_series_capture", **args)
        assert queue["selected"] == offset + 13 and queue["count"] == page["count"]
        window, window_ms = timed("queue_window", queue=queue["queue"], offset=offset, limit=128)
        assert window["rows"][:64] == page["rows"]
        capture[f"{edition}/{sort}"] = {"capture": elapsed, "window": window_ms}
        checks[f"queue/{edition}/{sort}"] = window["rows"]

    with closing(sqlite3.connect(repository)) as db:
        assert db.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()[0] == 0
        assert db.execute("PRAGMA quick_check").fetchone() == ("ok",)
    after = rss_mib()
    _, repeat = timed("video_series_prepare", **prepare)
    return {
        "cold_prepare_ms": cold, "repeat_prepare_ms": repeat,
        "retained_after_prepare_mib": round(prepared - before, 2),
        "retained_after_use_mib": round(after - before, 2),
        "peak_process_mib": round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024, 2),
        "browse_warm_median_ms": browse, "playback_ms": capture,
        "db_growth_including_queues_mib": round((repository.stat().st_size - original_size) / 2**20, 2),
        "parity_digest": hashlib.sha256(json.dumps(checks, sort_keys=True).encode()).hexdigest(),
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("core", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="auralis-series-") as folder:
        print(json.dumps(benchmark(args.core, Path(folder)), indent=2))
