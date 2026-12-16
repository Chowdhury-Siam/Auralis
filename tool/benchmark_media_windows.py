#!/usr/bin/env python3
"""Measure exact release cores at the Library ABI on an offline host."""

import argparse
import ctypes as c
import json
import resource
import statistics
import struct
import tempfile
from pathlib import Path
from time import perf_counter_ns


class Core:
    def __init__(self, path):
        self.dll = c.CDLL(str(Path(path).resolve()))
        string, integer, size, pointer = c.c_char_p, c.c_int64, c.c_size_t, c.c_void_p
        out = c.POINTER(size)
        self.write = self.bind('media_write', [string, string, integer, string, size], c.c_int32)
        self.read = self.bind('media_read', [string, string, integer, size, size, out], pointer)
        self.open = self.bind('media_cursor_open', [string, string, integer], pointer)
        self.close = self.bind('media_cursor_close', [pointer], None)
        self.free = self.bind('bytes_destroy', [pointer, size], None)
        self.packed = getattr(self.dll, 'auralis_media_cursor_read_at', None)
        if self.packed:
            self.packed = self.bind('media_cursor_read_at', [pointer, size, size, out], pointer)
            self.find = self.bind('media_cursor_find', [pointer, string, out], pointer)

    def bind(self, symbol, args, result):
        fn = getattr(self.dll, 'auralis_' + symbol)
        fn.argtypes, fn.restype = args, result
        return fn

    def buffer(self, call, *args):
        length = c.c_size_t()
        data = call(*args, c.byref(length))
        assert data
        try:
            return c.string_at(data, length.value)
        finally:
            self.free(data, length.value)

    def window(self, path, scope, offset, count):
        if not self.packed:
            return self.buffer(self.read, path, scope, 0, offset, count)
        handle = self.open(path, scope, 0)
        assert handle
        try:
            return self.buffer(self.packed, handle, offset, count)
        finally:
            self.close(handle)


    def lookup(self, path, scope, media_id, count):
        if not self.packed:
            data = self.buffer(self.read, path, scope, 0, 0, count)
            return next(track for track in json.loads(data)['tracks']
                        if track['id'] == media_id)
        handle = self.open(path, scope, 0)
        assert handle
        try:
            return self.buffer(self.find, handle, media_id.encode())
        finally:
            self.close(handle)


def encode(snapshot):
    return json.dumps(snapshot, separators=(',', ':'), ensure_ascii=False).encode()


def fixtures(entries):
    tracks = [
        dict(id=f'-100:{i}', title=f'楽曲 {i}' if i % 7 else f'"Song" {i}',
             artist=f'Artist {i % 100}', source='Telegram', mime='audio/mpeg',
             date=1700000000 + i, size=1234567, duration=180000,
             file=i + 1000, remote=f'remote-{i}', cover=i + 2000)
        for i in range(entries)
    ]
    snapshot = dict(version=1, title='Library', tracks=tracks)
    before = encode(snapshot)
    tracks[entries // 2]['file'] += entries
    return before, encode(snapshot)


def time_ms(call):
    start = perf_counter_ns()
    result = call()
    return result, (perf_counter_ns() - start) / 1e6


def run(core, count, trials):
    first, delta = fixtures(count)
    offset = count - 128
    times = []
    with tempfile.TemporaryDirectory() as folder:
        for trial in range(trials + 1):
            path = str(Path(folder, f'{trial}.sqlite3')).encode()
            scope = b'music'
            ok, fresh = time_ms(lambda: core.write(path, scope, 0, first, len(first)))
            assert ok == 1
            header, header_ms = time_ms(lambda: core.window(path, scope, 0, 0))
            data, window_ms = time_ms(lambda: core.window(path, scope, offset, 128))
            if core.packed:
                assert struct.unpack_from('<4I', header) == (1, count, 0, 0)
                assert struct.unpack_from('<4I', data) == (1, count, offset, 128)
            else:
                assert json.loads(header)['tracks'] == []
                assert json.loads(data)['tracks'][0]['id'] == f'-100:{offset}'
            media_id = f'-100:{count - 1}'
            found, lookup_ms = time_ms(lambda: core.lookup(path, scope, media_id, count))
            if core.packed:
                assert struct.unpack_from('<4I', found) == (1, count, count - 1, 1)
                assert media_id.encode() in found
            else:
                assert found['id'] == media_id
            ok, rewrite = time_ms(lambda: core.write(path, scope, 0, delta, len(delta)))
            assert ok == 1
            if trial:
                times.append((fresh, header_ms, window_ms, len(data), lookup_ms, rewrite))
    values = (round(statistics.median(column), 3) for column in zip(*times))
    keys = ('fresh_ms', 'header_ms', 'window_ms', 'window_bytes', 'lookup_ms', 'rewrite_ms')
    rss = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    print(json.dumps(dict(zip(keys, values)) | dict(entries=count, peak_rss_kib=rss)))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('core')
    parser.add_argument('entries', type=int, choices=(5000, 10000, 50000))
    parser.add_argument('--trials', type=int, default=9)
    args = parser.parse_args()
    if args.trials < 1:
        parser.error('at least one measured trial is required')
    run(Core(args.core), args.entries, args.trials)
