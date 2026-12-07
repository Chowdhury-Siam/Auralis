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
  const call = (method, path, {input, token, headers = {}} = {}) => worker.dispatchFetch(
    `http://localhost/room/${path}`, {
      method, headers: {
        ...headers,
        ...(input === undefined ? {} : {'Content-Type': 'application/json'}),
        ...(token ? {Authorization: `Bearer ${token}`} : {}),
      },
      body: input === undefined ? undefined : JSON.stringify(input),
    },
  );
  const send = async (method, path, options) => {
    const response = await call(method, path, options);
    return {status: response.status, ...(await response.json())};
  };
  const host = await send('POST', 'create', {input: {name: 'Host', inviteSecret: secret}});
  assert.equal(host.status, 201);
  const join = (name, options = {}) => send('POST', 'join', {
    input: {name, inviteSecret: secret, ...options},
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

  const command = (token, input) => send('POST', 'command', {token, input});
  const song = (token, {title = 'First song', duration = 90000, ...source} = {}) =>
    command(token, {
      action: 'queueTelegram', title, artist: 'Auralis', duration,
      telegram: {chat: -1001234567890, message: 1048576, username: 'MusicChannel', ...source},
    });
  return {host, join, call, send, socket, command, song};
}

test('permissions, room playback, reconnect and kick are enforced by the Durable Object', async t => {
  const {host, join, send, socket, song, call} = await fixture(t);
  const owner = host.roomToken;
  const empty = await join('    ');
  assert.equal(empty.status, 400);
  assert.equal((await join('Unknown', {inviteSecret: 'A'.repeat(16)})).status, 404);
  const listener = await join('Listener');
  const registered = await join('Member');
  assert.equal(registered.status, 201);
  assert.equal(listener.status, 201);
  assert.equal(listener.snapshot.members[1].name, 'Listener');
  const listening = await socket(listener.roomToken);
  const first = await listening.next();
  assert.equal(first.members.find(member => member.id === listener.memberId).connected, true);
  assert.ok(first.members.every(member => !('hash' in member)));
  assert.equal((await song(owner)).status, 200);
  const queue = await listening.next(state => state.queue.length === 1);
  const trackId = queue.queue[0].id;
  assert.equal(queue.queue[0].telegram.owner, host.memberId);
  assert.equal(queue.playback.trackId, trackId);
  assert.equal(queue.playback.playing, false);
  const path = `media/${trackId}`;
  assert.equal((await call('GET', path, {token: listener.roomToken})).status, 404);
  const command = (token, input) => send('POST', 'command', {token, input: {trackId, ...input}});
  assert.equal((await command(listener.roomToken, {action: 'play'})).code, 'ROOM_PERMISSION_REQUIRED');
  assert.equal((await command(listener.roomToken, {action: 'remove', memberId: registered.memberId})).code, 'HOST_REQUIRED');
  assert.equal((await song(listener.roomToken)).code, 'ROOM_PERMISSION_REQUIRED');
  assert.equal((await send('POST', 'upload', {token: listener.roomToken, input: {}})).status, 404);
  assert.equal((await command(owner, {action: 'permissions', memberId: listener.memberId, permissions: ['play', 'seek']})).status, 200);
  assert.equal((await command(listener.roomToken, {action: 'play'})).status, 200);
  await listening.next(state => state.playback.playing);
  assert.equal((await command(listener.roomToken, {action: 'seek', position: 15000})).status, 200);
  assert.equal((await command(listener.roomToken, {action: 'pause'})).status, 403);
  listening.ws.close(1000, 'network');
  const reconnected = await socket(listener.roomToken);
  assert.equal((await reconnected.next()).playback.position, 15000);
  const observer = await socket(registered.roomToken);
  await observer.next();
  const removed = new Promise(resolve => reconnected.ws.addEventListener('close', resolve, {once: true}));
  assert.equal((await command(owner, {action: 'remove', memberId: listener.memberId})).status, 200);
  assert.equal((await removed).code, 4003);
  assert.equal((await call('GET', 'member', {token: listener.roomToken})).status, 403);
  assert.equal((await join('Old invitation')).status, 404);
  const updated = await observer.next(state => state.inviteSecret !== secret);
  assert.equal((await join('Invited again', {inviteSecret: updated.inviteSecret})).status, 201);
  const ended = new Promise(resolve => observer.ws.addEventListener('close', resolve, {once: true}));
  assert.equal((await send('DELETE', 'member', {token: owner})).status, 200);
  assert.equal((await ended).code, 4002);
  assert.equal((await call('GET', 'member', {token: registered.roomToken})).status, 404);
});

test('a Library selection starts or restarts a song without losing the upcoming queue', async t => {
  const {host, join, command, socket, song} = await fixture(t);
  const token = host.roomToken;
  const listener = await join('Listener');
  const connection = await socket(listener.roomToken);
  await connection.next();
  const play = (roomToken, message, title) => command(roomToken, {
    action: 'playTelegram', telegram: {chat: -1001234567890, message}, title,
    artist: 'Auralis', duration: 90000,
  });
  const grant = permissions => command(token, {
    action: 'permissions', memberId: listener.memberId, permissions,
  });
  assert.equal((await play(listener.roomToken, 10, 'First')).status, 403);
  assert.equal((await play(token, 10, 'First')).status, 200);
  const start = await connection.next(state => state.playback.playing);
  const first = start.playback.trackId;
  assert.equal(start.queue[0].id, first);
  assert.equal(start.playback.position, 0);

  assert.equal((await song(token, {title: 'Queued next', message: 20})).status, 200);
  await grant(['queue', 'play']);
  assert.equal((await play(listener.roomToken, 30, 'Library choice')).status, 403);
  await grant(['queue', 'play', 'skip']);
  assert.equal((await play(listener.roomToken, 30, 'Library choice')).status, 200);
  const choice = await connection.next(state => state.queue.length === 3);
  assert.deepEqual(choice.queue.map(item => item.title), ['First', 'Library choice', 'Queued next']);
  assert.equal(choice.playback.trackId, choice.queue[1].id);
  assert.equal(choice.playback.playing, true);

  assert.equal((await command(token, {
    action: 'seek', trackId: choice.playback.trackId, position: 25000,
  })).status, 200);
  const sought = await connection.next(state => state.playback.position === 25000);
  assert.equal((await play(listener.roomToken, 30, 'Library choice')).status, 200);
  const restarted = await connection.next(state => state.revision > sought.revision);
  assert.equal(restarted.queue.length, 3);
  assert.equal(restarted.playback.trackId, choice.playback.trackId);
  assert.equal(restarted.playback.position, 0);
  assert.equal(restarted.playback.playing, true);
  connection.ws.close();
});

test('playback advances on a Worker alarm without a host playback command', async t => {
  const {host, send, socket, song} = await fixture(t);
  const token = host.roomToken;
  assert.equal((await song(token, {duration: 450})).status, 200);
  assert.equal((await song(token, {title: 'Next song'})).status, 200);
  const connection = await socket(token);
  const initial = await connection.next();
  const [first, next] = initial.queue.map(item => item.id);
  assert.equal(initial.playback.trackId, first);
  assert.equal((await send('POST', 'command', {token, input: {action: 'play', trackId: first}})).status, 200);
  const advanced = await connection.next(state => state.playback.trackId === next);
  assert.equal(advanced.playback.playing, true);
  connection.ws.close();
});


test('bot delivery requests stay private to the participant who queued the track', async t => {
  const {host, join, command, socket, song} = await fixture(t);
  const contributor = await join('Contributor');
  const listener = await join('Listener');
  const owner = await socket(host.roomToken);
  const sender = await socket(contributor.roomToken);
  const receiver = await socket(listener.roomToken);
  const proof = 'p'.repeat(32);

  await command(host.roomToken, {action: 'permissions', memberId: contributor.memberId, permissions: ['queue']});
  const bot = {id: 12345678, username: 'AuralisTestBot'};
  assert.equal((await song(contributor.roomToken, {bot, cacheAllowed: true})).status, 200);
  assert.equal((await song(host.roomToken, {bot})).code, 'BOT_IN_USE');
  assert.equal((await song(host.roomToken, {invite: 'https://other.example/secret'})).status, 400);
  const queued = await receiver.next(state => state.queue.length === 1);
  const track = queued.queue[0].id;
  assert.equal(queued.queue[0].telegram.owner, contributor.memberId);
  assert.deepEqual(queued.botRequests, []);
  assert.equal((await command(listener.roomToken, {
    action: 'requestBot', requests: [{track, proof}],
  })).status, 200);
  const delivery = await sender.next(state => state.botRequests.length === 1);
  assert.deepEqual(delivery.botRequests, [{memberId: listener.memberId, proof, track}]);
  assert.deepEqual((await owner.next(state => state.revision >= delivery.revision)).botRequests, []);
  assert.deepEqual((await receiver.next(state => state.revision >= delivery.revision)).botRequests, []);
  owner.ws.close();
  sender.ws.close();
  receiver.ws.close();
});
