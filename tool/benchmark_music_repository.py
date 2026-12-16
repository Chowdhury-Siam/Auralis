#!/usr/bin/env python3
"""Benchmark the public Music scan and repository ABI with simulated TDLib history."""
import argparse
import ctypes as c
import json
from pathlib import Path
import resource
import statistics
import struct
import tempfile
import time


def run(library, count, publish_only=False, video=False):
    core = c.CDLL(str(library))
    create_type = c.CFUNCTYPE(c.c_void_p)
    send_type = c.CFUNCTYPE(None, c.c_void_p, c.c_char_p)
    receive_type = c.CFUNCTYPE(c.c_void_p, c.c_void_p, c.c_double)
    destroy_type = c.CFUNCTYPE(None, c.c_void_p)
    core.auralis_td_create.argtypes = (create_type, send_type, receive_type, destroy_type)
    core.auralis_td_create.restype = c.c_void_p
    core.auralis_td_destroy.argtypes = (c.c_void_p,)
    core.auralis_td_destroy.restype = None
    core.auralis_td_music_scan.argtypes = (c.c_void_p, c.c_char_p, c.c_size_t, c.c_uint32)
    core.auralis_td_music_scan.restype = c.c_int32
    core.auralis_td_poll_media.argtypes = (c.c_void_p, c.POINTER(c.c_size_t))
    core.auralis_td_poll_media.restype = c.c_void_p
    core.auralis_bytes_destroy.argtypes = (c.c_void_p, c.c_size_t)
    core.auralis_bytes_destroy.restype = None
    read = getattr(core, "auralis_music_repository_page", None)
    if read:
        read.argtypes = (c.c_char_p, c.c_int64, c.c_int64, c.c_int64, c.c_size_t, c.POINTER(c.c_size_t))
        read.restype = c.c_void_p
    if publish_only:
        core.auralis_music_reader_open.argtypes = (c.c_char_p, c.c_int64)
        core.auralis_music_reader_open.restype = c.c_void_p
        core.auralis_music_reader_next.argtypes = (c.c_void_p, c.c_size_t, c.POINTER(c.c_size_t))
        core.auralis_music_reader_next.restype = c.c_void_p
        core.auralis_music_reader_close.argtypes = (c.c_void_p,)
        core.auralis_music_reader_close.restype = None
    attach = getattr(core, "auralis_td_attach_video_repository" if video else "auralis_td_attach_music_repository", None)
    if attach:
        attach.argtypes = (c.c_void_p, c.c_char_p)
        attach.restype = c.c_int32
    reply = None
    available = False

    @create_type
    def create():
        return 1

    @send_type
    def submit(_, data):
        nonlocal reply, available
        command = json.loads(data)
        cursor = command["from_message_id"]
        start = (count - cursor if video else cursor) if cursor else 0
        documents = command["filter"]["@type"] == "searchMessagesFilterDocument"
        end = start if documents else min(start + command["limit"], count)
        messages = [
            {"chat_id": -1, "id": index + 1, "date": index,
             "content": {"@type": "messageAudio",
                         "audio": {"title": f"Track {index}", "performer": "Sample artist",
                                   "duration": 120, "audio": {"id": index + 1, "size": 64000}}}}
            for index in range(start, end)
        ]
        if video:
            messages = [
                {"chat_id": -1, "id": count - index, "date": count - index,
                 "content": {"@type": "messageVideo", "video": {
                     "file_name": f"Episode {index}.mp4",
                     "video": {"id": index + 1, "size": 64000},
                 }}}
                for index in range(start, end)
            ]
        cursor = 0 if documents or end == count else (count - end if video else end)
        reply = c.create_string_buffer(json.dumps(
            {"@type": "foundChatMessages", "@extra": command["@extra"],
             "messages": messages, "next_from_message_id": cursor}
        ).encode())
        available = True

    @receive_type
    def receive(*_):
        nonlocal available
        if not available:
            return None
        available = False
        return c.addressof(reply)

    @destroy_type
    def destroy(_):
        pass

    with tempfile.TemporaryDirectory(prefix="auralis-music-bench-") as root:
        db = Path(root) / "music.sqlite3"
        size = c.c_size_t()
        client = core.auralis_td_create(create, submit, receive, destroy)
        assert client
        try:
            start = time.perf_counter()
            scanned = wire_bytes = 0
            elapsed = []
            for sequence in range(1, count // (40 if video else 100) + 4):
                if sequence == 1:
                    action = {"op": "start", "chat_id": -1, "title": "Video" if video else "Music"}
                    if video:
                        action["video"] = True
                    if read:
                        action["repository"] = str(db)
                    if publish_only:
                        action["publish_only"] = True
                else:
                    action = {"op": "next", "scan": "1"}
                action["@extra"] = str(sequence)
                encoded = json.dumps(action).encode()
                started = time.perf_counter()
                assert core.auralis_td_music_scan(client, encoded, len(encoded), 1000) == 1
                frame = core.auralis_td_poll_media(client, c.byref(size))
                assert frame and size.value > 8
                header = c.string_at(frame, size.value)
                length, kind = struct.unpack_from("<II", header)
                assert kind == 0xFFFFFFFF and length == size.value - 8
                page = json.loads(header[8:])
                assert page["@extra"] == str(sequence)
                scanned += len(page["tracks"])
                wire_bytes += size.value
                elapsed.append((time.perf_counter() - started) * 1000)
                if page["done"]:
                    break
            assert scanned == (0 if publish_only else count) and page["done"]
            summary = {"rows": count, "durable": bool(read), "publish_only": publish_only,
                       "scan_wire_bytes": wire_bytes,
                       "scan_ms": round((time.perf_counter() - start) * 1000, 3),
                       "page_median_ms": round(statistics.median(elapsed), 3)}
            if read:
                after = revision = 0
                start = time.perf_counter()
                limit = 128 if publish_only else 32
                reader = core.auralis_music_reader_open(str(db).encode(), -1) if publish_only else None
                assert not publish_only or reader
                try:
                    for _ in range((count + limit - 1) // limit):
                        ptr = (core.auralis_music_reader_next(reader, limit, c.byref(size))
                               if reader else read(str(db).encode(), -1, revision, after, limit, c.byref(size)))
                        assert ptr
                        try:
                            page = json.loads(c.string_at(ptr, size.value))
                        finally:
                            core.auralis_bytes_destroy(ptr, size.value)
                        assert page["count"] == count and page["after"] == after + len(page["tracks"])
                        assert page["tracks"][0]["id"] == f"-1:{count - after if video else after + 1}"
                        revision, after = page["revision"], page["after"]
                finally:
                    if reader:
                        core.auralis_music_reader_close(reader)
                assert after == count
                summary["read_ms"] = round((time.perf_counter() - start) * 1000, 3)
            if attach:
                assert attach(client, str(db).encode()) == 1
                live_samples = []
                pinned_revision = revision
                for index in range(256):
                    message = 1 + (index * 997) % count
                    media = "video" if video else "audio"
                    title = {"file_name": f"Edited {index}.mp4"} if video else {"title": f"Edited {index}"}
                    reply = c.create_string_buffer(json.dumps({
                        "@type": "updateMessageContent", "chat_id": -1, "message_id": message,
                        "new_content": {"@type": "messageVideo" if video else "messageAudio",
                                        media: {**title, media: {"id": message, "size": 64000}}},
                    }).encode())
                    available = True
                    started = time.perf_counter()
                    frame = core.auralis_td_poll_media(client, c.byref(size))
                    assert frame and size.value > 8
                    result = c.string_at(frame, size.value)
                    live_samples.append((time.perf_counter() - started) * 1000)
                    first_length = struct.unpack_from("<I", result)[0]
                    header_length, payload_length = struct.unpack_from("<II", result, 8 + first_length)
                    assert payload_length == 0xFFFFFFFF and header_length + first_length + 16 == size.value
                    delta = json.loads(result[16 + first_length:])
                    assert delta["@type"] == ("auralisVideoChanges" if video else "auralisMusicChanges")
                    assert delta["tracks"][0]["title"] == f"Edited {index}"
                assert not read(str(db).encode(), -1, pinned_revision, 0, 1, c.byref(size))
                summary["live_edit_median_ms"] = round(statistics.median(live_samples), 3)
            summary["peak_rss_kib"] = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
            print(json.dumps(summary))
        finally:
            core.auralis_td_destroy(client)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("core", type=Path)
    parser.add_argument("rows", type=int, choices=(50_000, 100_000))
    parser.add_argument("--publish-only", action="store_true")
    parser.add_argument("--video", action="store_true")
    options = parser.parse_args()
    run(options.core.resolve(), options.rows, options.publish_only, options.video)
