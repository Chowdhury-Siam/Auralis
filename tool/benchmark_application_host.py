#!/usr/bin/env python3
"""Measure the release application ABI end-to-end with an offline fixture."""

import argparse
import ctypes
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import statistics
import tempfile
from threading import Barrier
import time


class Application:
    def __init__(self, library, database):
        self.core = ctypes.CDLL(str(library))
        for name, prefix in [("open", []), ("command", [ctypes.c_uint64]),
                             ("query", [ctypes.c_uint64])]:
            function = getattr(self.core, f"auralis_app_{name}")
            function.argtypes = prefix + [
                ctypes.c_char_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t)
            ]
            function.restype = ctypes.c_void_p
        self.core.auralis_app_close.argtypes = [ctypes.c_uint64]
        self.core.auralis_app_close.restype = ctypes.c_int
        self.core.auralis_bytes_destroy.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
        self.core.auralis_bytes_destroy.restype = None
        opened = self.call("open", {"storage": database, "account": "bench"})
        self.address = opened["handle"]
        self.generation = opened["generation"]

    def call(self, name, request):
        encoded = json.dumps(request, separators=(",", ":")).encode()
        size = ctypes.c_size_t()
        prefix = [] if name == "open" else [self.address]
        pointer = getattr(self.core, f"auralis_app_{name}")(
            *prefix, encoded, len(encoded), ctypes.byref(size)
        )
        if not pointer:
            raise RuntimeError("Missing application response")
        try:
            reply = json.loads(ctypes.string_at(pointer, size.value))
            if not reply["ok"]:
                raise RuntimeError(reply["error"])
            return reply["value"]
        finally:
            self.core.auralis_bytes_destroy(pointer, size.value)

    def command(self, **command):
        return self.call("command", {"generation": self.generation, "command": command})

    def query(self, **query):
        return self.call("query", query)

    def close(self):
        assert self.core.auralis_app_close(self.address) == 1


def median_ms(operation, trials):
    operation()
    elapsed = []
    for _ in range(trials):
        start = time.perf_counter_ns()
        operation()
        elapsed.append((time.perf_counter_ns() - start) / 1_000_000)
    return statistics.median(elapsed)


def benchmark(library, count, trials, concurrent=False):
    with tempfile.TemporaryDirectory(prefix="auralis-application-bench-") as root:
        app = Application(library, str(Path(root) / "app.sqlite3"))
        try:
            ids = [f"-1:{number:06d}" for number in range(count)]
            batch = [
                dict(id=media, title=f"Track {index}", artist="Fixture", kind="music",
                     duration_ms=120_000, collection=f"collection-{index % 50}")
                for index, media in enumerate(ids)
            ]
            start = time.perf_counter_ns()
            for offset in range(0, count, 4096):
                delta = app.command(op="library_apply", delta={"upsert": batch[offset:offset + 4096]})
                assert delta["changed"] == min(4096, count - offset)
            insert = (time.perf_counter_ns() - start) / 1_000_000

            def page():
                rows = app.query(op="library", after=ids[count // 2], limit=64)
                assert rows["items"][0]["item"]["id"] == ids[count // 2 + 1]

            def search():
                rows = app.query(op="library", text="TRACK 1", limit=64)
                assert len(rows["items"]) == 64

            def lookup():
                item = app.query(op="library_item", id=ids[-1])
                assert item["item"]["id"] == ids[-1]

            app.command(op="edit_queue", edit={"action": "replace", "ids": ids, "selected": count // 2})

            def move():
                result = app.command(op="edit_queue", edit={"action": "move", "from": 0, "to": count - 1})
                assert result["count"] == count

            results = [insert, *(median_ms(action, trials) for action in (page, search, lookup, move))]
            if concurrent:
                # Pair queue edits with a small transactional Library update.
                # This is application contention, with no audio device or network.
                barrier = Barrier(2, timeout=10)
                samples = []

                def update():
                    for index in range(trials):
                        delta = dict(batch[index % len(batch)], title=f"Updated {index}")
                        barrier.wait()
                        assert app.command(op="library_apply", delta={"upsert": [delta]})["changed"] == 1

                with ThreadPoolExecutor(max_workers=1) as executor:
                    worker = executor.submit(update)
                    for _ in range(trials):
                        barrier.wait()
                        start = time.perf_counter_ns()
                        move()
                        samples.append((time.perf_counter_ns() - start) / 1_000_000)
                    worker.result()
                results.append(statistics.median(samples))
            return results
        finally:
            app.close()


def production_benchmark(library, trials):
    with tempfile.TemporaryDirectory(prefix="auralis-production-bench-") as root:
        app = Application(library, str(Path(root) / "app.sqlite3"))
        try:
            def job_roundtrip():
                job = app.command(
                    op="start_job", request={"kind": "adapter", "service": "stream"}
                )
                claim, = app.command(op="claim_jobs", limit=1)["jobs"]
                assert claim["id"] == job["id"]
                finished = app.command(
                    op="finish_job", id=job["id"], lease=claim["lease"],
                    outcome={"status": "success"},
                )
                assert finished["state"] == "complete"

            account, device = "A" * 43, "benchmark-device"
            identity = dict(account=account, device=device)
            rows = [
                dict(id=f"favorites:-1:{index}", version=1,
                     field={"path": ["favorite", f"-1:{index}"], "value": True})
                for index in range(1, 5001)
            ]
            start = time.perf_counter_ns()
            revision = app.command(
                op="sync_checkpoint",
                checkpoint=dict(identity, cursor=5000, clock=10000, rows=rows),
            )["revision"]
            import_ms = (time.perf_counter_ns() - start) / 1_000_000
            changed = False

            def checkpoint():
                nonlocal revision, changed
                changed = not changed
                row = dict(rows[0], field=None) if changed else rows[0]
                revision = app.command(
                    op="sync_checkpoint",
                    checkpoint=dict(
                        identity, revision=revision, cursor=5000,
                        clock=10000, rows=[row],
                    ),
                )["revision"]

            def preview():
                result = app.command(
                    op="sync_preview", **identity, cursor=5000, end=5001,
                    changes=[dict(
                        id=rows[0]["id"], sequence=5001, version=2,
                        actor="benchmark-remote", op_id="benchmark-operation",
                        time=10001, deleted=False, base_version=1,
                        field=rows[0]["field"],
                    )],
                )
                assert result["decisions"] == [{"action": "apply"}]

            values = [
                import_ms,
                median_ms(checkpoint, trials),
                median_ms(preview, trials),
                median_ms(job_roundtrip, trials),
            ]
            print("5,000-row import | One-row checkpoint | Merge preview | Job round trip (ms)")
            print(" | ".join(f"{value:.3f}" for value in values))
        finally:
            app.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("library", type=Path)
    parser.add_argument("--trials", type=int, default=31)
    parser.add_argument("--production", action="store_true")
    parser.add_argument("--include-100k", action="store_true")
    parser.add_argument("--concurrent", action="store_true")
    parser.add_argument("--memory", action="store_true", help="Report Linux peak RSS")
    args = parser.parse_args()
    columns = "Rows | Seed Library | Page 64 | Search 64 | Find by ID | Durable queue move (ms)"
    print(columns + (" | Queue move during Library writes (ms)" if args.concurrent else ""))
    sizes = (5_000, 10_000, 50_000, 100_000) if args.include_100k else (5_000, 10_000, 50_000)
    for count in sizes:
        results = benchmark(args.library.resolve(), count, args.trials, args.concurrent)
        print(f"{count} | " + " | ".join(f"{value:.3f}" for value in results))
    if args.production:
        production_benchmark(args.library.resolve(), args.trials)
    if args.memory:
        import resource
        print(f"Linux peak RSS (KiB) | {resource.getrusage(resource.RUSAGE_SELF).ru_maxrss}")
