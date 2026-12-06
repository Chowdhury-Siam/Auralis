import type {Client} from '@libsql/client/web';
import {authenticate, limit} from './auth.ts';
import {digest, token} from './crypto.ts';
import {ApiError, body, integer, json, matching} from './http.ts';

const roomCode = /^[A-HJ-NP-Z2-9]{26}$/;
const mediaId = /^[a-f0-9-]{36}$/;
const sessionToken = /^[A-Za-z0-9_-]{43}$/;
const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const codePrefixLength = 10;
const permissions = ['play', 'pause', 'seek', 'skip', 'queue'] as const;
const chunkSize = 1024 * 1024;
const maxTrack = 48 * chunkSize;
const maxRoomBytes = 192 * chunkSize;
const lifetime = 6 * 60 * 60_000;
const maxPosition = 24 * 60 * 60_000;
const mimeTypes = ['audio/mpeg', 'audio/flac', 'audio/mp4', 'audio/aac', 'audio/ogg', 'audio/wav', 'audio/x-ms-wma'];
type Permission = typeof permissions[number];
type Member = {id: string; name: string; host: boolean; guest: boolean; hash: string; permissions: Permission[]};
type Track = {id: string; title: string; artist: string; length: number; mime: string; duration: number};
type Upload = {track: Track; memberId: string; written: number; expiresAt: number};
type Playback = {trackId: string | null; playing: boolean; position: number; updatedAt: number};
type Room = {
  inviteSecret: string; expiresAt: number; revision: number; members: Member[]; queue: Track[];
  uploads: Record<string, Upload>; playback: Playback;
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

function plausibleAudio(mime: string, bytes: Uint8Array) {
  const starts = (signature: string, offset = 0) =>
    [...signature].every((value, index) => bytes[offset + index] === value.charCodeAt(0));
  switch (mime) {
      case 'audio/mpeg': return starts('ID3') || (bytes[0] === 255 && (bytes[1] & 224) === 224);
      case 'audio/aac': return starts('ID3') || (bytes[0] === 255 && (bytes[1] & 246) === 240);
      case 'audio/flac': return starts('fLaC') || starts('ID3');
      case 'audio/mp4': return starts('ftyp', 4);
      case 'audio/ogg': return starts('OggS');
      case 'audio/wav': return (starts('RIFF') || starts('RF64')) && starts('WAVE', 8);
      case 'audio/x-ms-wma': return bytes[0] === 0x30 && bytes[1] === 0x26 && bytes[2] === 0xb2 && bytes[3] === 0x75;
      default: return false;
  }
}

function audioRange(header: string | null, size: number): [number, number] | null {
  if (header === null) return [0, size - 1];
  const match = /^bytes=(\d*)-(\d*)$/.exec(header);
  if (!match || (!match[1] && !match[2])) return null;
  const start = match[1] ? Number(match[1]) : Math.max(0, size - Number(match[2]));
  const requestedEnd = match[2] ? Number(match[2]) : size - 1;
  const end = match[1] && match[2] ? Math.min(size - 1, requestedEnd) : size - 1;
  return Number.isSafeInteger(start) && Number.isSafeInteger(requestedEnd) &&
    start >= 0 && start <= end && start < size ? [start, end] : null;
}

function key(id: string, offset: number) {
  return `audio:${id}:${offset}`;
}

async function bytes(request: Request, expected: number) {
  if (request.headers.get('Content-Length') !== String(expected)) {
    throw new ApiError(400, 'INVALID_AUDIO_CHUNK');
  }
  const reader = request.body?.getReader();
  if (!reader) throw new ApiError(400, 'INVALID_AUDIO_CHUNK');
  const result = new Uint8Array(expected);
  let offset = 0;
  try {
    while (true) {
      const {value, done} = await reader.read();
      if (done) break;
      if (offset + value.length > expected) {
        await reader.cancel();
        throw new ApiError(400, 'INVALID_AUDIO_CHUNK');
      }
      result.set(value, offset);
      offset += value.length;
    }
  } finally {
    reader.releaseLock();
  }
  if (offset !== expected) throw new ApiError(400, 'INVALID_AUDIO_CHUNK');
  return result;
}

export async function roomRoute(
  request: Request, url: URL, db: Client, jwt: string, hub: DurableObjectNamespace | undefined, ip: string,
): Promise<Response> {
  if (!hub) throw new ApiError(503, 'ROOMS_UNAVAILABLE');
  if (request.method === 'POST' && url.pathname === '/v1/rooms') {
    const claims = await authenticate(db, jwt, request);
    await limit(db, 'room-create', ip, claims.sub);
    const input = await body(request);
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
  const match = /^\/v1\/rooms\/([^/]+)\/(join|live|member|command|upload(?:\/[a-f0-9-]+(?:\/\d+)?)?|media\/[a-f0-9-]+)$/.exec(url.pathname);
  if (!match || !roomCode.test(match[1])) throw new ApiError(404, 'ROOM_NOT_FOUND');
  const [, code, operation] = match;
  const target = hub.get(hub.idFromName(`listen:${code.slice(0, codePrefixLength)}`));
  const internal = `https://auralis.internal/room/${operation}`;
  if (request.method === 'POST' && operation === 'join') {
    const claims = request.headers.has('Authorization') ? await authenticate(db, jwt, request) : null;
    await limit(db, 'room-join', ip, `ip:${ip}`);
    const input = await body(request);
    return target.fetch(internal, {
      method: 'POST', body: JSON.stringify({name: label(input.name, 40), guest: claims === null, inviteSecret: code.slice(codePrefixLength)}),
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
<h1>Listen Together</h1><p>Copy this invite, then open Listen Together in Auralis and paste it into Join a room.</p>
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
  constructor(state: DurableObjectState) { this.state = state; }

  // Serialize read/modify/write operations even when validation or storage yields.
  private serial<T>(operation: () => Promise<T>): Promise<T> {
    const result = this.pending.then(operation);
    this.pending = result.then(() => {}, () => {});
    return result;
  }

  async fetch(request: Request): Promise<Response> {
    try {
      const [, , action, id, offset] = new URL(request.url).pathname.split('/');
      const route = `${request.method} ${action}`;
      if (route === 'POST create' || route === 'POST join') {
        const input = await body(request);
        const inviteSecret = matching(input.inviteSecret, /^[A-HJ-NP-Z2-9]{16}$/, 'ROOM_NOT_FOUND');
        const bearer = token();
        const member: Member = {
          id: crypto.randomUUID(), name: label(input.name, 40), hash: await digest(bearer),
          host: action === 'create', guest: action === 'join' && input.guest === true, permissions: [],
        };
        return await this.serial(async () => {
          let room: Room;
          if (member.host) {
            if (await this.state.storage.get('room')) throw new ApiError(409, 'ROOM_EXISTS');
            const now = Date.now();
            room = {inviteSecret, expiresAt: now + lifetime, revision: 0, members: [], queue: [], uploads: {},
              playback: {trackId: null, playing: false, position: 0, updatedAt: now}};
          } else {
            room = await this.read();
            if (room.inviteSecret !== inviteSecret) throw new ApiError(404, 'ROOM_NOT_FOUND');
            if (room.members.length >= 24) throw new ApiError(409, 'ROOM_FULL');
          }
          room.members.push(member);
          await this.save(room);
          return json({ok: true, memberId: member.id, roomToken: bearer, snapshot: this.snapshot(room)}, 201);
        });
      }
      const hash = await digest(secret(request));
      if ((request.method === 'GET' || request.method === 'HEAD') && action === 'media') {
        const track = await this.serial(async () => {
          const room = await this.read();
          this.member(room, hash);
          const track = room.queue.find(item => item.id === id);
          if (!track) throw new ApiError(404, 'AUDIO_NOT_FOUND');
          return track;
        });
        return this.media(request, track, hash);
      }
      if (route === 'PUT upload' && mediaId.test(id) && /^\d{1,9}$/.test(offset)) {
        const start = Number(offset);
        const expected = await this.serial(async () => {
          const room = await this.read();
          return this.checkChunk(room, this.member(room, hash), id, start);
        });
        const data = await bytes(request, expected);
        return await this.serial(async () => {
          const room = await this.read();
          if (this.checkChunk(room, this.member(room, hash), id, start) !== data.length) {
            throw new ApiError(409, 'INVALID_AUDIO_CHUNK');
          }
          const upload = room.uploads[id];
          if (start === 0 && !plausibleAudio(upload.track.mime, data)) {
            throw new ApiError(415, 'UNSUPPORTED_AUDIO');
          }
          upload.written += data.length;
          await this.state.storage.put({room, [key(id, start)]: data});
          return json({ok: true});
        });
      }
      const input = ['POST command', 'POST upload'].includes(route) ? await body(request) : {};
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
          case 'GET member':
            return json({ok: true});
          case 'DELETE member':
            await this.remove(room, member);
            return json({ok: true});
          case 'POST command':
            await this.command(room, member, input);
            return json({ok: true});
          case 'POST upload':
            this.allow(member, 'queue');
            if (id) {
              const upload = room.uploads[id];
              if (!upload || upload.memberId !== member.id || upload.written !== upload.track.length ||
                  upload.expiresAt <= Date.now()) throw new ApiError(409, 'UPLOAD_INCOMPLETE');
              room.queue.push(upload.track);
              delete room.uploads[id];
              if (!room.playback.trackId) this.select(room, upload.track, false);
              await this.save(room);
              return json({ok: true});
            }
            return await this.beginUpload(room, member, input);
          case 'DELETE upload': {
            if (!id || room.uploads[id]?.memberId !== member.id) throw new ApiError(404, 'AUDIO_NOT_FOUND');
            await this.dropUploads(room, [id]);
            await this.schedule(room);
            return json({ok: true});
          }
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

  private snapshot(room: Room) {
    return {
      type: 'room', inviteSecret: room.inviteSecret, serverTime: Date.now(), expiresAt: room.expiresAt, revision: room.revision,
      playback: room.playback, queue: room.queue.map(({length, mime, ...track}) => track),
      members: room.members.map(({hash, ...item}) => ({
        ...item, permissions: item.host ? permissions : item.permissions,
        connected: this.state.getWebSockets(item.id).some(socket => socket.readyState === WebSocket.OPEN),
      })),
    };
  }

  private publish(room: Room, excluding?: WebSocket) {
    const data = JSON.stringify(this.snapshot(room));
    const ids = new Set(room.members.map(member => member.id));
    for (const socket of this.state.getWebSockets()) {
      if (socket !== excluding && socket.readyState === WebSocket.OPEN && ids.has(socket.deserializeAttachment() as string)) {
        try { socket.send(data); } catch { this.close(socket, 1011, 'Socket error'); }
      }
    }
  }

  private close(socket: WebSocket, code: number, message: string) {
    try { socket.close(code, message); } catch { /* Connection already gone. */ }
  }

  private async schedule(room: Room) {
    const {trackId, playing, updatedAt, position: start} = room.playback;
    const track = room.queue.find(item => item.id === trackId);
    const ends = playing && track?.duration ? updatedAt + Math.max(1, track.duration - start) : room.expiresAt;
    const next = Math.min(ends, room.expiresAt, ...Object.values(room.uploads).map(upload => upload.expiresAt));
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
    if (action === 'permissions' || action === 'remove') {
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
      if (!target.permissions.includes('queue')) {
        await this.dropUploads(room, Object.keys(room.uploads).filter(id => room.uploads[id].memberId === target.id));
      }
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

  private advance(room: Room, track: Track) {
    const next = room.queue[room.queue.indexOf(track) + 1];
    this.select(room, next ?? track, !!next, next ? 0 : track.duration || position(room.playback, Date.now()));
  }

  private async beginUpload(room: Room, member: Member, input: Record<string, unknown>) {
    if (room.queue.length + Object.keys(room.uploads).length >= 40 ||
        Object.values(room.uploads).some(upload => upload.memberId === member.id)) {
      throw new ApiError(409, 'ROOM_QUEUE_LIMIT');
    }
    const length = integer(input.length, 16, maxTrack);
    const used = [...room.queue, ...Object.values(room.uploads).map(upload => upload.track)]
      .reduce((total, track) => total + track.length, 0);
    if (used + length > maxRoomBytes) throw new ApiError(409, 'ROOM_QUEUE_LIMIT');
    if (typeof input.mime !== 'string' || !mimeTypes.includes(input.mime)) throw new ApiError(415, 'UNSUPPORTED_AUDIO');
    const track: Track = {id: crypto.randomUUID(), title: label(input.title, 160),
      artist: label(input.artist, 120, true), length, mime: input.mime, duration: integer(input.duration, 0, maxPosition)};
    room.uploads[track.id] = {track, memberId: member.id, written: 0, expiresAt: Date.now() + 10 * 60_000};
    await this.state.storage.put('room', room);
    await this.schedule(room);
    return json({ok: true, id: track.id, chunkSize}, 201);
  }

  private checkChunk(room: Room, member: Member, id: string, start: number) {
    this.allow(member, 'queue');
    const upload = room.uploads[id];
    if (!upload || upload.memberId !== member.id || upload.expiresAt <= Date.now() ||
        start !== upload.written || start >= upload.track.length) throw new ApiError(409, 'INVALID_AUDIO_CHUNK');
    return Math.min(chunkSize, upload.track.length - start);
  }

  private async dropUploads(room: Room, ids: string[]) {
    if (!ids.length) return;
    const keys: string[] = [];
    for (const id of ids) {
      for (let offset = 0; offset < room.uploads[id].written; offset += chunkSize) keys.push(key(id, offset));
      delete room.uploads[id];
    }
    await this.state.storage.transaction(async tx => {
      for (let start = 0; start < keys.length; start += 100) await tx.delete(keys.slice(start, start + 100));
      await tx.put('room', room);
    });
  }

  private async remove(room: Room, member: Member) {
    if (member.host) return this.end(4002, 'Room ended');
    room.members = room.members.filter(item => item.id !== member.id);
    await this.dropUploads(room, Object.keys(room.uploads).filter(id => room.uploads[id].memberId === member.id));
    await this.save(room);
    for (const socket of this.state.getWebSockets(member.id)) this.close(socket, 4003, 'Room session removed');
  }

  private async end(code: number, reason: string) {
    await this.state.storage.deleteAll();
    await this.state.storage.deleteAlarm();
    for (const socket of this.state.getWebSockets()) this.close(socket, code, reason);
  }

  private media(request: Request, track: Track, hash: string) {
    const rangeHeader = request.headers.get('Range');
    const range = audioRange(rangeHeader, track.length);
    const headers = new Headers({'Cache-Control': 'private, no-store', 'Content-Type': track.mime,
      'Accept-Ranges': 'bytes', 'X-Content-Type-Options': 'nosniff'});
    if (!range) {
      headers.set('Content-Range', `bytes */${track.length}`);
      return new Response(null, {status: 416, headers});
    }
    const [start, end] = range;
    headers.set('Content-Length', String(end - start + 1));
    if (rangeHeader) headers.set('Content-Range', `bytes ${start}-${end}/${track.length}`);
    let cursor = start;
    const status = rangeHeader ? 206 : 200;
    if (request.method === 'HEAD') return new Response(null, {status, headers});
    const fixed = new FixedLengthStream(end - start + 1);
    const stream = new ReadableStream<Uint8Array>({
      pull: async controller => {
        const offset = cursor - cursor % chunkSize;
        const block = await this.serial(async () => {
          this.member(await this.read(), hash);
          return this.state.storage.get<Uint8Array>(key(track.id, offset));
        });
        if (!block) throw new Error('Audio is unavailable.');
        const stop = Math.min(end + 1, offset + block.length);
        controller.enqueue(block.subarray(cursor - offset, stop - offset));
        cursor = stop;
        if (cursor > end) controller.close();
      },
    });
    void stream.pipeTo(fixed.writable).catch(() => {});
    return new Response(fixed.readable, {status, headers});
  }

  webSocketMessage(socket: WebSocket, message: string | ArrayBuffer) {
    if (typeof message !== 'string' || !/^ping:\d{1,16}$/.test(message)) return;
    socket.send(JSON.stringify({type: 'pong', sent: Number(message.slice(5)), serverTime: Date.now()}));
  }

  webSocketClose(socket: WebSocket, code: number) {
    this.close(socket, code >= 1000 && ![1004, 1005, 1006, 1015].includes(code) ? code : 1000, '');
    return this.serial(async () => {
      const room = await this.state.storage.get<Room>('room');
      if (room && room.expiresAt > Date.now()) this.publish(room, socket);
    });
  }

  alarm() {
    return this.serial(async () => {
      const room = await this.state.storage.get<Room>('room');
      const now = Date.now();
      if (!room || room.expiresAt <= now) return this.end(4002, 'Room expired');
      await this.dropUploads(room, Object.keys(room.uploads).filter(id => room.uploads[id].expiresAt <= now));
      const current = room.queue.find(track => track.id === room.playback.trackId);
      if (current?.duration && room.playback.playing && position(room.playback, now) >= current.duration) {
        this.advance(room, current);
        await this.save(room);
      } else await this.schedule(room);
    });
  }
}
