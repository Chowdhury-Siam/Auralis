#!/usr/bin/env python3
"""Drive the native scanner through an abrupt exit and restart at 100,000 rows."""
import ctypes as C
import json
import os
from pathlib import Path
import sqlite3
import struct
import subprocess
import sys
import tempfile

CRASH_EXIT = 71

void, text, size = C.c_void_p, C.c_char_p, C.c_size_t
create = C.CFUNCTYPE(void)
send = C.CFUNCTYPE(None, void, text)
receive = C.CFUNCTYPE(void, void, C.c_double)
destroy = C.CFUNCTYPE(None, void)

def api(core, name, result, *args):
    method = getattr(core, name)
    method.restype = result
    method.argtypes = args
    return method

def media(video, id_, title):
    kind = 'video' if video else 'audio'
    body = {'file_name': title + ('.mp4' if video else '.mp3'),
            kind: {'id': id_, 'size': 20}}
    return {'chat_id': -81, 'id': id_, 'date': id_, 'content': {
        '@type': 'messageVideo' if video else 'messageAudio', kind: body}}

def scalar(db, sql):
    with sqlite3.connect(db) as conn:
        return conn.execute(sql).fetchone()[0]

def verify(path, video, phase):
    core = C.CDLL(os.environ['AURALIS_CORE_PATH'])
    new = api(core, 'auralis_td_create', void, create, send, receive, destroy)
    advance = api(core, 'auralis_td_music_scan', C.c_int32, void, text, size, C.c_uint32)
    poll = api(core, 'auralis_td_poll_media', void, void, C.POINTER(size))
    close = api(core, 'auralis_td_destroy', None, void)
    path = Path(path)
    assert phase in {'seed', 'crash', 'reopen'}
    count = 100_000
    expected_cursor = 0 if phase != 'reopen' else scalar(path, 'SELECT cursor FROM music_repair')
    assert phase != 'reopen' or expected_cursor > 0
    searches = []
    replies = []
    current = None
    edits = {1: 'Tail edit', count: 'Prefix edit', count + 1: 'New post'} if phase == 'reopen' else {}
    removed = count - 1 if phase == 'reopen' else -1

    @create
    def create_td():
        return 1

    @send
    def send_td(_client, raw):
        request = json.loads(raw)
        assert request['@type'] == 'searchChatMessages', request
        cursor = request['from_message_id']
        documents = request['filter']['@type'] == 'searchMessagesFilterDocument'
        limit = request['limit']
        assert 0 < limit <= 100
        searches.append((documents, cursor))
        rows = []
        next_cursor = 0
        if not documents:
            latest = count + int(phase == 'reopen')
            id_ = cursor or latest
            while id_ > 0 and len(rows) < limit:
                if id_ != removed:
                    rows.append(media(video, id_, edits.get(id_, f'Item {id_}')))
                id_ -= 1
            next_cursor = id_
        body = {'@type': 'foundChatMessages', '@extra': request['@extra'],
                'messages': rows, 'next_from_message_id': next_cursor}
        replies.append(C.create_string_buffer(json.dumps(body).encode()))

    @receive
    def receive_td(_client, _timeout):
        nonlocal current
        if not replies:
            return None
        current = replies.pop(0)
        return C.addressof(current)

    @destroy
    def destroy_td(_client):
        pass

    handle = new(create_td, send_td, receive_td, destroy_td)
    assert handle
    command = {'op': 'start', 'chat_id': -81, 'title': 'Channel', 'repository': str(path),
               'publish_only': True, 'restart': phase != 'seed', 'incremental': phase != 'seed', 'video': video}
    automatic = os.environ.get('AURALIS_RECONNECT_REPAIR') == '1' and phase == 'reopen'
    managed = (automatic or os.environ.get('AURALIS_MANAGED_REPAIR') == '1'
               or os.environ.get('AURALIS_RECONNECT_REPAIR') == '1') and phase != 'seed'
    if automatic:
        kind = "video" if video else "music"
        attach = api(core, f'auralis_td_attach_{kind}_repository', C.c_int32, void, text)
        assert attach(handle, bytes(path)) == 1
        command = {'op': 'watch', 'video': video, 'channels': [[-81, 'Channel']]}
        for state in ('connectionStateWaitingForNetwork', 'connectionStateReady'):
            event = {'@type': 'updateConnectionState', 'state': {'@type': state}}
            replies.append(C.create_string_buffer(json.dumps(event).encode()))
    elif managed:
        command = {'op': 'repair', 'chat_id': -81, 'title': 'Channel',
                   'repository': str(path), 'video': video}
    try:
        for sequence in range(1, 5_000):
            if not managed or sequence == 1:
                command['@extra'] = str(sequence)
                raw = json.dumps(command).encode()
                assert advance(handle, raw, len(raw), 60_000 if managed else 2000) == 1, command
            n = size()
            data = C.string_at(poll(handle, C.byref(n)), n.value)
            if phase == 'crash' and sequence == 7:
                assert scalar(path, 'SELECT active FROM music_repair') == 1
                assert scalar(path, 'SELECT cursor FROM music_repair') > 0
                os._exit(CRASH_EXIT)
            if automatic:
                frames = []
                offset = 0
                while offset < len(data):
                    frame_size, payload = struct.unpack_from('<II', data, offset)
                    assert payload == 0xFFFFFFFF
                    offset += 8
                    frames.append(json.loads(data[offset:offset + frame_size]))
                    offset += frame_size
                assert offset == len(data)
                completed = [frame for frame in frames if frame['@type'] == 'auralisReconnectRepair']
                if completed:
                    assert completed == [{'@type': 'auralisReconnectRepair', 'chat': -81,
                                          'video': video, 'ok': True}]
                    break
                continue
            if managed and not data:
                continue
            frame_size, payload = struct.unpack_from('<II', data)
            assert payload == 0xFFFFFFFF and len(data) == 8 + frame_size
            frame = json.loads(data[8:])
            assert frame['@type'] == 'auralisMusicScanPage', frame
            assert not frame['tracks'], frame
            if managed:
                assert frame['done'] and frame['@extra'] == '1', frame
            if frame['done']:
                break
            command = {'op': 'next', 'scan': frame['scan']}
        else:
            raise AssertionError('repair did not complete')
    finally:
        close(handle)
    if phase == 'reopen':
        assert searches[0] == (False, expected_cursor)
        assert sum(not docs and cursor == 0 for docs, cursor in searches) == 1
        assert scalar(path, 'SELECT count(*) FROM music_live WHERE body IS NULL') == 1
        assert scalar(path, 'SELECT count(*) FROM music_live WHERE body IS NOT NULL') == 3
        assert scalar(path, "SELECT json_extract(body,'$.title') FROM music_live WHERE id='-81:100000'") == 'Prefix edit'
        assert scalar(path, "SELECT json_extract(body,'$.title') FROM music_live WHERE id='-81:1'") == 'Tail edit'
        assert scalar(path, "SELECT body IS NULL FROM music_live WHERE id='-81:99999'")
        assert scalar(path, "SELECT json_extract(body,'$.title') FROM music_live WHERE id='-81:100001'") == 'New post'
        mode = 'automatic reconnect' if automatic else 'one repair command' if managed else f'{sequence} frames'
        print(f'{"Video" if video else "Music"}: 100,000 rows, resumed at {expected_cursor}, verified tail and prefix, applied edits/add/delete with {mode}')

if __name__ == "__main__" and len(sys.argv) == 4:
    verify(sys.argv[1], sys.argv[2] == 'video', sys.argv[3])
elif __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix='auralis-broker-restart-') as root:
        for kind in ('music', 'video'):
            path = Path(root) / (kind + '.sqlite3')
            command = [sys.executable, __file__, str(path), kind]
            subprocess.run([*command, 'seed'], check=True)
            published = scalar(path, 'SELECT published FROM music_channel')
            result = subprocess.run([*command, 'crash'])
            assert result.returncode == CRASH_EXIT
            subprocess.run([*command, 'reopen'], check=True)
            assert scalar(path, 'SELECT published FROM music_channel') == published
            assert scalar(path, 'SELECT count(*) FROM music_track') == 100_000
