const maximumBytes = 5 * 1024 * 1024 + 28;
const database = 'https://secret-calculator-fce20-default-rtdb.asia-southeast1.firebasedatabase.app';
const cors = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, content-type', 'Access-Control-Allow-Methods': 'GET, PUT, DELETE, OPTIONS', 'Cache-Control': 'no-store' };
const reply = (status: number, message: string) => new Response(JSON.stringify({ error: message }), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

Deno.serve(async (request: Request) => {
  if (request.method === 'OPTIONS') return new Response(null, { headers: cors });
  if (!['GET', 'PUT', 'DELETE'].includes(request.method)) return reply(405, 'Method not allowed');
  const url = new URL(request.url);
  const room = url.searchParams.get('room') ?? '';
  const object = url.searchParams.get('object') ?? '';
  if (!/^[A-Z0-9]{6}$/.test(room) || !/^[a-f0-9]{32}\.bin$/.test(object)) return reply(400, 'Invalid media reference');
  const authorization = request.headers.get('authorization') ?? '';
  if (!authorization.startsWith('Bearer ') || authorization.length > 8192) return reply(401, 'Firebase sign-in required');
  // Firebase itself validates token expiry, signature, project AND membership
  // through the deployed RTDB rules. Never trust a decoded JWT or a client UID.
  const membershipUrl = new URL(`${database}/rooms/${room}/members.json`);
  membershipUrl.searchParams.set('auth', authorization.slice(7));
  try {
    const membership = await fetch(membershipUrl, { signal: AbortSignal.timeout(10000) });
    if (!membership.ok) return reply(403, 'Room membership required');
    const members = await membership.json();
    if (!members || typeof members !== 'object' || Object.keys(members).length === 0) return reply(403, 'Room membership required');
    const base = Deno.env.get('SUPABASE_URL')!;
    const key = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
    const headers = { apikey: key, Authorization: `Bearer ${key}` };
    const path = `${room}/${object}`;
    const storage = `${base}/storage/v1/object/chat-media/${path}`;
    if (request.method === 'PUT') {
      if (request.headers.get('content-type') !== 'application/octet-stream') return reply(415, 'Encrypted binary required');
      const reader = request.body?.getReader();
      if (!reader) return reply(400, 'Missing encrypted photo');
      const chunks: Uint8Array[] = [];
      let size = 0;
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        size += value.byteLength;
        if (size > maximumBytes) { await reader.cancel(); return reply(413, 'Photo too large'); }
        chunks.push(value);
      }
      if (size < 28) return reply(400, 'Invalid encrypted photo');
      const limit = await fetch(`${base}/rest/v1/rpc/reserve_chat_media_upload`, { method: 'POST', headers: { ...headers, 'Content-Type': 'application/json' }, body: JSON.stringify({ p_room: room }), signal: AbortSignal.timeout(10000) });
      if (!limit.ok || await limit.json() !== true) return reply(429, 'Photo quota reached; try later');
      const bytes = new Uint8Array(size);
      let offset = 0;
      for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
      const result = await fetch(storage, { method: 'POST', headers: { ...headers, 'Content-Type': 'application/octet-stream', 'x-upsert': 'false' }, body: bytes, signal: AbortSignal.timeout(20000) });
      return result.ok ? new Response(null, { status: 201, headers: cors }) : reply(502, 'Upload failed');
    }
    if (request.method === 'DELETE') {
      const result = await fetch(`${base}/storage/v1/object/chat-media`, { method: 'DELETE', headers: { ...headers, 'Content-Type': 'application/json' }, body: JSON.stringify({ prefixes: [path] }), signal: AbortSignal.timeout(10000) });
      return result.ok ? new Response(null, { status: 204, headers: cors }) : reply(502, 'Delete failed');
    }
    const result = await fetch(storage, { headers, signal: AbortSignal.timeout(20000) });
    if (!result.ok) return reply(404, 'Photo unavailable');
    const bytes = await result.arrayBuffer();
    if (bytes.byteLength > maximumBytes) return reply(413, 'Photo too large');
    return new Response(bytes, { headers: { ...cors, 'Content-Type': 'application/octet-stream' } });
  } catch (_) {
    // Never log tokens, room membership URLs, or media contents.
    return reply(503, 'Photo service temporarily unavailable');
  }
});
