// Explicit opt-in live check: node scripts/room-smoke.mjs http://host:port stun:host:port
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { createSocket } from 'node:dgram';
import { once } from 'node:events';

const [, , base, stun] = process.argv;
assert(base && stun, 'Pass the API origin and expected STUN URI');
const sockets = [];
async function api(path, token, body) {
  const response = await fetch(`${base}/api/${path}`, {
    method: body ? 'POST' : 'GET',
    signal: AbortSignal.timeout(10000),
    headers: {
      'Content-Type': 'application/json',
      ...(token && { Authorization: `Bearer ${token}` }),
    },
    body: JSON.stringify(body),
  });
  assert(response.ok, `${path.split('/')[0]}: ${response.status}`);
  if (response.status !== 204) return response.json();
}

async function checkUdp() {
  const [, host, port] = stun.split(':');
  const socket = createSocket('udp4');
  try {
    const request = Buffer.concat([Buffer.from('000100002112a442', 'hex'), randomBytes(12)]);
    const reply = once(socket, 'message', { signal: AbortSignal.timeout(5000) });
    socket.send(request, Number(port), host);
    const [data] = await reply;
    assert.equal(data.readUInt16BE(0), 0x101);
    assert(data.subarray(4, 20).equals(request.subarray(4)));
    console.log('UDP STUN OK');
  } finally {
    socket.close();
  }
}

async function enter(token, roomId) {
  const url = new URL('/ws', base);
  url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:';
  url.searchParams.set('token', token);
  const ws = new WebSocket(url);
  sockets.push(ws);
  const send = (t, d) => ws.send(JSON.stringify({ t, d, ts: Date.now() }));
  const wait = type => new Promise((resolve, reject) => {
    const timeout = setTimeout(() => reject(new Error(`Timeout: ${type}`)), 8000);
    function receive({data}) {
      const { t, d } = JSON.parse(data);
      if (t !== type && t !== 'error') return;
      clearTimeout(timeout);
      ws.removeEventListener('message', receive);
      if (t === 'error') reject(new Error(d.code));
      else resolve(d);
    }
    ws.addEventListener('message', receive);
  });
  await once(ws, 'open', {signal: AbortSignal.timeout(8000)});
  const snapshot = wait('room.snapshot');
  send('join', {roomId});
  const { members } = await snapshot;
  return {send, wait, members};
}

if (!process.argv.includes('--signaling-only')) {
  await checkUdp();
}
const session = () => api('session', null, {device: 'windows'});
const host = await session();
const ice = await api('ice', host.token);
assert(ice.iceServers.some(s => [s.urls].flat().includes(stun)));
const room = await api('rooms', host.token, {maxOriginalLayer: 'hd'});
let closed = false;
try {
  const a = await enter(host.token, room.roomId);
  const guest = await session();
  const joined = await api('rooms/join', guest.token, {code: room.code, role: 'viewer'});
  const b = await enter(guest.token, joined.roomId);
  assert.equal(b.members.length, 2);
  for (const [from, to] of [[a,b],[b,a]]) {
    const message = to.wait('chat.message');
    from.send('chat.send', {text: '快享联测', kind: 'chat'});
    assert.equal((await message).message.text, '快享联测');
  }
  console.log('Room and bidirectional chat OK');
  const notice = b.wait('room.closed');
  await api(`rooms/${room.roomId}/close`, host.token, {});
  closed = true;
  await notice;
  console.log('Room closed OK');
} finally {
  for (const ws of sockets) ws.close();
  if (!closed) await api(`rooms/${room.roomId}/close`, host.token, {}).catch(() => {});
}
