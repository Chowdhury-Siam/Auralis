import type {Client} from '@libsql/client/web';
import {authenticate, limit} from './auth.ts';
import {digest, token} from './crypto.ts';
import {ApiError, body, integer, json, matching, object} from './http.ts';

const roomCode = /^[A-HJ-NP-Z2-9]{26}$/;
const sessionToken = /^[A-Za-z0-9_-]{43}$/;
const telegramUsername = /^[A-Za-z0-9_]{5,32}$/;
const telegramInvite = /^https:\/\/t\.me\/(?:\+|joinchat\/)[A-Za-z0-9_-]{10,100}$/;
const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const codePrefixLength = 10;
const permissions = ['play', 'pause', 'seek', 'skip', 'queue'] as const;
const lifetime = 6 * 60 * 60_000;
const maxPosition = 24 * 60 * 60_000;
type Permission = typeof permissions[number];
type Member = {
  id: string; name: string; host: boolean; hash: string; permissions: Permission[];
  delivery?: {proof: string; track: string}[];
};
type TelegramSource = {
  chat: number; message: number; username?: string; invite?: string;
  bot?: {id: number; username: string}; cacheAllowed: boolean; owner: string;
};
type Track = {
  id: string; title: string; artist: string; duration: number;
  telegram: TelegramSource;
};
type Playback = {trackId: string | null; playing: boolean; position: number; updatedAt: number};
type Room = {
  inviteSecret: string; expiresAt: number; revision: number; members: Member[]; queue: Track[];
  playback: Playback; deliveryProtocol: 2;
};

function randomCode(length: number) {
  return Array.from(crypto.getRandomValues(new Uint8Array(length)), value => alphabet[value & 31]).join('');
}

function secret(request: Request) {
  const value = request.headers.get('Authorization') ?? '';
  return matching(value.startsWith('Bearer ') ? value.slice(7) : null, sessionToken, 'ROOM_SESSION_REQUIRED');
}

function label(value: unknown, max: number, empty = false): string {
  if (typeof value !== 'string') throw new ApiError(400, 'INVALID_NAME');
  const result = value.trim();
  if ((!empty && !result) || result.length > max ||
      /[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/u.test(result)) {
    throw new ApiError(400, 'INVALID_NAME');
  }
  return result;
}

function position(playback: Playback, now: number) {
  return Math.min(maxPosition, playback.position + (playback.playing ? Math.max(0, now - playback.updatedAt) : 0));
}

export async function roomRoute(
  request: Request, url: URL, db: Client, jwt: string, hub: DurableObjectNamespace | undefined, ip: string,
): Promise<Response> {
  if (!hub) throw new ApiError(503, 'ROOMS_UNAVAILABLE');
  if (request.method === 'POST' && url.pathname === '/v1/rooms') {
    const claims = await authenticate(db, jwt, request);
    await limit(db, 'room-create', ip, claims.sub);
    const input = await body(request);
    if (input.telegramReady !== true) throw new ApiError(400, 'TELEGRAM_REQUIRED');
    const name = label(input.name, 40);
    for (let attempt = 0; attempt < 3; attempt++) {
      const prefix = randomCode(codePrefixLength);
      const inviteSecret = randomCode(16);
      const result = await hub.get(hub.idFromName(`listen:${prefix}`)).fetch('https://auralis.internal/room/create', {
        method: 'POST', body: JSON.stringify({name, inviteSecret}), headers: {'Content-Type': 'application/json'},
      });
      if (result.status === 409) continue;
      if (!result.ok) return result;
      return json({...(await result.json<object>()), code: prefix + inviteSecret}, 201);
    }
    throw new ApiError(503, 'ROOMS_UNAVAILABLE');
  }
  const match = /^\/v1\/rooms\/([^/]+)\/(join|live|member|command)$/.exec(url.pathname);
  if (!match || !roomCode.test(match[1])) throw new ApiError(404, 'ROOM_NOT_FOUND');
  const [, code, operation] = match;
  const target = hub.get(hub.idFromName(`listen:${code.slice(0, codePrefixLength)}`));
  const internal = `https://auralis.internal/room/${operation}`;
  if (request.method === 'POST' && operation === 'join') {
    const claims = await authenticate(db, jwt, request);
    await limit(db, 'room-join', ip, claims.sub);
    const input = await body(request);
    if (input.telegramReady !== true) throw new ApiError(400, 'TELEGRAM_REQUIRED');
    return target.fetch(internal, {
      method: 'POST', body: JSON.stringify({name: label(input.name, 40), inviteSecret: code.slice(codePrefixLength)}),
      headers: {'Content-Type': 'application/json'},
    });
  }
  if (operation === 'join') throw new ApiError(404, 'NOT_FOUND');
  return target.fetch(new Request(internal, request));
}

export function invitation(code: string) {
  if (!roomCode.test(code)) return new Response(null, {status: 404});
  return new Response(`<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Auralis • Listen Together</title>
<style>body{margin:12vh auto;padding:24px;max-width:32rem;background:#15121c;color:#f4edf9;font:1rem system-ui}
input{box-sizing:border-box;width:100%;padding:12px;background:#2a2336;color:inherit;border:1px solid #a091b2;border-radius:12px}
button{padding:12px 18px;margin-top:12px;border:0;border-radius:100px;background:#dac0ff;color:#24103e;font:inherit}</style>
<h1>Listen Together</h1><p>In Auralis, open Listen Together from Music Home and paste this invite. Sign in to an Auralis account on this Worker to join.</p>
<input aria-label="Room invitation" readonly><button>Copy invitation</button><p role="status"></p>
<script>const field=document.querySelector('input');field.value=location.origin+location.pathname;
document.querySelector('button').onclick=async()=>{field.select();try{await navigator.clipboard.writeText(field.value);
document.querySelector('[role=status]').textContent='Invitation copied';}catch{document.querySelector('[role=status]').textContent='Select and copy the invitation above.';}};</script></html>`, {
    headers: {'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer',
      'Content-Security-Policy': "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; frame-ancestors 'none'"},
  });
}

export class ListenRoom {
  private pending = Promise.resolve();
  private readonly state: DurableObjectState;
  private readonly restConnections = new Map<string, number>();

  constructor(state: DurableObjectState) { this.state = state; }

  // Serialize read/modify/write operations even when validation or storage yields.
  private serial<T>(operation: () => Promise<T>): Promise<T> {
    const result = this.pending.then(operation);
    this.pending = result.then(() => {}, () => {});
    return result;
  }

  async fetch(request: Request): Promise<Response> {
    try {
      const [, , action] = new URL(request.url).pathname.split('/');
      const route = `${request.method} ${action}`;
      if (route === 'POST create' || route === 'POST join') {
        const input = await body(request);
        const inviteSecret = matching(input.inviteSecret, /^[A-HJ-NP-Z2-9]{16}$/, 'ROOM_NOT_FOUND');
        const bearer = token();
        const member: Member = {
          id: crypto.randomUUID(), name: label(input.name, 40), hash: await digest(bearer),
          host: action === 'create', permissions: [],
        };
        return await this.serial(async () => {
          let room: Room;
          if (member.host) {
            if (await this.state.storage.get('room')) throw new ApiError(409, 'ROOM_EXISTS');
            const now = Date.now();
            room = {inviteSecret, expiresAt: now + lifetime, revision: 0, members: [], queue: [], deliveryProtocol: 2,
              playback: {trackId: null, playing: false, position: 0, updatedAt: now}};
          } else {
            room = await this.read();
            if (room.inviteSecret !== inviteSecret) throw new ApiError(404, 'ROOM_NOT_FOUND');
            if (room.members.length >= 24) throw new ApiError(409, 'ROOM_FULL');
          }
          room.members.push(member);
          await this.save(room);
          return json({ok: true, deliveryProtocol: 2, memberId: member.id, roomToken: bearer, snapshot: this.snapshot(room, member.id)}, 201);
        });
      }
      const hash = await digest(secret(request));
      const input = route === 'POST command' ? await body(request) : {};
      return await this.serial(async () => {
        const room = await this.read();
        const member = this.member(room, hash);
        switch (route) {
          case 'GET live': {
            if (request.headers.get('Upgrade')?.toLowerCase() !== 'websocket') {
              throw new ApiError(426, 'WEBSOCKET_REQUIRED');
            }
            for (const existing of this.state.getWebSockets(member.id)) this.close(existing, 4000, 'Reconnected');
            const [client, server] = Object.values(new WebSocketPair());
            this.state.acceptWebSocket(server, [member.id]);
            server.serializeAttachment(member.id);
            this.publish(room);
            return new Response(null, {status: 101, webSocket: client});
          }
          case 'GET member': {
            const connected = this.connected(member.id);
            this.restConnections.set(member.id, Date.now());
            if (!connected) this.publish(room);
            return json({ok: true, snapshot: this.snapshot(room, member.id)});
          }
          case 'DELETE member':
            await this.remove(room, member);
            return json({ok: true});
          case 'POST command':
            if (this.restConnections.has(member.id) || input.transport === 'poll') {
              this.restConnections.set(member.id, Date.now());
            }
            await this.command(room, member, input);
            return json({ok: true, snapshot: this.snapshot(room, member.id)});
          default: throw new ApiError(404, 'NOT_FOUND');
        }
      });
    } catch (error) {
      if (error instanceof ApiError) return json({ok: false, code: error.code}, error.status);
      return json({ok: false, code: 'ROOM_BACKEND_ERROR'}, 503);
    }
  }

  private async read() {
    const room = await this.state.storage.get<Room>('room');
    if (!room || room.expiresAt <= Date.now()) throw new ApiError(404, 'ROOM_NOT_FOUND');
    if (room.deliveryProtocol !== 2) {
      await this.end(4002, 'Room ended during the Telegram delivery upgrade');
      throw new ApiError(404, 'ROOM_NOT_FOUND');
    }
    return room;
  }

  private member(room: Room, hash: string) {
    const member = room.members.find(item => item.hash === hash);
    if (!member) throw new ApiError(403, 'ROOM_SESSION_REVOKED');
    return member;
  }

  private allow(member: Member, permission: Permission) {
    if (!member.host && !member.permissions.includes(permission)) throw new ApiError(403, 'ROOM_PERMISSION_REQUIRED');
  }

  private connected(id: string) {
    return (this.restConnections.get(id) ?? 0) + 15_000 > Date.now() ||
      this.state.getWebSockets(id).some(socket => socket.readyState === WebSocket.OPEN);
  }

  private snapshot(room: Room, recipient?: string) {
    return {
      type: 'room', inviteSecret: room.inviteSecret, serverTime: Date.now(), expiresAt: room.expiresAt, revision: room.revision,
      playback: room.playback, queue: room.queue,
      botRequests: recipient ? room.members.flatMap(member => (member.delivery ?? [])
        .filter(request => room.queue.some(track => track.id === request.track && track.telegram.owner === recipient))
        .map(request => ({memberId: member.id, ...request}))) : [],
      members: room.members.map(item => ({
        id: item.id, name: item.name, host: item.host,
        permissions: item.host ? permissions : item.permissions,
        connected: this.connected(item.id),
      })),
    };
  }

  private publish(room: Room, excluding?: WebSocket) {
    const ids = new Set(room.members.map(member => member.id));
    for (const socket of this.state.getWebSockets()) {
      if (socket === excluding || socket.readyState !== WebSocket.OPEN) continue;
      const id = socket.deserializeAttachment() as string;
      if (!ids.has(id)) continue;
      try { socket.send(JSON.stringify(this.snapshot(room, id))); }
      catch { this.close(socket, 1011, 'Socket error'); }
    }
  }

  private close(socket: WebSocket, code: number, message: string) {
    try { socket.close(code, message); } catch { /* Connection already gone. */ }
  }

  private async schedule(room: Room) {
    const {trackId, playing, updatedAt, position: start} = room.playback;
    const track = room.queue.find(item => item.id === trackId);
    const ends = playing && track?.duration ? updatedAt + Math.max(1, track.duration - start) : room.expiresAt;
    const next = Math.min(ends, room.expiresAt);
    await this.state.storage.setAlarm(Math.max(Date.now() + 20, next));
  }

  private async save(room: Room) {
    room.revision++;
    await this.state.storage.put('room', room);
    await this.schedule(room);
    this.publish(room);
  }

  private select(room: Room, track: Track | undefined, playing: boolean, start = 0) {
    room.playback = {trackId: track?.id ?? null, playing: Boolean(track && playing), position: start, updatedAt: Date.now()};
  }

  private async command(room: Room, member: Member, input: Record<string, unknown>) {
    const action = input.action;
    const current = room.queue.find(item => item.id === room.playback.trackId);
    const now = Date.now();
    if (action === 'queueTelegram' || action === 'playTelegram') {
      this.allow(member, 'queue');
      const playNow = action === 'playTelegram';
      if (playNow) {
        this.allow(member, 'play');
        if (current) this.allow(member, 'skip');
      }
      this.queueTelegram(room, member, input, playNow, current);
    } else if (action === 'requestBot') {
      if (!Array.isArray(input.requests) || input.requests.length > 2) {
        throw new ApiError(400, 'INVALID_DELIVERY');
      }
      const requests = input.requests.map(value => {
        const request = object(value);
        const track = room.queue.find(item => item.id === request.track);
        if (!track?.telegram.bot || track.telegram.owner === member.id) {
          throw new ApiError(400, 'INVALID_DELIVERY');
        }
        return {track: track.id, proof: matching(request.proof, /^[A-Za-z0-9_-]{32}$/, 'INVALID_DELIVERY')};
      });
      if (JSON.stringify(member.delivery ?? []) === JSON.stringify(requests)) return;
      member.delivery = requests;
    } else if (action === 'permissions' || action === 'remove') {
      if (!member.host) throw new ApiError(403, 'HOST_REQUIRED');
      const target = room.members.find(item => item.id === input.memberId && !item.host);
      if (!target) throw new ApiError(404, 'PARTICIPANT_NOT_FOUND');
      if (action === 'remove') {
        room.inviteSecret = randomCode(16);
        return this.remove(room, target);
      }
      if (!Array.isArray(input.permissions) || input.permissions.length > permissions.length ||
          !input.permissions.every(permission => permissions.includes(permission))) {
        throw new ApiError(400, 'INVALID_PERMISSIONS');
      }
      target.permissions = permissions.filter(permission => (input.permissions as unknown[]).includes(permission));
    } else {
      if (input.trackId !== room.playback.trackId) throw new ApiError(409, 'PLAYBACK_CHANGED');
      if (action === 'play' || action === 'pause' || action === 'seek') {
        this.allow(member, action);
        if (!current) throw new ApiError(409, 'PLAYBACK_CHANGED');
        finalPlayback();
      } else if (action === 'skip') {
        this.allow(member, 'skip');
        const next = input.target == null
          ? room.queue[(current ? room.queue.indexOf(current) : -1) + 1]
          : room.queue.find(item => item.id === input.target);
        if (!next) throw new ApiError(409, 'PLAYBACK_CHANGED');
        this.select(room, next, room.playback.playing);
      } else if (action === 'duration') {
        if (!member.host) throw new ApiError(403, 'HOST_REQUIRED');
        if (!current || current.duration) return;
        current.duration = integer(input.position, 1, maxPosition);
      } else if (action === 'ended') {
        if (!member.host) throw new ApiError(403, 'HOST_REQUIRED');
        if (!current || current.duration || !room.playback.playing || position(room.playback, now) < 1_000) return;
        this.advance(room, current);
      } else throw new ApiError(400, 'INVALID_COMMAND');
    }
    await this.save(room);

    function finalPlayback() {
      const playback = room.playback;
      const end = current!.duration || maxPosition;
      const start = action === 'seek' ? integer(input.position, 0, end) : Math.min(end, position(playback, now));
      playback.position = action === 'play' && start >= end ? 0 : start;
      playback.playing = action === 'seek' ? playback.playing : action === 'play';
      playback.updatedAt = now;
    }
  }

  private queueTelegram(
    room: Room, member: Member, input: Record<string, unknown>, playNow: boolean, current?: Track,
  ) {
    const source = input.telegram as Record<string, unknown> | undefined;
    if (!source || typeof source !== 'object' || Array.isArray(source)) {
      throw new ApiError(400, 'INVALID_DELIVERY');
    }
    const bot = source.bot as Record<string, unknown> | undefined;
    const telegram: TelegramSource = {
      chat: integer(source.chat, Number.MIN_SAFE_INTEGER, -1),
      message: integer(source.message, 1, Number.MAX_SAFE_INTEGER),
      cacheAllowed: source.cacheAllowed === true, owner: member.id,
      ...(source.username == null ? {} : {
        username: matching(source.username, telegramUsername, 'INVALID_DELIVERY'),
      }),
      ...(source.invite == null ? {} : {
        invite: matching(source.invite, telegramInvite, 'INVALID_DELIVERY'),
      }),
      ...(bot == null ? {} : {bot: {
        id: integer(bot.id, 1, Number.MAX_SAFE_INTEGER),
        username: matching(bot.username, telegramUsername, 'INVALID_DELIVERY'),
      }}),
    };
    if (telegram.bot && room.queue.some(track => track.telegram.bot?.id === telegram.bot?.id &&
        track.telegram.owner !== member.id)) {
      throw new ApiError(409, 'BOT_IN_USE');
    }
    const track: Track = {
      id: crypto.randomUUID(), title: label(input.title, 160), artist: label(input.artist, 120, true),
      duration: integer(input.duration, 0, maxPosition), telegram,
    };
    if (playNow) {
      const existing = room.queue.find(item => item.telegram.owner === member.id &&
        item.telegram.chat === telegram.chat && item.telegram.message === telegram.message);
      if (existing && existing === current) {
        this.select(room, existing, true);
        return;
      }
      if (existing) {
        room.queue.splice(room.queue.indexOf(existing), 1);
      } else if (room.queue.length >= 40) {
        if (!current || room.queue[0] === current) throw new ApiError(409, 'ROOM_QUEUE_LIMIT');
        room.queue.shift();
      }
      const next = existing ?? track;
      room.queue.splice(current ? room.queue.indexOf(current) + 1 : 0, 0, next);
      this.select(room, next, true);
    } else {
      if (room.queue.length >= 40) throw new ApiError(409, 'ROOM_QUEUE_LIMIT');
      room.queue.push(track);
      if (!current) this.select(room, track, false);
    }
  }

  private advance(room: Room, track: Track) {
    const next = room.queue[room.queue.indexOf(track) + 1];
    this.select(room, next ?? track, !!next, next ? 0 : track.duration || position(room.playback, Date.now()));
  }

  private async remove(room: Room, member: Member) {
    this.restConnections.delete(member.id);
    if (member.host) return this.end(4002, 'Room ended');
    room.members = room.members.filter(item => item.id !== member.id);
    await this.save(room);
    for (const socket of this.state.getWebSockets(member.id)) this.close(socket, 4003, 'Room session removed');
  }

  private async end(code: number, reason: string) {
    this.restConnections.clear();
    await this.state.storage.deleteAll();
    await this.state.storage.deleteAlarm();
    for (const socket of this.state.getWebSockets()) this.close(socket, code, reason);
  }

  webSocketMessage(socket: WebSocket, message: string | ArrayBuffer) {
    if (typeof message !== 'string' || !/^ping:\d{1,16}$/.test(message)) return;
    socket.send(JSON.stringify({type: 'pong', sent: Number(message.slice(5)), serverTime: Date.now()}));
  }

  webSocketClose(socket: WebSocket, code: number) {
    this.close(socket, code >= 1000 && ![1004, 1005, 1006, 1015].includes(code) ? code : 1000, '');
    return this.serial(async () => {
      const room = await this.state.storage.get<Room>('room');
      if (room && room.deliveryProtocol === 2 && room.expiresAt > Date.now()) {
        this.publish(room, socket);
      }
    });
  }

  alarm() {
    return this.serial(async () => {
      const room = await this.state.storage.get<Room>('room');
      const now = Date.now();
      if (!room || room.deliveryProtocol !== 2 || room.expiresAt <= now) return this.end(4002, 'Room expired');

      const current = room.queue.find(track => track.id === room.playback.trackId);
      if (current?.duration && room.playback.playing && position(room.playback, now) >= current.duration) {
        this.advance(room, current);
        await this.save(room);
      } else await this.schedule(room);
    });
  }
}
