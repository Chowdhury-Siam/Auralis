import {AccountStore,equal,profilePage} from './accounts.mjs';
import {TursoHttpError,TursoStore} from './turso.mjs';
const MAX_BODY = 2 * 1024 * 1024;
const VERSION = '0.1.378';
function withCapabilities(output, data) {
  const video = data.videoActivity === true, watching = data.videoWatching === true;
  const portable = data.portableV1 === true;
  const artistMerges = portable && data.artistMergesV1 === true;
  const records = Object.fromEntries(Object.entries(output.records).filter(([key]) => {
      const [kind, field, id] = JSON.parse(key);
      if (kind === 'portable') return portable && (artistMerges || (field !== 'artistMerge' && !(field === 'app' && id === 'autoMix')));
      if (kind === 'videoStats') return watching;
      if (kind === 'videoRecent' || kind === 'videoWatched') return video;
      return true;
    }));
  return {...output, records, ...(video ? {videoActivity: true} : {}),
    ...(watching ? {videoWatching: true} : {}), ...(portable ? {portableV1: true} : {}), ...(artistMerges ? {artistMergesV1:true} : {})};
}
export function validate(key, record) {
  let parts;
  try { parts = JSON.parse(key); } catch { throw new Error('Invalid record key'); }
  if (key.length > 600 || !Array.isArray(parts) || parts.length < 2 || parts.length > 3 || parts.some(p => typeof p !== 'string' || !p || p.length > 200) ||
      !record || Object.keys(record).sort().join(',') !== 'clock,device,value' || !Number.isSafeInteger(record.clock) || record.clock < 0 || !/^[a-f0-9]{32}$/.test(record.device) || new TextEncoder().encode(JSON.stringify(record)).length > 16000) throw new Error('Invalid record');
  const v = record.value, integer = n => Number.isSafeInteger(n) && n >= 0;
  switch (parts[0]) {
    case 'portable': {
      const domains = new Set(['app','video','visualizer','musicHidden','videoHidden',
        'channelSettings','subtitleStyle','controlLayouts','gestureOptions','videoDurations',
        'positions','bookmarks','orientations','skipSegments','musicPositions','musicSession',
        'watchingDay','content','contentPart','localVideo','playlistPhoto','offline','credential','artistMerge']);
      if (parts.length !== 3 || !domains.has(parts[1])) throw new Error('Invalid portable record');
      if (parts[1] === 'watchingDay' && (!/^\d{4}-\d{2}-\d{2}:[a-f0-9]{32}$/.test(parts[2]) ||
          !v || Object.keys(v).length !== 3 || !['telegram','local'].includes(v.source) ||
          !integer(v.milliseconds) || !integer(v.plays) || v.milliseconds > 2 ** 42 || v.plays > 2 ** 42)) throw new Error('Invalid watching day');
      if (parts[1] === 'artistMerge' && v !== null) {
        const name = text => typeof text === 'string' && text.trim() && text.length <= 200;
        if (!v || !name(v.target) || !Array.isArray(v.aliases) ||
            v.aliases.length < 1 || v.aliases.length > 40 || !v.aliases.every(name))
          throw new Error('Invalid artist merge');
      }
      if (parts[1] === 'app' && parts[2] === 'autoMix' && v !== null &&
          (!v || typeof v.v !== 'boolean')) throw new Error('Invalid AutoMix preference');
      if (parts[1] === 'credential' && v !== null &&
          (typeof v !== 'string' || !/^[A-Za-z0-9+/=]{40,15000}$/.test(v))) throw new Error('Invalid encrypted record');
      break;
    }
    case 'favorite': case 'playlist':
      if (parts.length !== 2 || (v !== true && v !== null) || (parts[0] === 'playlist' && parts[1].length > 60)) throw new Error('Invalid collection'); break;
    case 'entry':
      if (parts.length !== 3 || parts[1].length > 60 || (v !== null && (!integer(v) || v > 5000))) throw new Error('Invalid entry'); break;
    case 'recent': if (parts.length !== 2 || (v !== null && !integer(v))) throw new Error('Invalid recent'); break;
    case 'videoRecent': case 'videoWatched':
      if (parts.length !== 2 || !/^-?\d{1,19}:\d{1,19}$/.test(parts[1])) throw new Error('Invalid Telegram video');
      if (v === null) break;
      if (parts[0] === 'videoWatched') {
        if (v !== true) throw new Error('Invalid watched marker');
      } else if (!v || typeof v !== 'object' || Object.keys(v).length !== 4 ||
          typeof v.title !== 'string' || v.title.length > 512 ||
          typeof v.channel !== 'string' || v.channel.length > 256 ||
          !integer(v.openedAt) || v.openedAt > 8640000000000000 ||
          !integer(v.position) || v.position > 31536000000) {
        throw new Error('Invalid recently opened video');
      }
      break;
    case 'videoStats':
      if (parts.length !== 2 || !/^[a-f0-9]{32}$/.test(parts[1]) ||
          !v || Object.keys(v).length !== 3 || !['telegram','local'].includes(v.source) ||
          !integer(v.milliseconds) || v.milliseconds > 2 ** 42 ||
          !integer(v.plays) || v.plays > 2 ** 42) throw new Error('Invalid watching counter');
      break;
    case 'channel': if (parts.length !== 2 || !/^-?\d{1,16}$/.test(parts[1]) || (v !== null && (typeof v !== 'string' || v.length > 1000))) throw new Error('Invalid channel'); break;
    case 'pref':
      if (parts.length !== 2 || !({librarySort:['newest','oldest','title','artist','duration','mostPlayed'],repeatMode:['off','all','one']}[parts[1]] ?? []).includes(v)) throw new Error('Invalid preference'); break;
    case 'stats': case 'day':
      if (parts.length !== 3 || (parts[1] !== 'baseline' && !/^[a-f0-9]{32}$/.test(parts[1])) || !v || !integer(v.milliseconds) || !integer(v.plays)) throw new Error('Invalid listening component');
      const fields=parts[0] === 'stats' ? ['title','artist','source','milliseconds','plays','lastListened'] : ['milliseconds','plays'];
      if (Object.keys(v).some(field=>!fields.includes(field))) throw new Error('Unsupported listening field');
      if (parts[0] === 'stats') {
        for (const field of ['title','artist','source']) if (typeof v[field] !== 'string' || v[field].length > 1000) throw new Error('Invalid listening text');
        if (v.lastListened != null && (typeof v.lastListened !== 'string' || v.lastListened.length > 40 || !Number.isFinite(Date.parse(v.lastListened)))) throw new Error('Invalid listening date');
      } else if (!/^\d{4}-\d{2}-\d{2}$/.test(parts[2])) throw new Error('Invalid day');
      break;
    default: throw new Error('Unsupported record');
  }
}
export function merge(key, old, next) {
  validate(key, next);
  if (!old) return next;
  const wins = next.clock > old.clock || (next.clock === old.clock && next.device > old.device);
  let result = wins ? next : old;
  const [domain, field] = JSON.parse(key);
  if ((['stats','day','videoStats'].includes(domain) || (domain==='portable' && field==='watchingDay')) && old.value && next.value) result = {...result, value:{...result.value,
    milliseconds:Math.max(old.value.milliseconds,next.value.milliseconds), plays:Math.max(old.value.plays,next.value.plays)}};
  return result;
}
const json = (data, status=200) => Response.json(data,{status,headers:{'Cache-Control':'no-store'}});
async function body(request) {
  const reader = request.body?.getReader();
  if (!reader) throw new Error('Missing body');
  const chunks = []; let size=0;
  try {
    for (;;) {
      const {value,done} = await reader.read(); if (done) break;
      size += value.length; if (size > MAX_BODY) throw new Error('Request too large'); chunks.push(value);
    }
  } finally { reader.releaseLock(); }
  const bytes = new Uint8Array(size); let offset=0;
  for (const c of chunks) { bytes.set(c,offset);offset+=c.length; }
  return JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(bytes));
}
const listeningLifetime = 30 * 60 * 1000;
const listeningMediaId = /^-?\d{1,19}:\d{1,19}$/;

function listeningState(value, now) {
  if (!value || !Array.isArray(value.queue) || value.queue.length > 70 ||
      !value.queue.every(id => typeof id === 'string' && listeningMediaId.test(id)) ||
      !Number.isInteger(value.index) || value.index < -1 ||
      value.index >= value.queue.length || typeof value.playing !== 'boolean' ||
      !Number.isSafeInteger(value.position) || value.position < 0 ||
      value.position > 86400000) throw Error('Invalid listening state');
  return {queue:value.queue,index:value.index,position:value.position,
    playing:value.index >= 0 && value.playing,updatedAt:now};
}

export class AuralisRoom {
  constructor(state,env={}) {
    this.state=state; this.sql=state.storage.sql;this.env=env;this.scope=null;
    this.turso=env.TURSO_DATABASE_URL && env.TURSO_AUTH_TOKEN ? new TursoStore(env) : null;
    this.queue=Promise.resolve();this.initialized=false;
    this.sql.exec('CREATE TABLE IF NOT EXISTS room_flags (key TEXT PRIMARY KEY)');
    this.sql.exec('CREATE TABLE IF NOT EXISTS records (key TEXT PRIMARY KEY, value TEXT NOT NULL, revision INTEGER NOT NULL)');
    this.sql.exec('CREATE INDEX IF NOT EXISTS revisions ON records(revision)');
    this.sql.exec('CREATE TABLE IF NOT EXISTS meta (id INTEGER PRIMARY KEY, revision INTEGER NOT NULL)');
    this.sql.exec('INSERT OR IGNORE INTO meta VALUES(1,0)');
  }
  async listen(request) {
    const session = request.headers.get('X-Auralis-Session');
    const method = request.method;
    const signedIn = /^[a-f0-9]{64}$/.test(session ?? '');
    if (method !== 'GET' && !signedIn) return json({error:'Sign in again'},401);
    this.sql.exec('CREATE TABLE IF NOT EXISTS listening_session (id INTEGER PRIMARY KEY, host TEXT NOT NULL, expires INTEGER NOT NULL, value TEXT NOT NULL)');
    try {
      const data = ['POST','PUT'].includes(method) ? await body(request) : null;
      return this.state.storage.transactionSync(() => {
        const now = Date.now();
        const room = Array.from(this.sql.exec('SELECT host,expires,value FROM listening_session WHERE id=1'))[0];
        if (method === 'POST') {
          if (room) return json({error:'Room code is already in use'},409);
          const state = listeningState(data,now);
          if (data.sharedControls === true) state.revision = 0;
          this.sql.exec('INSERT INTO listening_session VALUES(1,?,?,?)',session,now+listeningLifetime,JSON.stringify(state));
          return json({host:true,canControl:true,state,now},201);
        }
        if (!room || room.expires <= now) return json({error:'Listening room expired or was closed'},404);
        const host = signedIn && room.host === session;
        const current = JSON.parse(room.value);
        const shared = Number.isSafeInteger(current.revision);
        const canControl = host || (shared && signedIn);
        if (method === 'GET') {
          if (shared && host && room.expires - now < listeningLifetime - 60000) {
            this.sql.exec('UPDATE listening_session SET expires=? WHERE id=1',now+listeningLifetime);
          }
          return json({host,canControl,state:current,now});
        }
        if (method === 'DELETE') {
          if (!host) return json({error:'Only the host can end this room'},403);
          this.sql.exec('DELETE FROM listening_session WHERE id=1');
          return json({ok:true});
        }
        if (method !== 'PUT') return json({error:'Method not allowed'},405);
        if (!canControl) return json({error:'Only the host can control this room'},403);
        if (shared && data?.revision !== current.revision) {
          return json({host,canControl,state:current,now,conflict:true});
        }
        const state = listeningState(data,now);
        if (shared) state.revision = current.revision + 1;
        this.sql.exec('UPDATE listening_session SET expires=?,value=? WHERE id=1',host ? now+listeningLifetime : room.expires,JSON.stringify(state));
        return json({host,canControl,state,now});
      });
    } catch (_) {
      return json({error:'Invalid listening state'},400);
    }
  }
  async fetch(request) {
    const path=new URL(request.url).pathname;
    if (path === '/_listen') return this.listen(request);
    if(path.startsWith('/_auth/') || path.startsWith('/v1/auth/') || path.startsWith('/v1/admin/') || path==='/v1/account' || path==='/v1/account/deployment' || path==='/v1/account/sync-key'||path==='/v1/account/devices' || path.startsWith('/v1/account/telegram')) return new AccountStore(this.state,this.env).fetch(request);
    if(this.scope===null){this.scope=request.headers.get('X-Auralis-Scope')||'';if(this.turso&&this.scope)this.turso=new TursoStore(this.env,fetch,this.scope);}
    if(path==='/_account/revoke') {for(const ws of this.state.getWebSockets()){try{if(!request.headers.get('X-Auralis-Session') || ws.deserializeAttachment?.()?.session===request.headers.get('X-Auralis-Session'))ws.close(1008,'Sign in again');}catch{}}return json({ok:true});}
    if(path==='/_account/erase') {
      const task=this.queue.then(async()=>{this.sql.exec("INSERT OR IGNORE INTO room_flags VALUES('deleted')");try{if(this.turso)await this.turso.clear();this.sql.exec('DELETE FROM records');this.sql.exec('UPDATE meta SET revision=0 WHERE id=1');for(const ws of this.state.getWebSockets())try{ws.close(1008,'Account deleted');}catch{}return json({ok:true});}catch{this.sql.exec("DELETE FROM room_flags WHERE key='deleted'");return json({error:'Could not delete cloud data. Retry.'},503);}});this.queue=task.catch(()=>{});return task;
    }
    if(Array.from(this.sql.exec("SELECT key FROM room_flags WHERE key='deleted'")).length)return json({error:'Account deleted'},410);
    if (path === '/v1/live' && request.headers.get('Upgrade')?.toLowerCase() === 'websocket') {
      if (this.state.getWebSockets().length >= 32) return json({error:'Too many devices'},429);
      const pair=new WebSocketPair(); this.state.acceptWebSocket(pair[1]);
      pair[1].serializeAttachment({session:request.headers.get('X-Auralis-Session'),expires:Number(request.headers.get('X-Auralis-Expires'))});
      pair[1].send('changed'); return new Response(null,{status:101,webSocket:pair[0]});
    }
    if (path !== '/v1/sync' || request.method !== 'POST') return json({error:'Not found'},404);
    try {
      const data=await body(request);
      if(Array.from(this.sql.exec("SELECT key FROM room_flags WHERE key='deleted'")).length)return json({error:'Account deleted'},410);
      if (!Number.isSafeInteger(data.cursor) || data.cursor < 0 || !data.ops || Array.isArray(data.ops) || Object.keys(data.ops).length > 100) throw new Error('Invalid sync request');
      for (const [key,value] of Object.entries(data.ops)) validate(key,value);
      if(this.turso) {
        let stage='initialize';
        const task=this.queue.then(async()=>{
          if(Array.from(this.sql.exec("SELECT key FROM room_flags WHERE key='deleted'")).length)throw new Error('Account deleted');
          // An older populated DO is never silently replaced by an empty database.
          if(Array.from(this.sql.exec('SELECT count(*) AS n FROM records'))[0].n) throw new Error('Legacy cloud data exists; deploy Turso under a new Worker name');
          if(!this.initialized) {await this.turso.initialize();this.initialized=true;}
          stage='sync';
          const {changed,output}=await this.turso.sync(data,merge);
          if(changed) this.broadcast();
          return json(withCapabilities(output, data));
        });
        this.queue=task.catch(()=>{});
        try {
          return await task;
        } catch (error) {
          const diagnostic={stage};
          if(error instanceof TursoHttpError) diagnostic.tursoStatus=error.status;
          console.warn('Auralis Turso sync failed',diagnostic);
          return json({error:'Turso sync is unavailable. Check the deployment and retry; local changes are kept.'},503);
        }
      }
      let changed=false;
      const output=this.state.storage.transactionSync(() => {
        let revision=Array.from(this.sql.exec('SELECT revision FROM meta WHERE id=1'))[0].revision;
        if (data.cursor > revision) throw new Error('Sync history changed; reconnect to merge this device');
        for (const [key,next] of Object.entries(data.ops)) {
          const raw=Array.from(this.sql.exec('SELECT value FROM records WHERE key=?',key))[0];
          const old=raw ? JSON.parse(raw.value) : null, result=merge(key,old,next);
          if (JSON.stringify(result) !== JSON.stringify(old)) {
            if (!old && Array.from(this.sql.exec('SELECT count(*) AS n FROM records'))[0].n >= 50000) throw new Error('Sync space is full');
            this.sql.exec('INSERT INTO records VALUES(?,?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value,revision=excluded.revision', key,JSON.stringify(result),++revision); changed=true;
          }
        }
        this.sql.exec('UPDATE meta SET revision=? WHERE id=1',revision);
        const rows=Array.from(this.sql.exec('SELECT key,value,revision FROM records WHERE revision>? ORDER BY revision LIMIT 200',data.cursor));
        const cursor=rows.length ? rows.at(-1).revision : revision;
        return {cursor,more:cursor<revision,records:Object.fromEntries(rows.map(r => [r.key,JSON.parse(r.value)]))};
      });
      if (changed) this.broadcast();
      return json(withCapabilities(output, data));
    } catch (error) { return json({error:error instanceof Error ? error.message : 'Invalid sync request'},400); }
  }
  broadcast() {for (const ws of this.state.getWebSockets()) {try {const auth=ws.deserializeAttachment?.();if(auth?.expires && auth.expires<=Date.now()/1000){ws.close(1008,'Sign in again');continue;}ws.send('changed');} catch { /* Polling retries disconnected peers. */ }}}
  webSocketMessage(socket,message) { if (message === 'ping') socket.send('pong'); }
  webSocketClose(socket,code) { socket.close(code,''); }
  webSocketError(socket) { try { socket.close(1011,''); } catch { /* Already closed. */ } }
}
export default {
 async fetch(request,env){
 const path=new URL(request.url).pathname,configured=/^[a-f0-9]{64}$/.test(env.AURALIS_SYNC_KEY??''),accounts=/^[a-f0-9]{64}$/.test(env.JWT_SECRET??'');
 const turso=Boolean(env.TURSO_DATABASE_URL&&env.TURSO_AUTH_TOKEN),partial=Boolean(env.TURSO_DATABASE_URL||env.TURSO_AUTH_TOKEN)&&!turso;
 const registry=()=>env.ROOM.get(env.ROOM.idFromName('account-registry'));
 const forward=(path,method=request.method,body)=>{const headers=new Headers(request.headers);headers.delete('Content-Length');return registry().fetch(new Request('https://internal'+path,{method,headers,...(body?{body}:{}),...(!body&& !['GET','HEAD'].includes(method)?{body:request.body,duplex:'half'}:{})}));};
 if((path==='/'||path==='/health')&&request.method==='GET'){const state=accounts?await (await forward('/_auth/status','GET')).json():{};return json({service:'auralis-sync',version:env.AURALIS_VERSION??VERSION,configured:configured&&!partial,backend:turso?'turso':'durable-object',accounts,ownerCreated:state.ownerCreated===true});}
 if(!configured)return json({error:'Sync service is not configured'},503);
 const key=await equal(request.headers.get('Authorization')??'',`Bearer ${env.AURALIS_SYNC_KEY}`);
 if(path==='/v1/info'&&request.method==='GET')return key?json({service:'auralis-sync',version:env.AURALIS_VERSION??VERSION,backend:turso?'turso':'durable-object'}):json({error:'Invalid setup secret'},401);
 if(partial)return json({error:'Turso configuration is incomplete'},503);
 if(accounts){
 if(path==='/profile'&&request.method==='GET')return profilePage();
 if(path==='/v1/bootstrap/deployment'&&request.method==='PUT')return key?forward('/_auth/bootstrap'):json({error:'Invalid setup secret'},401);
 if(path.startsWith('/v1/auth/')||path.startsWith('/v1/admin/')||(path==='/v1/account/deployment'||path==='/v1/account/sync-key'||path==='/v1/account/devices')||path.startsWith('/v1/account/telegram')||(path==='/v1/account'&&request.method==='GET'))return forward(path);
 if (path === '/v1/listen' || path.startsWith('/v1/listen/')) {
   const create = path === '/v1/listen' && request.method === 'POST';
   const code = create
     ? Array.from(crypto.getRandomValues(new Uint8Array(10)),b=>b.toString(16).padStart(2,'0')).join('')
     : /^\/v1\/listen\/([a-f0-9]{20})$/.exec(path)?.[1];
   if (!code || (!create && !['GET','PUT','DELETE'].includes(request.method)))
     return json({error:'Invalid room code or method'},400);
   let session;
   if (request.headers.has('Authorization')) {
     const verified = await forward('/_auth/session','GET');
     if (verified.ok) session = await verified.json();
   }
   if (request.method !== 'GET' && !session) return json({error:'Sign in again'},401);
   const room = env.ROOM.get(env.ROOM.idFromName('listen-'+code));
   const hasBody = create || request.method === 'PUT';
   const result = await room.fetch(new Request('https://internal/_listen',{
     method:request.method,headers:session ? {'X-Auralis-Session':session.jti} : {},
     ...(hasBody ? {body:request.body,duplex:'half'} : {}),
   }));
   if (!create || !result.ok) return result;
   return json({...await result.json(),code},201);
 }
 if(!['/v1/sync','/v1/live','/v1/account'].includes(path))return json({error:'Not found'},404);
 const session=await forward('/_auth/session','GET');let user;
 if(session.ok)user=await session.json();else{const state=await (await forward('/_auth/status','GET')).json();if(!key||state.ownerCreated)return json({error:'Sign in again'},401);user={room:'private-library',scope:''};}
 const room=env.ROOM.get(env.ROOM.idFromName(user.room)),headers=new Headers(request.headers);headers.set('X-Auralis-Scope',user.scope);headers.set('X-Auralis-Session',user.jti||'');headers.set('X-Auralis-Expires',String(user.expires||0));headers.delete('Content-Length');
 if(path==='/v1/account'&&request.method==='DELETE'){
 if(!user.id)return json({error:'Account sign-in required'},401);
 const confirm=await forward('/v1/auth/confirm','POST');if(!confirm.ok)return confirm;
 const erased=await room.fetch(new Request('https://internal/_account/erase',{method:'POST',headers}));if(!erased.ok)return erased;return forward('/_auth/delete','DELETE','{}');}
 if(path==='/v1/account')return json({error:'Not found'},404);
 return room.fetch(new Request(request,{headers}));
 }
 if(!key)return json({error:'Invalid sync key'},401);
 if(!['/v1/sync','/v1/live'].includes(path))return json({error:'Not found'},404);
 return env.ROOM.get(env.ROOM.idFromName('private-library')).fetch(request);
 }
};
