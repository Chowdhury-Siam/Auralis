import type {Client, Transaction} from '@libsql/client/web';
import {digest, passwordHash, passwordMatches, replacement, secretMatches, sign, token, verify} from './crypto.ts';
import type {Claims} from './crypto.ts';
import {ApiError, matching, opaqueId} from './http.ts';
import {write} from './db.ts';

const accessTtl = 900;
const refreshTtl = 30 * 86400_000;
const retryWindow = 120_000;
const windowMs = 15 * 60_000;
const tokenPattern = /^[A-Za-z0-9_-]{43}$/;
const ownerKey = 'deployment_owner_user_id';

function credentials(input: Record<string, unknown>) {
  const username = typeof input.username === 'string' ? input.username.trim().toLowerCase() : '';
  matching(username, /^[a-z0-9][a-z0-9._-]{1,30}[a-z0-9]$/, 'INVALID_USERNAME');
  const password = input.password;
  if (typeof password !== 'string' || password.length < 8 || password.length > 256) {
    throw new ApiError(400, 'INVALID_PASSWORD');
  }
  return {username, password};
}

function deviceDetails(input: Record<string, unknown>) {
  const id = matching(input.deviceId, opaqueId, 'INVALID_DEVICE');
  const platform = matching(input.platform, /^(android|windows)$/, 'INVALID_DEVICE');
  const name = matching(input.deviceName, /^[^\x00-\x1f\x7f]{1,80}$/, 'INVALID_DEVICE');
  return {id, name, platform};
}

export async function limit(db: Client, route: string, ip: string, username: string): Promise<void> {
  const keys = [
    {value: await digest(`${route}:ip:${ip}`), max: 12},
    {value: await digest(`${route}:username:${username}`), max: 30},
  ];
  const now = Date.now();
  const attempts = await db.batch(keys.map(({value}) => ({
    sql: `INSERT INTO rate_limits (key, window_start, count) VALUES (?, ?, 1)
      ON CONFLICT (key) DO UPDATE SET
      count = CASE WHEN window_start <= ? THEN 1 ELSE min(count + 1, 1000) END,
      window_start = CASE WHEN window_start <= ? THEN excluded.window_start ELSE window_start END
      RETURNING count`,
    args: [value, now, now - windowMs, now - windowMs],
  })), 'write');
  if (Math.random() < 0.01) {
    await db.execute({sql: 'DELETE FROM rate_limits WHERE window_start <= ?', args: [now - windowMs]});
  }
  if (attempts.some((attempt, index) => Number(attempt.rows[0].count) > keys[index].max)) {
    throw new ApiError(429, 'RATE_LIMITED');
  }
}

async function newSession(tx: Transaction, userId: string, device: ReturnType<typeof deviceDetails>) {
  const now = Date.now();
  await tx.execute({
    sql: `INSERT INTO devices (user_id, id, name, platform, last_seen_at) VALUES (?, ?, ?, ?, ?)
      ON CONFLICT (user_id, id) DO UPDATE SET name=excluded.name,
      platform=excluded.platform, last_seen_at=excluded.last_seen_at`,
    args: [userId, device.id, device.name, device.platform, now],
  });
  await tx.execute({
    sql: 'DELETE FROM sessions WHERE user_id=? AND device_id=?',
    args: [userId, device.id],
  });
  const sid = crypto.randomUUID();
  const refreshToken = token();
  await tx.execute({
    sql: 'INSERT INTO sessions (id, user_id, device_id, refresh_hash, expires_at) VALUES (?, ?, ?, ?, ?)',
    args: [sid, userId, device.id, await digest(refreshToken), now + refreshTtl],
  });
  return {sid, userId, deviceId: device.id, refreshToken};
}

async function response(
  secret: string,
  session: {sid: string; userId: string; deviceId: string; refreshToken: string},
  username: string,
  isOwner: boolean,
) {
  const exp = Math.floor(Date.now() / 1000) + accessTtl;
  const {userId, deviceId, sid, refreshToken} = session;
  return {
    ok: true, userId, deviceId, username, isOwner, refreshToken, expiresAt: exp * 1000,
    accessToken: await sign(secret, {sub: userId, deviceId, sid, exp}),
  };
}

export async function register(
  db: Client, secret: string, bootstrap: string,
  input: Record<string, unknown>, ip: string,
) {
  const {username, password} = credentials(input);
  const device = deviceDetails(input);
  const code = matching(input.bootstrapCode, tokenPattern, 'INVALID_BOOTSTRAP_CODE');
  await limit(db, 'register', ip, username);
  if (!await secretMatches(bootstrap, code)) throw new ApiError(403, 'INVALID_BOOTSTRAP_CODE');
  const hash = await passwordHash(password);
  const userId = crypto.randomUUID();
  const session = await write(db, async (tx) => {
    const {rows} = await tx.execute('SELECT 1 FROM users LIMIT 1');
    if (rows.length) throw new ApiError(403, 'REGISTRATION_MANAGED');
    await tx.execute({
      sql: 'INSERT INTO users (id, username, password_hash, created_at) VALUES (?, ?, ?, ?)',
      args: [userId, username, hash, Date.now()],
    });
    await tx.execute({
      sql: 'INSERT INTO worker_state (key, value) VALUES (?, ?)',
      args: [ownerKey, userId],
    });
    return newSession(tx, userId, device);
  });
  return response(secret, session, username, true);
}

export async function login(db: Client, secret: string, input: Record<string, unknown>, ip: string) {
  const {username, password} = credentials(input);
  const device = deviceDetails(input);
  await limit(db, 'login', ip, username);
  const {rows: [user]} = await db.execute({
    sql: 'SELECT id, password_hash FROM users WHERE username=?',
    args: [username],
  });
  if (!await passwordMatches(password, typeof user?.password_hash === 'string' ? user.password_hash : undefined)) {
    throw new ApiError(401, 'INVALID_CREDENTIALS');
  }
  const id = String(user.id);
  const {session, isOwner} = await write(db, async (tx) => {
    const {rows} = await tx.execute({
      sql: 'SELECT 1 FROM users WHERE id=? AND password_hash=?',
      args: [id, user.password_hash],
    });
    if (!rows.length) throw new ApiError(401, 'INVALID_CREDENTIALS');
    return {session: await newSession(tx, id, device), isOwner: await owner(tx, id)};
  });
  return response(secret, session, username, isOwner);
}

async function owner(db: Client | Transaction, userId: string): Promise<boolean> {
  const {rows: [row]} = await db.execute({
    sql: 'SELECT value FROM worker_state WHERE key=?',
    args: [ownerKey],
  });
  return row?.value === userId;
}

export async function checkSession(db: Client | Transaction, claims: Claims) {
  const {rows: [row]} = await db.execute({
    sql: 'SELECT 1 FROM sessions WHERE id=? AND user_id=? AND device_id=? AND expires_at>?',
    args: [claims.sid, claims.sub, claims.deviceId, Date.now()],
  });
  if (!row) throw new ApiError(401, 'UNAUTHORIZED');
}

export async function authenticate(db: Client, secret: string, request: Request): Promise<Claims> {
  const bearer = request.headers.get('Authorization');
  const claims = bearer?.startsWith('Bearer ') ? await verify(secret, bearer.slice(7)) : null;
  if (!claims) throw new ApiError(401, 'UNAUTHORIZED');
  await checkSession(db, claims);
  return claims;
}

export async function refresh(db: Client, secret: string, input: Record<string, unknown>) {
  const deviceId = matching(input.deviceId, opaqueId, 'INVALID_DEVICE');
  const old = matching(input.refreshToken, tokenPattern, 'INVALID_REFRESH_TOKEN');
  const refreshToken = await replacement(secret, old);
  const previousHash = await digest(old);
  const replacementHash = await digest(refreshToken);
  const data = await write(db, async (tx) => {
    const now = Date.now();
    const {rows: [current]} = await tx.execute({
      sql: 'SELECT id FROM sessions WHERE device_id=? AND refresh_hash=? AND expires_at>?',
      args: [deviceId, previousHash, now],
    });
    if (current) {
      await tx.execute({
        sql: 'UPDATE sessions SET refresh_hash=?, expires_at=? WHERE id=?',
        args: [replacementHash, now + refreshTtl, current.id],
      });
      await tx.execute({sql: 'DELETE FROM refresh_receipts WHERE session_id=?', args: [current.id]});
      await tx.execute({
        sql: 'INSERT INTO refresh_receipts VALUES (?, ?, ?, ?)',
        args: [previousHash, current.id, replacementHash, now + retryWindow],
      });
    }
    const {rows: [session]} = await tx.execute({
      sql: `SELECT s.id, s.user_id, u.username FROM refresh_receipts r
        JOIN sessions s ON s.id=r.session_id AND s.refresh_hash=r.replacement_hash
        JOIN users u ON u.id=s.user_id
        WHERE r.previous_hash=? AND r.replacement_hash=? AND r.expires_at>?
        AND s.device_id=? AND s.expires_at>?`,
      args: [previousHash, replacementHash, now, deviceId, now],
    });
    if (!session) throw new ApiError(401, 'INVALID_REFRESH_TOKEN');
    const userId = String(session.user_id);
    return {sid: String(session.id), userId, username: String(session.username), isOwner: await owner(tx, userId)};
  });
  return response(secret, {...data, deviceId, refreshToken}, data.username, data.isOwner);
}

export async function logout(db: Client, claims: Claims) {
  await db.batch([
    {sql: 'DELETE FROM refresh_receipts WHERE session_id=?', args: [claims.sid]},
    {sql: 'DELETE FROM sessions WHERE id=? AND user_id=?', args: [claims.sid, claims.sub]},
  ], 'write');
}

export async function createUser(db: Client, claims: Claims, input: Record<string, unknown>) {
  if (!await owner(db, claims.sub)) throw new ApiError(403, 'OWNER_REQUIRED');
  const {username, password} = credentials(input);
  const hash = await passwordHash(password);
  return write(db, async (tx) => {
    await checkSession(tx, claims);
    if (!await owner(tx, claims.sub)) throw new ApiError(403, 'OWNER_REQUIRED');
    const id = crypto.randomUUID();
    const result = await tx.execute({
      sql: `INSERT INTO users (id, username, password_hash, created_at) VALUES (?, ?, ?, ?)
        ON CONFLICT (username) DO NOTHING`,
      args: [id, username, hash, Date.now()],
    });
    if (!result.rowsAffected) throw new ApiError(409, 'USERNAME_TAKEN');
    return {ok: true, userId: id, username};
  });
}
