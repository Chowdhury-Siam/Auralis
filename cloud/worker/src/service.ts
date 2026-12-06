import type {Client} from '@libsql/client/web';
import {authenticate, createUser, login, logout, refresh, register} from './auth.ts';
import {readiness} from './db.ts';
import {ApiError, body, json} from './http.ts';
import {pull, push, status} from './sync.ts';
import {invitation, roomRoute} from './rooms.ts';

export type Env = {
  AURALIS_WORKER_VERSION: string;
  TURSO_DATABASE_URL?: string;
  TURSO_AUTH_TOKEN?: string;
  JWT_SECRET?: string;
  OWNER_BOOTSTRAP_CODE?: string;
  SYNC_HUB?: DurableObjectNamespace;
};

export async function handle(
  request: Request,
  env: Env,
  db: Client | undefined,
  ctx: Pick<ExecutionContext, 'waitUntil'>,
): Promise<Response> {
  const url = new URL(request.url);
  const route = `${request.method} ${url.pathname}`;
  const secret = env.JWT_SECRET;
  const bootstrap = env.OWNER_BOOTSTRAP_CODE;
  const configured = Boolean(db && secret && secret.length >= 32 && bootstrap && /^[A-Za-z0-9_-]{43}$/.test(bootstrap));
  try {
    if (route === 'GET /') return json({service: 'auralis-sync', workerVersion: env.AURALIS_WORKER_VERSION});
    if (route === 'GET /health') {
      let databaseReachable = false;
      let probe = {schemaReady: false, missingTables: [] as string[]};
      if (db) {
        try {
          await db.execute('SELECT 1');
          databaseReachable = true;
          probe = await readiness(db);
        } catch {
          // A public readiness endpoint must never expose database errors.
        }
      }
      const realtimeSyncAvailable = Boolean(env.SYNC_HUB);
      const ok = configured && databaseReachable && probe.schemaReady && realtimeSyncAvailable;
      return json({
        service: 'auralis-sync', workerVersion: env.AURALIS_WORKER_VERSION,
        registrationMode: 'first-user', mergeProtocol: 1, configured, databaseReachable,
        realtimeSyncAvailable, listenTogetherProtocol: realtimeSyncAvailable ? 2 : 0, ...probe, ok,
      }, ok ? 200 : 503);
    }
    if (route === 'POST /v1/sync/replace') throw new ApiError(410, 'REPLACE_DISABLED');
    if (!configured || !db || !secret || !bootstrap) throw new ApiError(503, 'WORKER_NOT_CONFIGURED');
    const ip = request.headers.get('CF-Connecting-IP') ?? 'unknown';
    if (request.method === 'GET' && url.pathname.startsWith('/listen/')) return invitation(url.pathname.slice(8));
    if (url.pathname === '/v1/rooms' || url.pathname.startsWith('/v1/rooms/')) {
      return await roomRoute(request, url, db, secret, env.SYNC_HUB, ip);
    }
    if (route === 'POST /v1/auth/register') return json(await register(db, secret, bootstrap, await body(request), ip), 201);
    if (route === 'POST /v1/auth/login') return json(await login(db, secret, await body(request), ip));
    if (route === 'POST /v1/auth/refresh') return json(await refresh(db, secret, await body(request)));

    const claims = await authenticate(db, secret, request);
    const hub = () => env.SYNC_HUB?.get(env.SYNC_HUB.idFromName(claims.sub));
    const signal = (path: string) => {
      const target = hub();
      if (target) {
        ctx.waitUntil(target.fetch(`https://auralis.internal/${path}`, {
          method: 'POST', body: JSON.stringify({deviceId: claims.deviceId, sid: claims.sid}),
        }).catch(() => {}));
      }
    };
    switch (route) {
      case 'POST /v1/auth/logout':
        await logout(db, claims);
        signal('revoke');
        return json({ok: true});
      case 'POST /v1/admin/accounts':
        return json(await createUser(db, claims, await body(request)), 201);
      case 'GET /v1/sync/status':
        return json(await status(db, claims));
      case 'GET /v1/sync/pull':
        return json(await pull(db, claims, url));
      case 'POST /v1/sync/push': {
        const {changed, ...receipt} = await push(db, claims, await body(request));
        if (changed) signal('notify');
        return json({ok: true, ...receipt});
      }
      case 'GET /v1/sync/live': {
        const target = hub();
        if (!target) throw new ApiError(503, 'REALTIME_UNAVAILABLE');
        if (request.headers.get('Upgrade')?.toLowerCase() !== 'websocket') {
          throw new ApiError(426, 'WEBSOCKET_REQUIRED');
        }
        const query = new URLSearchParams({
          deviceId: claims.deviceId, sid: claims.sid, exp: String(claims.exp),
        });
        return target.fetch(`https://auralis.internal/live?${query}`, {headers: {Upgrade: 'websocket'}});
      }
      default:
        throw new ApiError(404, 'NOT_FOUND');
    }
  } catch (error) {
    if (error instanceof ApiError) return json({ok: false, code: error.code}, error.status);
    return json({ok: false, code: 'BACKEND_ERROR'}, 503);
  }
}
