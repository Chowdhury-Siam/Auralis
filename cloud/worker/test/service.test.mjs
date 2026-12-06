import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {DatabaseSync} from 'node:sqlite';
import {test} from 'node:test';

import {handle} from '../src/service.ts';

const schema = readFileSync(new URL('../schema.sql', import.meta.url), 'utf8');
const bootstrapCode = 'z'.repeat(43);
const deviceId = 'first-owner-device';
const account = {username: 'Owner', password: 'working-test-password', deviceId, deviceName: 'Laptop', platform: 'windows'};
const env = {AURALIS_WORKER_VERSION: '0.1.384', JWT_SECRET: 't'.repeat(43), OWNER_BOOTSTRAP_CODE: bootstrapCode};

function sqliteFixture(t) {
  const database = new DatabaseSync(':memory:');
  t.after(() => database.close());

  function execute(input) {
    const {sql, args = []} = typeof input === 'string' ? {sql: input} : input;
    const statement = database.prepare(sql);
    if (statement.columns().length > 0) return {rows: statement.all(...args)};
    return {rows: [], rowsAffected: statement.run(...args).changes};
  }

  function transaction() {
    database.exec('BEGIN IMMEDIATE');
    return {
      execute,
      batch: (statements) => statements.map(execute),
      commit: () => database.exec('COMMIT'),
      close: () => {
        if (database.isTransaction) database.exec('ROLLBACK');
      },
    };
  }

  return {
    execute,
    executeMultiple: (sql) => database.exec(sql),
    transaction,
    batch(statements) {
      const write = transaction();
      try {
        const results = write.batch(statements);
        write.commit();
        return results;
      } finally {
        write.close();
      }
    },
  };
}

async function fixture(t, {initialize = true} = {}) {
  // Run the production schema and SQL on SQLite without loading the local
  // libSQL addon or opening database files in the Windows test process.
  const db = sqliteFixture(t);
  if (initialize) await db.executeMultiple(schema);
  const notifications = [];
  const taskQueue = [];
  const worker = {
    ...env,
    SYNC_HUB: {
      idFromName: (id) => id,
      get: (id) => ({
        async fetch(url, options) {
          notifications.push({id, url, ...JSON.parse(options.body)});
          if (url.endsWith('/room/join')) return Response.json({ok: true}, {status: 201});
          return new Response(null, {status: 204});
        },
      }),
    },
  };
  async function call(method, path, {input, token} = {}) {
    const headers = new Headers();
    if (input !== undefined) headers.set('Content-Type', 'application/json');
    if (token) headers.set('Authorization', `Bearer ${token}`);
    const request = new Request(`https://worker.example${path}`, {
      method, headers, body: input === undefined ? undefined : JSON.stringify(input),
    });
    const res = await handle(request, worker, db, {waitUntil: (task) => taskQueue.push(task)});
    return {status: res.status, ...(await res.json())};
  }
  async function register() {
    const result = await call('POST', '/v1/auth/register', {input: {...account, bootstrapCode}});
    assert.equal(result.status, 201);
    return result;
  }
  return {db, call, register, notifications, taskQueue};
}

test('health reports schema readiness and schema can be applied twice', async (t) => {
  const {db, call} = await fixture(t, {initialize: false});
  const initial = await call('GET', '/health');
  assert.equal(initial.status, 503);
  assert.equal(initial.databaseReachable, true);
  assert.equal(initial.schemaReady, false);
  await db.executeMultiple(schema);
  await db.executeMultiple(schema);
  const ready = await call('GET', '/health');
  assert.equal(ready.status, 200);
  assert.equal(ready.schemaReady, true);
  assert.equal(ready.service, 'auralis-sync');
});

test('room invites require an authenticated account before forwarding a join', async t => {
  const {call, register, notifications} = await fixture(t);
  const code = 'ABCDEFGHJKLMNPQRSTUVW23456';
  const path = `/v1/rooms/${code}/join`;
  const input = {name: 'Listener', telegramReady: true};
  assert.equal((await call('POST', path, {input})).status, 401);
  assert.equal((await call('POST', path, {input, token: 'invalid'})).status, 401);
  assert.equal(notifications.length, 0);

  const {accessToken: token} = await register();
  assert.equal((await call('POST', path, {input: {name: 'Listener'}, token})).code, 'TELEGRAM_REQUIRED');
  assert.equal((await call('POST', path, {input, token})).status, 201);
  assert.equal((await call('POST', '/v1/rooms/invalid/upload', {input, token})).status, 404);
  assert.deepEqual(notifications, [{
    id: 'listen:ABCDEFGHJK',
    url: 'https://auralis.internal/room/join',
    name: 'Listener',
    inviteSecret: code.slice(10),
  }]);
});

test('first owner registration requires setup code and closes after one account', async (t) => {
  const {call, register} = await fixture(t);
  const incorrect = await call('POST', '/v1/auth/register', {input: {...account, bootstrapCode: 'a'.repeat(43)}});
  assert.equal(incorrect.code, 'INVALID_BOOTSTRAP_CODE');
  const owner = await register();
  assert.equal(owner.isOwner, true);
  assert.equal(owner.username, 'owner');
  const again = await call('POST', '/v1/auth/register', {
    input: {...account, username: 'other', bootstrapCode},
  });
  assert.equal(again.code, 'REGISTRATION_MANAGED');
});

test('refresh recovery returns the same replacement within the grace period', async (t) => {
  const {call, register} = await fixture(t);
  const owner = await register();
  const input = {refreshToken: owner.refreshToken, deviceId};
  const first = await call('POST', '/v1/auth/refresh', {input});
  assert.equal(first.status, 200);
  assert.notEqual(first.refreshToken, owner.refreshToken);
  const retry = await call('POST', '/v1/auth/refresh', {input});
  assert.equal(retry.refreshToken, first.refreshToken);
  const next = await call('POST', '/v1/auth/refresh', {input: {...input, refreshToken: first.refreshToken}});
  assert.equal(next.status, 200);
  assert.equal((await call('POST', '/v1/auth/refresh', {input})).status, 401);
  assert.equal((await call('POST', '/v1/auth/logout', {token: next.accessToken})).status, 200);
  assert.equal((await call('GET', '/v1/sync/status', {token: next.accessToken})).status, 401);
  assert.equal((await call('POST', '/v1/auth/refresh', {input: {...input, refreshToken: next.refreshToken}})).status, 401);
});

function favorite(baseVersion = 0) {
  const entityId = '-100123456:918';
  return {
    operationId: crypto.randomUUID(), entityType: 'favorites', entityId, operation: 'upsert',
    baseVersion, clientUpdatedAt: Date.now(), payload: {mediaId: entityId, favorite: true},
  };
}

test('favorites are idempotent, conflicts and deletes preserve versions, and pulls are ordered', async (t) => {
  const {call, register, notifications, taskQueue} = await fixture(t);
  const owner = await register();
  const token = owner.accessToken;
  const send = (...operations) => call('POST', '/v1/sync/push', {token, input: {operations}});
  const favoriteId = favorite();
  const first = await send(favoriteId);
  assert.equal(first.status, 200);
  assert.deepEqual(first.accepted, [{operationId: favoriteId.operationId, sequence: 1, version: 1}]);
  assert.deepEqual((await send(favoriteId)).accepted, first.accepted);

  assert.equal((await send({...favoriteId, clientUpdatedAt: 0})).code, 'OPERATION_ID_REUSED');
  assert.equal((await send(favorite())).conflicts[0].serverVersion, 1);
  const deletion = {...favorite(1), operation: 'delete', payload: null};
  const addedAgain = favorite(2);
  const edited = await send(deletion, addedAgain);
  assert.equal(edited.accepted.length, 2);
  assert.equal(edited.accepted[1].version, 3);

  const page = await call('GET', '/v1/sync/pull?cursor=0&limit=2', {token});
  assert.equal(page.cursor, 2);
  assert.equal(page.hasMore, true);
  assert.deepEqual(page.changes.map((change) => change.operation), ['upsert', 'delete']);
  assert.equal(page.changes[1].payload, null);
  const last = await call('GET', '/v1/sync/pull?cursor=2&limit=2', {token});
  assert.equal(last.cursor, 3);
  assert.equal(last.hasMore, false);
  assert.equal(last.changes[0].version, 3);
  await Promise.all(taskQueue);
  assert.equal(notifications.length, 2);
  assert.equal(notifications[0].id, owner.userId);
});

test('account isolation scopes favorites, receipts and owner actions', async (t) => {
  const {call, register} = await fixture(t);
  const owner = await register();
  const input = {...account, username: 'member', deviceId: 'another-device-123'};
  const created = await call('POST', '/v1/admin/accounts', {token: owner.accessToken, input});
  assert.equal(created.status, 201);
  const member = await call('POST', '/v1/auth/login', {input});
  assert.equal(member.status, 200);
  assert.equal(member.isOwner, false);
  const token = member.accessToken;
  assert.equal((await call('POST', '/v1/admin/accounts', {token, input})).status, 403);
  const operation = favorite();
  assert.equal((await call('POST', '/v1/sync/push', {token: owner.accessToken, input: {operations: [operation]}})).status, 200);
  assert.deepEqual((await call('GET', '/v1/sync/pull', {token})).changes, []);
  const memberPush = await call('POST', '/v1/sync/push', {token, input: {operations: [operation]}});
  assert.equal(memberPush.accepted[0].version, 1);
  assert.equal(memberPush.accepted[0].sequence, 2);
  assert.equal((await call('GET', '/v1/sync/status', {token: owner.accessToken})).serverCursor, 1);
});

test('the Worker rejects local paths, secrets, and unrecognized favorite fields before writing', async (t) => {
  const {call, register} = await fixture(t);
  const {accessToken: token} = await register();
  const item = favorite();
  const send = (...operations) => call('POST', '/v1/sync/push', {token, input: {operations}});
  assert.equal((await send(item, {...favorite(), entityId: 'file:///music/track.flac'})).code, 'INVALID_ENTITY_ID');
  assert.equal((await send({...item, entityType: 'preferences'})).code, 'INVALID_ENTITY_TYPE');
  assert.equal((await send({...item, payload: {...item.payload, password: 'test-only'}})).code, 'INVALID_FAVORITE');
  assert.equal((await call('GET', '/v1/sync/status', {token})).serverCursor, 0);
});

test('merge records retain unrelated fields, use CAS, and keep counter maxima on replay', async (t) => {
  const {call, register} = await fixture(t);
  const {accessToken: token} = await register();
  const digest = (await import('../src/crypto.ts')).digest;
  const create = async (path, value, baseVersion = 0, operation = 'upsert') => {
    const clientUpdatedAt = Date.now();
    return {
      operationId: crypto.randomUUID(), entityType: 'merge',
      entityId: await digest(JSON.stringify(path)), operation, baseVersion, clientUpdatedAt,
      payload: {path, editedAt: clientUpdatedAt, ...(operation === 'delete' ? {} : {value})},
    };
  };
  const push = (...operations) => call('POST', '/v1/sync/push', {token, input: {operations}});
  const volume = await create(['preference', 'volume'], 45);
  const sort = await create(['preference', 'librarySort'], 'title');
  assert.equal((await push(volume, sort)).accepted.length, 2);
  const stale = await create(['preference', 'volume'], 10);
  assert.equal((await push(stale)).conflicts[0].serverVersion, 1);
  const watchPath = ['watch', 'a'.repeat(32)];
  const activity = await create(watchPath, {source: 'local', milliseconds: 1200, plays: 2});
  const older = await create(watchPath, {source: 'local', milliseconds: 100, plays: 1}, 1);
  await push(activity);
  const accepted = (await push(older)).accepted;
  assert.deepEqual((await push(older)).accepted, accepted);
  const history = await call('GET', '/v1/sync/pull', {token});
  assert.equal(history.changes.length, 4);
  assert.equal(history.changes[1].payload.value, 'title');
  assert.deepEqual(history.changes.at(-1).payload.value, {source: 'local', milliseconds: 1200, plays: 2});
  assert.equal((await push(await create(watchPath, null, 2, 'delete'))).code, 'INVALID_DELETE');
  assert.equal((await call('POST', '/v1/sync/replace', {token, input: {}})).status, 410);
  assert.equal((await call('GET', '/health')).mergeProtocol, 1);
});
