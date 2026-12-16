"""Exercise the desktop Telegram lifecycle through ABI 1 with simulated TDLib."""
import base64
import ctypes as c
import hashlib
import http.client
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from urllib.parse import urlsplit

core = c.CDLL(str(Path(sys.argv[1]).resolve(strict=True)))
for name, types in [
    ("auralis_app_open", []),
    ("auralis_app_query", [c.c_uint64]),
    ("auralis_app_command", [c.c_uint64]),
]:
    operation = getattr(core, name)
    operation.argtypes = [*types, c.c_char_p, c.c_size_t, c.POINTER(c.c_size_t)]
    operation.restype = c.c_void_p
core.auralis_app_close.argtypes = [c.c_uint64]
core.auralis_bytes_destroy.argtypes = [c.c_void_p, c.c_size_t]
core.auralis_bytes_destroy.restype = None


def call(operation, request, *args, error=None):
    data = json.dumps(request).encode()
    size = c.c_size_t()
    pointer = operation(*args, data, len(data), c.byref(size))
    assert pointer
    try:
        result = json.loads(c.string_at(pointer, size.value))
    finally:
        core.auralis_bytes_destroy(pointer, size.value)
    if error is not None:
        assert not result["ok"] and result["error"] == error, result
        return None
    assert result["ok"], result
    return result["value"]


with TemporaryDirectory(prefix="auralis-desktop-") as directory:
    root = Path(directory)
    fixture = root / "libtdjson-fixture.so"
    mpv_fixture = root / "libmpv-fixture.so"
    for filename, output in [("td_desktop_fixture.c", fixture), ("mpv_fixture.c", mpv_fixture)]:
        subprocess.run([os.environ.get("CC", "cc"), "-shared", "-fPIC", "-Wall", "-Wextra", "-Werror",
                        str(Path(__file__).with_name("fixtures") / filename), "-o", str(output)], check=True)
    handle = call(core.auralis_app_open, {"storage": str(root / "app.sqlite3"), "account": None})["handle"]

    def query(op, error=None, **fields):
        return call(core.auralis_app_query, {"op": op, **fields}, handle, error=error)

    def command(op, error=None, **fields):
        return call(core.auralis_app_command, {"generation": query("state")["generation"],
                    "command": {"op": op, **fields}}, handle, error=error)

    def desktop(action, **fields):
        return command("desktop_telegram", request={"action": action, **fields})

    def mpv(action, error=None, **fields):
        return command("desktop_mpv", error=error, request={"action": action, **fields})

    def saved_library(op, pinned=None, **fields):
        return command("desktop_saved_library", root=str(root / "telegram"), account=pinned,
                       request={"op": op, **fields})


    def settle():
        for _ in range(150):
            state = desktop("poll")
            if not state["busy"]:
                assert state["error"] is None, state
                return state
        raise AssertionError("TDLib command did not settle")

    try:
        credentials = json.dumps(command("prepare_telegram_sign_in", request={
            "existing": {}, "api_id": 12345, "api_hash": "1" * 32,
            "database_key": base64.b64encode(bytes(range(32))).decode(),
        })["credentials"])
        account = command("bootstrap_telegram_account", credentials=credentials)["account"]
        desktop("open", library=str(fixture), root=str(root / "telegram"), credentials=credentials, version="0.1.471")
        assert settle()["state"] == "authorizationStateReady"
        history_text = json.dumps({"videoActivity": {
            "recent": {"-10042:91": {"title": "Episode 雪", "channel": "Channel",
                                     "openedAt": 1700000000000, "position": 12345}},
            "watched": ["-10042:91"],
        }}, ensure_ascii=False, separators=(",", ":"))
        backup_text = '{"format":"auralis-backup","version":3,"createdAt":"2026-12-14T00:00:00Z","data":' + history_text + ',"sha256":"' + hashlib.sha256(history_text.encode()).hexdigest() + '"}'
        command("import_video_history", error="stale_generation", expected_account="other", text=backup_text)
        command("import_video_history", error="invalid_input", expected_account=account,
                text=backup_text.replace("12345", "12346"))
        assert command("import_video_history", expected_account=account, text=backup_text) == {"recent": 1, "watched": 1}
        assert command("import_video_history", expected_account=account, text=backup_text) == {"recent": 0, "watched": 0}
        def video_position():
            return query("playback_bookmark", telegram=True, video=True, id="-10042:91", expected_account=account)["position_ms"]
        assert video_position() == 12345
        report = query("playback_activity_history", telegram=True, video=True, limit=20, expected_account=account)
        assert report["recent"][0]["title"] == "Episode 雪" and report["imported_watched"] == 1
        command("save_playback_bookmark", telegram=True, video=True, expected_account=account,
                bookmark={"id": "-10042:91", "position_ms": 20000, "duration_ms": 50000})
        assert video_position() == 20000
        assert command("undo_video_history_import", expected_account=account) == {"recent": 1, "watched": 1}
        assert video_position() == 20000
        assert command("undo_video_history_import", expected_account=account) == {"recent": 0, "watched": 0}
        download = {"track": {"id": "-10042:92", "title": "Queued video"}, "video": True}
        command("set_android_download", expected_account=account, download=download)
        assert query("android_download", expected_account=account)["download"] == download
        assert query("android_download", error="stale_generation", expected_account="other") is None
        command("set_android_download", expected_account=account, download=None)
        assert query("android_download", expected_account=account)["download"] is None
        def export_history():
            return query("export_video_history", expected_account=account,
                         created_at="2026-12-15T06:00:00Z")["text"]
        assert json.loads(export_history())["data"]["videoActivity"] == {"recent": {}, "watched": []}
        samples = [{"id": "-10042:92", "title": "Native episode", "channel": "Channel",
                    "at_ms": 1700000000010, "position_ms": 43500, "duration_ms": 50000}]
        command("save_telegram_video_progress", error="stale_generation", expected_account="other", samples=samples)
        command("save_telegram_video_progress", expected_account=account, samples=samples)
        command("save_playback_bookmark", telegram=True, video=True, expected_account=account,
                bookmark={"id": "-10042:92", "position_ms": 44000, "duration_ms": 50000})
        exported = export_history()
        payload = json.loads(exported)["data"]["videoActivity"]
        assert payload["recent"]["-10042:92"]["position"] == 44000
        assert payload["watched"] == ["-10042:92"]
        assert command("import_video_history", expected_account=account, text=exported) == {"recent": 1, "watched": 1}
        command("undo_video_history_import", expected_account=account)
        assert export_history() == exported
        sources = query("configured_lyric_sources")["sources"]
        assert sources[0] == "lrclib"
        fields = dict(source="lrclib", title="雪 & ?/", artist="Artist", duration_ms=2500)
        assert query("lyric_lookup", **fields)["url"] == "https://lrclib.net/api/get?track_name=%E9%9B%AA%20%26%20%3F%2F&artist_name=Artist&duration=2"
        assert query("lyric_response", response={"syncedLyrics": " ", "plainLyrics": "Song"}, **fields) == {"lyrics": "Song"}
        lyric = dict(id="-10042:11", telegram=True, expected_account=account)
        assert query("saved_lyrics", **lyric) == {"found": False}
        lines = command("save_lyrics", text="[00:02][00:04]<00:02>雪<00:03>夜", **lyric)
        assert [(line["position_ms"], line["text"]) for line in lines["lines"]] == [(2000, "雪夜"), (4000, "雪夜")]
        assert query("saved_lyrics", error="stale_generation", **{**lyric, "expected_account": "other"}) is None
        assert query("saved_lyrics", **lyric) == lines
        timed = command("save_lyrics", **lyric, text="[00:02][00:04]<00:02.20>雪<00:02.80>夜", qrc=False)
        assert timed["lines"][0]["segments"][0] == {"text":"雪", "start_ms":2200, "end_ms":2800}
        assert timed["lines"][1]["segments"][0] == {"text":"雪", "start_ms":4200, "end_ms":4800}

        plan = query("prepare_lyric_translation", **lyric)
        assert plan["direction"] == "ja:en" and plan["line_count"] == 2
        assert plan["requests"][0]["indices"] == [0, 1]
        assert "%E9%9B%AA%E5%A4%9C%0A" in plan["requests"][0]["url"]
        google = query("lyric_translation_response", provider="google", count=2,
                       response=[[["Snow night\n"], ["Snow night"]]])
        assert google["lines"] == ["Snow night", "Snow night"]
        my_memory = {"responseStatus": 200, "responseData": {"translatedText": "Star &amp; moon&#10;Night"}}
        assert query("lyric_translation_response", provider="my_memory", count=2,
                     response=my_memory)["lines"] == ["Star & moon", "Night"]
        query("lyric_translation_response", error="invalid_input", provider="google",
              count=2, response=[[["One merged line"]]])
        cached = {"revision": plan["revision"], "direction": plan["direction"], "lines": google["lines"]}
        assert command("save_lyric_translation", **lyric, **cached)["translation"] == google["lines"]
        assert query("saved_lyric_source", **lyric)["translation"] == google["lines"]
        assert query("prepare_lyric_translation", **lyric)["requests"] == []
        french = {**cached, "direction": "ja:fr", "lines": ["Neige", "Nuit"]}
        assert command("save_lyric_translation", **lyric, **french)["translation"] == french["lines"]
        assert query("saved_lyric_source", **lyric, direction="ja:fr")["translation"] == french["lines"]
        assert query("saved_lyric_source", **lyric)["translation"] == google["lines"]
        assert command("save_lyrics", **lyric, text="[00:02][00:04]<00:02.20>雪<00:02.80>夜")["translation"] == google["lines"]
        command("save_lyrics", **lyric, text="[00:02]雪\n[00:04]Already English")
        assert query("prepare_lyric_translation", **lyric)["requests"][0]["indices"] == [0]
        command("save_lyric_translation", error="stale_generation", **lyric, **cached)
        assert "translation" not in query("saved_lyrics", **lyric)
        assert command("save_lyrics", text=None, **lyric) == {"found": False}
        desktop("discover")
        assert settle()["channels"] == [{"id": -10042, "title": "Channel"}]
        desktop("publish", chat=-10042, video=False)
        settle()
        collection_fields = {"expected_account": account, "root": str(root / "telegram")}
        timestamp = "2026-12-15T06:00:00Z"

        def music_backup(data):
            body = json.dumps(data, ensure_ascii=False, separators=(",", ":"))
            digest = hashlib.sha256(body.encode()).hexdigest()
            return '{"format":"auralis-backup","version":3,"createdAt":"' + timestamp + '","data":' + body + ',"sha256":"' + digest + '"}'

        def export_collections():
            response = query("export_music_collections", **collection_fields, created_at=timestamp)
            return json.loads(response["text"])["data"]

        limit_fields = {**collection_fields, "root": str(root / "music-limit")}
        full = {"playlists": {f"Playlist {index}": [] for index in range(100)}}
        assert command("import_music_collections", text=music_backup(full), **limit_fields)["playlists"] == 100
        command("import_music_collections", text=music_backup({"favoriteIds": ["-10042:11"],
                "playlists": {"One more": []}}), error="invalid_input", **limit_fields)
        limit_result = query("export_music_collections", created_at=timestamp, **limit_fields)
        assert json.loads(limit_result["text"])["data"] == {**full, "favoriteIds": []}

        initial = {"favoriteIds": ["-10042:11"], "playlists": {"雪": ["-10042:11"]}}
        command("import_music_collections", error="stale_generation", text=music_backup(initial),
                **{**collection_fields, "expected_account": "other"})
        assert command("import_music_collections", text=music_backup(initial), **collection_fields) == {
            "favorites": 1, "items": 1, "playlists": 1}
        assert desktop("music_collections")["names"] == ["雪"]
        assert desktop("browse", chat=-10042, video=False, offset=0, search="", membership="")["count"] == 1
        assert desktop("browse", chat=-10042, video=False, offset=0, search="", membership="雪")["count"] == 1
        assert desktop("browse", chat=-10042, video=False, offset=0, search="", membership="Unknown")["count"] == 0
        more = {"favoriteIds": ["-10042:12"], "playlists": {"雪": ["-10042:13", "-10042:11"], "Empty": []}}
        assert command("import_music_collections", text=music_backup(more), **collection_fields) == {
            "favorites": 1, "items": 1, "playlists": 1}
        assert export_collections() == {
            "favoriteIds": ["-10042:11", "-10042:12"],
            "playlists": {"雪": ["-10042:11", "-10042:13"], "Empty": []}}
        assert command("import_music_collections", text=music_backup(more), **collection_fields) == {
            "favorites": 0, "items": 0, "playlists": 0}
        assert command("undo_music_collections_import", **collection_fields) == {"favorites": 1, "items": 1, "playlists": 1}
        assert export_collections() == initial
        command("import_music_collections", text=music_backup(more), **collection_fields)
        page = desktop("browse", chat=-10042, video=False, offset=0, search="Sample")
        assert page["count"] == 1 and page["rows"][0]["id"] == "-10042:11", page
        command("desktop_telegram", error="invalid_input", request={
            "action": "edit_music", "chat": -10042, "id": "-88:11", "title": "Foreign"})
        desktop("edit_music", chat=-10042, id="-10042:11", title="Edited", artist="New Artist", album="Album")
        assert command("undo_music_collections_import", **collection_fields) == {"changed_since_import": True}
        edited = desktop("browse", chat=-10042, video=False, offset=0, search="Edited")["rows"][0]
        assert edited["title"] == "Edited" and edited["artist"] == "New Artist" and edited["album"] == "Album"
        desktop("edit_music", chat=-10042, id="-10042:11")
        assert desktop("browse", chat=-10042, video=False, offset=0, search="Sample")["count"] == 1
        cache = root / "telegram" / "accounts" / account / "cache" / "sample.mp3"
        cache.write_bytes(b"audio")
        mpv("open", library=str(mpv_fixture))
        mpv("load", source=str(cache), position_ms=2300, volume=70)
        state = mpv("poll")
        assert state == {"active": True, "ready": True, "paused": False, "buffering": False,
                         "position_ms": 2300, "duration_ms": 10000, "speed": 1, "outcome": None,
                         "shortcuts": [], "hdr_input": False, "hdr_window": False}, state
        assert mpv("subtitle_tracks")["tracks"] == [
            {"id": 8, "title": "Signs", "language": "eng", "selected": False}
        ]
        mpv("select_subtitle", id=8)
        assert mpv("subtitle_tracks")["tracks"][0]["selected"]
        mpv("select_subtitle", id=None)
        assert not mpv("subtitle_tracks")["tracks"][0]["selected"]
        mpv("pause", paused=True)
        assert mpv("poll")["paused"]
        mpv("seek", position_ms=9000)
        mpv("speed", speed=1.5)
        state = mpv("poll")
        assert state["position_ms"] == 9000 and state["speed"] == 1.5
        mpv("seek", position_ms=10000)
        assert mpv("poll")["outcome"] == "ended"
        assert mpv("poll")["outcome"] is None
        os.environ["AURALIS_DESKTOP_TEST_DOWNLOAD"] = str(cache)
        token = "8" * 64
        desktop("stream", chat=-10042, message=11, video=False, token=token)
        url = settle()["stream_url"]
        mpv("load", error="invalid_input", source="http://127.0.0.1:1/false", position_ms=0, volume=70)
        mpv("load", source=url, position_ms=0, volume=70)
        assert mpv("poll")["ready"]
        stream = urlsplit(url)
        assert stream.hostname == "127.0.0.1"
        assert stream.path.startswith(f"/{token}/")

        def fetch(method="GET", path=stream.path, **headers):
            connection = http.client.HTTPConnection(stream.hostname, stream.port, timeout=5)
            try:
                connection.request(method, path, headers=headers)
                reply = connection.getresponse()
                return reply.status, dict(reply.getheaders()), reply.read()
            finally:
                connection.close()

        assert fetch(path="/invalid/media")[0] == 404
        assert fetch("HEAD", Range="bytes=1-3") == (206, {
            "Connection": "close", "Accept-Ranges": "bytes", "Cache-Control": "no-store",
            "Content-Type": "audio/mpeg", "Content-Length": "3", "Content-Range": "bytes 1-3/5",
        }, b"")
        assert fetch(Range="bytes=1-3")[2] == b"udi"
        assert fetch(Range="bytes=-2")[2] == b"io"
        assert fetch()[2] == b"audio"
        assert fetch(Range="bytes=5-")[0] == 416
        assert desktop("stop_stream")["stream_url"] is None
        assert not mpv("poll")["active"]
        mpv("load", error="invalid_input", source=url, position_ms=0, volume=70)
        try:
            status, _, contents = fetch()
        except (OSError, http.client.HTTPException):
            pass
        else:
            assert status != 200 and contents != b"audio"
        os.environ["AURALIS_DESKTOP_TEST_PAUSE_DOWNLOAD"] = "1"
        desktop("save", chat=-10042, message=11, video=False)
        for _ in range(150):
            progress = desktop("poll")["download"]
            if progress == {"bytes": 2, "size": 5}:
                break
        else:
            raise AssertionError("Download progress was not reported")
        journal = cache.parent.parent / "pending-download.json"
        assert journal.is_file()
        desktop("cancel_download")
        assert settle()["saved_path"] is None and not journal.exists()
        desktop("save", chat=-10042, message=11, video=False)
        assert journal.is_file()
        desktop("close")
        del os.environ["AURALIS_DESKTOP_TEST_PAUSE_DOWNLOAD"]
        desktop("open", library=str(fixture), root=str(root / "telegram"), credentials=credentials, version="0.1.471")
        snapshot = settle()
        assert not journal.exists()
        saved = snapshot["saved_path"]
        assert snapshot["saved_media"]["id"] == "-10042:11"
        assert Path(saved).read_bytes() == b"audio"
        assert desktop("saved_path", video=False, id="-10042:11")["path"] == saved
        shelf = saved_library("page", video=False, offset=0, limit=64, search="Sample")
        assert shelf["account"] == account and shelf["count"] == 1
        queue = saved_library("capture", pinned=account, id="-10042:11", video=False,
                              revision=shelf["revision"], search="Sample")
        window = saved_library("queue", pinned=account, command={
            "operation": "queue_window", "queue": queue["queue"], "offset": 0, "limit": 1})
        assert window["rows"][0]["id"] == "-10042:11"
        command("set_android_download", expected_account=account, download=download)
        core.auralis_app_close(handle)
        handle = call(core.auralis_app_open, {"storage": str(root / "app.sqlite3"), "account": None})["handle"]
        assert query("telegram_session")["account"] is None
        assert query("android_download", expected_account=account)["download"] == download
        assert saved_library("locate", pinned=account, video=False, id="-10042:11")["path"] == saved
        bookmark = {"id": "-10042:11", "position_ms": 2000, "duration_ms": 20000}
        command("save_playback_bookmark", telegram=True, expected_account=account, video=False, bookmark=bookmark)
        assert query("playback_bookmark", telegram=True, video=False,
                     expected_account=account, id="-10042:11")["position_ms"] == 2000
        command("bootstrap_telegram_account", credentials=credentials)
        desktop("open", library=str(fixture), root=str(root / "telegram"), credentials=credentials, version="0.1.471")
        restored = settle()
        assert restored["state"] == "authorizationStateReady", restored
        assert restored["channels"] == [{"id": -10042, "title": "Channel"}], restored
        assert desktop("saved_path", video=False, id="-10042:11")["path"] == saved
        desktop("sign_out")
        assert settle()["state"] == "authorizationStateClosed"
        assert query("telegram_session")["saved_account"] is None
        query("android_download", error="stale_generation", expected_account=account)
        assert saved_library("page", video=False, offset=0, limit=64)["count"] == 0
        command("desktop_saved_library", error="stale_generation", root=str(root / "telegram"),
                account=account, request={"op": "locate", "video": False, "id": "-10042:11"})
        query("playback_bookmark", error="stale_generation", telegram=True, video=False,
              expected_account=account, id="-10042:11")
        assert Path(saved).read_bytes() == b"audio"
    finally:
        core.auralis_app_close(handle)

print("Desktop libmpv and Telegram fixtures passed playback controls, revocation, authorization, discovery, publication, byte ranges, downloads, scoped saved queues, bookmarks, reconnect, and sign-out.")
