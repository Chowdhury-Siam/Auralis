import {ListenRoom} from './rooms.ts';

type Message = {deviceId: string; sid: string; exp: number};

export class SyncHub {
  private readonly room: ListenRoom;

  constructor(private readonly state: DurableObjectState) {
    this.room = new ListenRoom(state);
  }

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    if (url.pathname.startsWith('/room/')) return this.room.fetch(request);
    if (url.pathname === '/live' && request.headers.get('Upgrade')?.toLowerCase() === 'websocket') {
      const deviceId = url.searchParams.get('deviceId');
      const sid = url.searchParams.get('sid');
      const exp = Number(url.searchParams.get('exp'));
      if (!deviceId || !sid || !Number.isSafeInteger(exp)) return new Response(null, {status: 400});
      const [client, server] = Object.values(new WebSocketPair());
      this.state.acceptWebSocket(server);
      server.serializeAttachment({deviceId, sid, exp});
      return new Response(null, {status: 101, webSocket: client});
    }
    if (request.method !== 'POST' || !['/notify', '/revoke'].includes(url.pathname)) {
      return new Response(null, {status: 404});
    }
    const source = await request.json<{deviceId: string; sid: string}>();
    const time = Date.now();
    const data = JSON.stringify({type: 'sync-change', deviceId: source.deviceId, changedAt: time});
    for (const socket of this.state.getWebSockets()) {
      const target = socket.deserializeAttachment() as Message;
      try {
        if (!target || target.exp * 1000 <= time || (url.pathname === '/revoke' && target.sid === source.sid)) {
          socket.close(1008, 'Session expired');
        } else if (url.pathname === '/notify' && target.deviceId !== source.deviceId) {
          socket.send(data);
        }
      } catch {
        // A disconnected device will catch up through the HTTP pull endpoint.
      }
    }
    return new Response(null, {status: 204});
  }

  webSocketMessage(socket: WebSocket, message: string | ArrayBuffer): void {
    if (typeof socket.deserializeAttachment() === 'string') return this.room.webSocketMessage(socket, message);
    const client = socket.deserializeAttachment() as Message;
    if (!client || client.exp * 1000 <= Date.now()) {
      socket.close(1008, 'Session expired');
    } else if (message === 'ping') {
      socket.send('pong');
    }
  }

  webSocketClose(socket: WebSocket, code: number): void | Promise<void> {
    if (typeof socket.deserializeAttachment() === 'string') return this.room.webSocketClose(socket, code);
    socket.close(code >= 1000 && ![1004, 1005, 1006, 1015].includes(code) ? code : 1000);
  }

  alarm(): Promise<void> {
    return this.room.alarm();
  }

  webSocketError(socket: WebSocket): void | Promise<void> {
    if (typeof socket.deserializeAttachment() === 'string') return this.room.webSocketClose(socket, 1011);
    socket.close(1011, 'Socket error');
  }
}
