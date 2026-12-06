import assert from 'node:assert/strict';
import {fileURLToPath} from 'node:url';
import {test} from 'node:test';
import {build} from 'esbuild';
import {convertV4MiniflareOptions, Miniflare} from 'miniflare';

const secret = 'ABCDEFGHJKMNPQRS';
const {outputFiles: [bundle]} = await build({
  entryPoints: [fileURLToPath(new URL('../src/hub.ts', import.meta.url))],
  bundle: true, format: 'esm', write: false,
});

async function fixture(t) {
  const worker = new Miniflare(convertV4MiniflareOptions({
    host: '127.0.0.1',
    modules: true, compatibilityDate: '2026-03-10',
    script: bundle.text + `
      export default {
        fetch(request, env) {
          const url = new URL(request.url);
          const target = env.SYNC_HUB.getByName("listen:test-room");
          return target.fetch(new Request("https://auralis.internal" + url.pathname, request));
        },
      };
    `,
    durableObjects: {SYNC_HUB: {className: 'SyncHub', useSQLite: true}},
  }));
  t.after(() => worker.dispose());
  const call = (method, path, {input, token, headers = {}, bytes} = {}) => worker.dispatchFetch(
    `http://localhost/room/${path}`, {
      method, headers: {
        ...headers,
        ...(input === undefined ? {} : {'Content-Type': 'application/json'}),
        ...(token ? {Authorization: `Bearer ${token}`} : {}),
        ...(bytes ? {'Content-Length': String(bytes.length)} : {}),
      },
      body: bytes ?? (input === undefined ? undefined : JSON.stringify(input)),
    },
  );
  const send = async (method, path, options) => {
    const response = await call(method, path, options);
    return {status: response.status, ...(await response.json())};
  };
  const host = await send('POST', 'create', {input: {name: 'Host', inviteSecret: secret}});
  assert.equal(host.status, 201);
  const join = (name, options = {}) => send('POST', 'join', {
    input: {name, inviteSecret: secret, guest: true, ...options},
  });
  async function socket(token) {
    const response = await call('GET', 'live', {token, headers: {Upgrade: 'websocket'}});
    assert.equal(response.status, 101);
    const ws = response.webSocket;
    const pending = [];
    let ready;
    ws.addEventListener('message', event => {
      pending.push(JSON.parse(event.data));
      ready?.();
    });
    ws.accept();
    return {
      ws,
      async next(predicate = () => true) {
        const timer = AbortSignal.timeout(5000);
        while (!timer.aborted) {
          const data = pending.shift();
          if (data && predicate(data)) return data;
          if (!data) await new Promise((resolve, reject) => {
            ready = () => { timer.removeEventListener('abort', abort); resolve(); };
            const abort = () => reject(new Error('No room update arrived.'));
            timer.addEventListener('abort', abort, {once: true});
          });
        }
        throw new Error('No matching room update arrived.');
      },
    };
  }

  async function upload(token, {title = 'First song', duration = 90000, size = 1100000} = {}) {
    const file = new Uint8Array(size).fill(0x61);
    file.set([0x49, 0x44, 0x33]); // ID3
    const entry = await send('POST', 'upload', {
      token, input: {title, artist: 'Auralis', length: file.length, mime: 'audio/mpeg', duration},
    });
    assert.equal(entry.status, 201);
    for (let offset = 0; offset < file.length; offset += entry.chunkSize) {
      assert.equal((await send('PUT', `upload/${entry.id}/${offset}`, {
        token, bytes: file.slice(offset, offset + entry.chunkSize),
      })).status, 200);
    }
    assert.equal((await send('POST', `upload/${entry.id}`, {token, input: {}})).status, 200);
    return entry.id;
  }
  return {host, join, call, send, socket, upload};
}

test('permissions, room playback, media access, reconnect and kick are enforced by the Durable Object', async t => {
  const {host, join, send, socket, upload, call} = await fixture(t);
  const owner = host.roomToken;
  const empty = await join('    ');
  assert.equal(empty.status, 400);
  assert.equal((await join('Unknown', {inviteSecret: 'A'.repeat(16)})).status, 404);
  const guest = await join('Guest');
  const registered = await join('Member', {guest: false});
  assert.equal(registered.status, 201);
  assert.equal(guest.snapshot.members[1].guest, true);
  const listening = await socket(guest.roomToken);
  const first = await listening.next();
  assert.equal(first.members.find(member => member.id === guest.memberId).connected, true);
  assert.ok(first.members.every(member => !('hash' in member)));
  const trackId = await upload(owner);
  const path = `media/${trackId}`;
  const queue = await listening.next(state => state.queue.length === 1);
  assert.equal(queue.playback.trackId, trackId);
  assert.equal(queue.playback.playing, false);
  assert.equal((await call('GET', path)).status, 400);
  assert.equal((await call('GET', path, {token: 'a'.repeat(43)})).status, 403);
  const head = await call('HEAD', path, {token: guest.roomToken});
  assert.equal(head.headers.get('Content-Length'), '1100000');
  const media = await call('GET', path, {
    token: guest.roomToken, headers: {Range: 'bytes=1048574-1048577'},
  });
  assert.equal(media.status, 206);
  assert.equal(media.headers.get('Content-Range'), 'bytes 1048574-1048577/1100000');
  assert.equal(media.headers.get('Content-Length'), '4');
  assert.deepEqual(new Uint8Array(await media.arrayBuffer()), Uint8Array.from([97, 97, 97, 97]));
  assert.equal((await call('GET', path, {token: guest.roomToken, headers: {Range: 'bytes=99999999-'}})).status, 416);
  const command = (token, input) => send('POST', 'command', {token, input: {trackId, ...input}});
  assert.equal((await command(guest.roomToken, {action: 'play'})).code, 'ROOM_PERMISSION_REQUIRED');
  assert.equal((await command(guest.roomToken, {action: 'remove', memberId: registered.memberId})).code, 'HOST_REQUIRED');
  assert.equal((await send('POST', 'upload', {token: guest.roomToken, input: {}})).code, 'ROOM_PERMISSION_REQUIRED');
  assert.equal((await command(owner, {action: 'permissions', memberId: guest.memberId, permissions: ['play', 'seek']})).status, 200);
  assert.equal((await command(guest.roomToken, {action: 'play'})).status, 200);
  await listening.next(state => state.playback.playing);
  assert.equal((await command(guest.roomToken, {action: 'seek', position: 15000})).status, 200);
  assert.equal((await command(guest.roomToken, {action: 'pause'})).status, 403);
  listening.ws.close(1000, 'network');
  const reconnected = await socket(guest.roomToken);
  assert.equal((await reconnected.next()).playback.position, 15000);
  const observer = await socket(registered.roomToken);
  await observer.next();
  const removed = new Promise(resolve => reconnected.ws.addEventListener('close', resolve, {once: true}));
  assert.equal((await command(owner, {action: 'remove', memberId: guest.memberId})).status, 200);
  assert.equal((await removed).code, 4003);
  assert.equal((await call('GET', path, {token: guest.roomToken})).status, 403);
  assert.equal((await join('Guest again')).status, 404);
  const updated = await observer.next(state => state.inviteSecret !== secret);
  assert.equal((await join('Invited again', {inviteSecret: updated.inviteSecret})).status, 201);
  const ended = new Promise(resolve => observer.ws.addEventListener('close', resolve, {once: true}));
  assert.equal((await send('DELETE', 'member', {token: owner})).status, 200);
  assert.equal((await ended).code, 4002);
  assert.equal((await call('GET', path, {token: registered.roomToken})).status, 404);
});

test('playback advances on a Worker alarm without a host playback command', async t => {
  const {host, send, socket, upload} = await fixture(t);
  const token = host.roomToken;
  const first = await upload(token, {duration: 450, size: 40});
  const next = await upload(token, {title: 'Next song', size: 40});
  const connection = await socket(token);
  assert.equal((await connection.next()).playback.trackId, first);
  assert.equal((await send('POST', 'command', {token, input: {action: 'play', trackId: first}})).status, 200);
  const advanced = await connection.next(state => state.playback.trackId === next);
  assert.equal(advanced.playback.playing, true);
  connection.ws.close();
});
