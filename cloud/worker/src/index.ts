import {createClient} from '@libsql/client/web';
import type {Client} from '@libsql/client/web';
import {handle} from './service.ts';
import type {Env} from './service.ts';

export {SyncHub} from './hub.ts';

export default {
  async fetch(request, env, ctx) {
    let db: Client | undefined;
    try {
      const url = new URL(env.TURSO_DATABASE_URL ?? '');
      if (url.protocol === 'https:' && env.TURSO_AUTH_TOKEN) {
        db = createClient({url: url.href, authToken: env.TURSO_AUTH_TOKEN});
      }
    } catch {
      // /health reports invalid or absent configuration through the same API.
    }
    try {
      return await handle(request, env, db, ctx);
    } finally {
      db?.close();
    }
  },
} satisfies ExportedHandler<Env>;
