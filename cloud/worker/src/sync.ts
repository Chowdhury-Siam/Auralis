import type {Client, InStatement} from '@libsql/client/web';
import {checkSession} from './auth.ts';
import {digest} from './crypto.ts';
import type {Claims} from './crypto.ts';
import {write} from './db.ts';
import {ApiError, integer, matching, object, opaqueId} from './http.ts';

const maxVersion = Number.MAX_SAFE_INTEGER;
const favoriteId = /^(?:-?\d{1,19}:\d{1,19}|media:[a-f0-9]{64})$/;

function operation(value: unknown) {
  const item = object(value);
  const operationId = matching(item.operationId, opaqueId, 'INVALID_OPERATION_ID');
  const entityType = matching(item.entityType, /^favorites$/, 'INVALID_ENTITY_TYPE');
  const entityId = matching(item.entityId, favoriteId, 'INVALID_ENTITY_ID');
  const operation = matching(item.operation, /^(upsert|delete)$/, 'INVALID_OPERATION');
  const baseVersion = integer(item.baseVersion, 0, maxVersion - 1);
  const clientUpdatedAt = integer(item.clientUpdatedAt, 0, maxVersion);
  let payload: {mediaId: string; favorite: true} | null = null;
  if (operation === 'upsert') {
    const input = object(item.payload);
    if (input.mediaId !== entityId || input.favorite !== true || Object.keys(input).length !== 2) {
      throw new ApiError(400, 'INVALID_FAVORITE');
    }
    payload = {mediaId: entityId, favorite: true};
  } else if (item.payload != null) {
    throw new ApiError(400, 'INVALID_DELETE');
  }
  return {operationId, entityType, entityId, operation, baseVersion, clientUpdatedAt, payload};
}

export async function push(db: Client, claims: Claims, body: Record<string, unknown>) {
  if (!Array.isArray(body.operations) || body.operations.length < 1 || body.operations.length > 25) {
    throw new ApiError(400, 'INVALID_BATCH_SIZE');
  }
  const operations = body.operations.map(operation);
  const ids = new Set(operations.map((item) => item.operationId));
  if (ids.size !== operations.length) throw new ApiError(400, 'DUPLICATE_OPERATION_ID');
  const fingerprints = await Promise.all(operations.map((item) => digest(JSON.stringify(item))));
  return write(db, async (tx) => {
    await checkSession(tx, claims);
    const accepted: {operationId: string; sequence: number; version: number}[] = [];
    const conflicts: {operationId: string; entityType: string; entityId: string; serverVersion: number}[] = [];
    const entityIds = [...new Set(operations.map((item) => item.entityId))];
    const result = await tx.batch([
      {
        sql: `SELECT operation_id, fingerprint, sequence, version FROM processed_operations
          WHERE user_id=? AND operation_id IN (${operations.map(() => '?').join(',')})`,
        args: [claims.sub, ...ids],
      },
      {
        sql: `SELECT entity_id, version FROM sync_entities WHERE user_id=? AND entity_type='favorites'
          AND entity_id IN (${entityIds.map(() => '?').join(',')})`,
        args: [claims.sub, ...entityIds],
      },
    ]);
    const receipts = new Map(result[0].rows.map((row) => [row.operation_id, row]));
    const versions = new Map(result[1].rows.map((row) => [row.entity_id, Number(row.version)]));
    const updates: InStatement[] = [];
    const pending: {operationId: string; version: number; resultIndex: number}[] = [];
    const now = Date.now();
    for (const [index, item] of operations.entries()) {
      const {operationId, entityId, entityType, operation, payload} = item;
      const fingerprint = fingerprints[index];
      const receipt = receipts.get(operationId);
      if (receipt) {
        if (receipt.fingerprint !== fingerprint) throw new ApiError(409, 'OPERATION_ID_REUSED');
        accepted.push({operationId, sequence: Number(receipt.sequence), version: Number(receipt.version)});
        continue;
      }
      const serverVersion = versions.get(entityId) ?? 0;
      if (serverVersion !== item.baseVersion) {
        conflicts.push({operationId, entityType, entityId, serverVersion});
        continue;
      }
      const version = serverVersion + 1;
      versions.set(entityId, version);
      const key = [claims.sub, entityType, entityId];
      const payloadJson = payload === null ? null : JSON.stringify(payload);
      pending.push({operationId, version, resultIndex: updates.length + 1});
      updates.push(
        {
          sql: `INSERT INTO sync_entities VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT (user_id, entity_type, entity_id) DO UPDATE SET
            version=excluded.version, payload_json=excluded.payload_json,
            deleted_at=excluded.deleted_at, updated_at=excluded.updated_at`,
          args: [...key, version, payloadJson, operation === 'delete' ? now : null, now],
        },
        {
          sql: `INSERT INTO sync_changes
            (user_id, entity_type, entity_id, operation, version, payload_json, device_id, operation_id, changed_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING sequence`,
          args: [...key, operation, version, payloadJson, claims.deviceId, operationId, now],
        },
        {
          // This statement immediately follows the change insert on the same
          // transaction connection.
          sql: `INSERT INTO processed_operations (user_id, operation_id, fingerprint, sequence, version)
            VALUES (?, ?, ?, last_insert_rowid(), ?)`,
          args: [claims.sub, operationId, fingerprint, version],
        },
      );
    }
    if (updates.length) {
      const saved = await tx.batch(updates);
      for (const {operationId, version, resultIndex} of pending) {
        accepted.push({operationId, version, sequence: Number(saved[resultIndex].rows[0].sequence)});
      }
    }
    return {accepted, conflicts, changed: updates.length > 0};
  });
}

export async function pull(db: Client, claims: Claims, url: URL) {
  const cursor = integer(Number(matching(url.searchParams.get('cursor') ?? '0', /^\d{1,16}$/, 'INVALID_CURSOR')), 0, maxVersion);
  const limit = integer(Number(matching(url.searchParams.get('limit') ?? '100', /^\d{1,3}$/, 'INVALID_LIMIT')), 1, 100);
  const {rows} = await db.execute({
    sql: `SELECT sequence, entity_type, entity_id, operation, version, payload_json, device_id, operation_id, changed_at
      FROM sync_changes WHERE user_id=? AND sequence>? ORDER BY sequence LIMIT ?`,
    args: [claims.sub, cursor, limit + 1],
  });
  const changes = rows.slice(0, limit).map((row) => ({
    sequence: Number(row.sequence), version: Number(row.version), changedAt: Number(row.changed_at),
    entityType: row.entity_type, entityId: row.entity_id, operation: row.operation,
    deviceId: row.device_id, operationId: row.operation_id,
    payload: row.payload_json === null ? null : JSON.parse(String(row.payload_json)),
  }));
  return {ok: true, cursor: changes.at(-1)?.sequence ?? cursor, hasMore: rows.length > limit, changes};
}

export async function status(db: Client, claims: Claims) {
  const [result] = await db.batch([
    {sql: 'SELECT coalesce(max(sequence), 0) AS cursor FROM sync_changes WHERE user_id=?', args: [claims.sub]},
    {sql: 'UPDATE devices SET last_seen_at=? WHERE user_id=? AND id=?', args: [Date.now(), claims.sub, claims.deviceId]},
  ], 'write');
  return {ok: true, userId: claims.sub, deviceId: claims.deviceId, serverCursor: Number(result.rows[0].cursor)};
}
