#!/usr/bin/env python3
"""Compare release cores offline at the C ABI, including JSON request encoding."""

import argparse
import ctypes as c
import json
import resource
import statistics
import tempfile
from pathlib import Path
from time import perf_counter


class Core:
    def __init__(self, path):
        self.dll = c.CDLL(str(Path(path).resolve()))
        string, scope, code, size, pointer = c.c_char_p, c.c_int64, c.c_int, c.c_size_t, c.c_void_p
        out = c.POINTER(size)
        self.save = self.bind('save_v2', [string, scope, string, size, string, size], code)
        self.header = self.bind('header', [string, scope, string, out], pointer)
        self.browse = self.bind('browse', [string, scope, string, string, code, out], pointer)
        self.detail = self.bind('query', [string, scope, string, string, code, out], pointer)
        self.free = self.dll.auralis_bytes_destroy
        self.free.argtypes, self.free.restype = [pointer, size], None
        self.indexed = hasattr(self.dll, 'auralis_catalogue_reader_open')
        if self.indexed:
            self.open = self.bind('reader_open', [string, scope, string], pointer)
            self.page = self.bind('reader_page', [pointer, string, out], pointer)
            self.close = self.bind('reader_close', [pointer], None)

    def bind(self, name, types, result):
        symbol = getattr(self.dll, 'auralis_catalogue_' + name)
        symbol.argtypes, symbol.restype = types, result
        return symbol

    def read(self, fn, *args):
        size = c.c_size_t()
        data = fn(*args, c.byref(size))
        assert data, fn.__name__
        try:
            return json.loads(c.string_at(data, size.value))
        finally:
            self.free(data, size.value)


def encode(value):
    return json.dumps(value, separators=(',', ':')).encode()


def fixture(count):
    groups, search, ids = [], [], []
    giant = count // 5
    small = (count - giant) // 20
    for i in range(small + 1):
        key = f'g{i:04d}'
        name = 'Catalogue ' + key
        numbers = range(1, giant + 1) if not i else range(giant + i, count + 1, small)
        members = [f'-100:{n}' for n in numbers]
        ids.extend(members)
        entries = [
            [media, f'{name} S01E{n:05d}', key, 2, True, 2024, 1, n, None, None, None]
            for n, media in enumerate(members, 1)
        ]
        groups.append(dict(
            id=key, name=name, kind=2,
            data=[key, name, 2, 2024, None, None, None, name, 2, 2024, None, entries, members],
            poster=[name, 2, 2024, None, None, None, members[0], len(members)],
            query=dict(name=name.lower(), kind=2, newest=i, oldest=i, year=2024, members=len(members)),
        ))
        search.append(b'\0'.join(row[1].lower().encode() for row in entries))
    assert len(ids) == count and len(set(ids)) == count
    rules = 'a' * 64
    payload = dict(rules=rules, fingerprint='b' * 64, evidence={}, groups=groups)
    first = encode(payload)
    groups[-1]['data'][12].reverse()
    payload['fingerprint'] = 'c' * 64
    return rules.encode(), first, encode(payload), b'\0\0'.join(search), ids, giant


def timed(operation):
    start = perf_counter()
    value = operation()
    return value, (perf_counter() - start) * 1000


def measure(core, count, trials, compact=False):
    rules, payload, changed, search, ids, giant = fixture(count)
    watched = ids[:count * 9 // 10]
    progress = dict.fromkeys(watched, 1.0)
    activity = dict.fromkeys(watched, [1, 1])
    order = dict(text='', sort='progress', offset=0, limit=32)
    results = []
    with tempfile.TemporaryDirectory() as folder:
        for trial in range(trials + 1):
            db, scope = str(Path(folder, f'{trial}.sqlite3')).encode(), 5
            def save(data):
                return core.save(db, scope, data, len(data), search, len(search))

            ok, fresh = timed(lambda: save(payload))
            assert ok
            revision = core.read(core.header, db, scope, rules)['revision'].encode()
            reader = core.open(db, scope, revision) if core.indexed else None
            assert reader or not core.indexed

            def page(**options):
                request = order | options
                if reader:
                    return core.read(core.page, reader, encode(request))
                return core.read(core.browse, db, scope, revision,
                                 encode(request | dict(progress=progress, watched=watched)), 0)

            def change_one(media):
                if reader:
                    return timed(lambda: page(activity={media: [.5, 0]}))[1]
                watched.remove(media)
                progress[media] = .5
                _, time = timed(page)
                progress[media] = 1
                watched.append(media)
                return time

            def queue():
                chosen = ids[giant - 1]
                if compact:
                    return core.read(core.browse, db, scope, revision, encode(chosen), 2)
                group = core.read(core.browse, db, scope, revision, encode({'media': chosen}), 1)
                detail = core.read(core.detail, db, scope, revision, group.encode(), 1)
                return [detail[12].index(chosen), detail[12]]

            def evidence():
                if compact:
                    return core.read(core.browse, db, scope, revision, b'"g0000"', 3)
                detail = core.read(core.detail, db, scope, revision, b'g0000', 1)
                entries = detail[11]
                return [detail[0], detail[7], detail[8], detail[9], len(entries),
                        max(row[0] for row in entries),
                        int(any(row[6] is not None or row[7] is not None for row in entries)),
                        int(all(row[9] == 'Films' for row in entries)),
                        int(any(row[9] is None for row in entries)),
                        max(row[7] if row[7] is not None else 1 for row in entries)]

            try:
                first, dense_seed = timed(lambda: page(**({'activity': activity} if reader else {})))
                assert first[0] == 1 + (count - giant) // 20
                assert first[1][0][2:4] == [giant, 1.0]
                pages = [timed(lambda: page(sort='unwatched', offset=32)) for _ in range(3)]
                assert all(len(value[1]) == 32 and value[0] is None for value, _ in pages)
                _, filtered = timed(lambda: page(sort='title', text='s01e00009'))
                static_pages = [timed(lambda: page(sort='title', offset=32)) for _ in range(3)]
                assert all(len(value[1]) == 32 and value[0] is None for value, _ in static_pages)
                one = change_one(ids[giant])
                giant_one = change_one(ids[0])
                _, full_detail = timed(lambda: core.read(core.detail, db, scope, revision, b'g0000', 1))
                member_request = encode(dict(group='g0000', offset=giant - 128, limit=128))
                members, member_page = timed(lambda: core.read(core.browse, db, scope, revision, member_request, 1))
                assert members == ids[giant - 128:giant]
                queue_result, queue_ms = timed(queue)
                evidence_result, evidence_ms = timed(evidence)
                assert queue_result == [giant - 1, ids[:giant]]
                assert evidence_result[:5] == ['g0000', 'Catalogue g0000', 2, 2024, giant]
                assert evidence_result[6:] == [1, 0, 1, giant]
                ok, incremental = timed(lambda: save(changed))
                assert ok
                if reader:
                    assert not core.page(reader, encode(order), c.byref(c.c_size_t()))
            finally:
                if reader:
                    core.close(reader)
            if trial:
                results.append(dict(
                    fresh=fresh, dense_seed=dense_seed, dense_later=statistics.median(t for _, t in pages),
                    filtered=filtered, static_page=statistics.median(t for _, t in static_pages),
                    activity_update=one, large_activity_update=giant_one,
                    full_detail=full_detail, member_page=member_page, incremental=incremental,
                    queue=queue_ms, match_evidence=evidence_ms,
                ))
    return dict(count=count, indexed=core.indexed,
                peak_rss_kib=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
                **{metric: round(statistics.median(row[metric] for row in results), 3)
                   for metric in results[0]})


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('core', type=Path)
    parser.add_argument('count', type=int, choices=(5000, 10000, 50000, 100000))
    parser.add_argument('--compact', action='store_true', help='Use Phase 9 queue and evidence modes')
    parser.add_argument('--trials', type=int, default=7)
    options = parser.parse_args()
    if options.trials <= 0:
        parser.error('--trials must be positive')
    print(json.dumps(measure(Core(options.core), options.count, options.trials, options.compact), sort_keys=True))
