// No external packages: runnable in Supabase Edge and in Node's mocked tests.
const maximumBytes = 5242908;
const database = 'https://secret-calculator-fce20-default-rtdb.asia-southeast1.firebasedatabase.app';
const endpoint = 'https://itjjtddqhswhlbzutocy.supabase.co/functions/v1/chat-media';
const cors = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, content-type', 'Access-Control-Allow-Methods': 'GET, PUT, DELETE, OPTIONS', 'Cache-Control': 'no-store' };
const reply = (status, error) => new Response(JSON.stringify({ error }), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

Deno.serve(async (request) => {
  if (request.method === 'OPTIONS') return new Response(null, { headers: cors });
  if (!['GET', 'PUT', 'DELETE'].includes(request.method)) return reply(405, 'Method not allowed');
  const url = new URL(request.url);
  const room = url.searchParams.get('room') ?? '';
  const object = url.searchParams.get('object') ?? '';
  const message = url.searchParams.get('message');
  if (!/^[A-Z0-9]{6}$/.test(room) || !/^[a-f0-9]{32}\.bin$/.test(object)) return reply(400, 'Invalid media reference');
  if (message !== null && !/^[A-Za-z0-9_-]{1,128}$/.test(message)) return reply(400, 'Invalid message reference');
  const authorization = request.headers.get('authorization') ?? '';
  if (!authorization.startsWith('Bearer ') || authorization.length > 8192) return reply(401, 'Firebase sign-in required');
  // Firebase validates the token AND deployed room-member rules. No decoded
  // JWT claim, client UID, arbitrary project URL or client expiry is trusted.
  const firebaseRead = (path) => {
    const target = new URL(`${database}/${path}.json`);
    target.searchParams.set('auth', authorization.slice(7));
    return fetch(target, { signal: AbortSignal.timeout(10000) });
  };
  try {
    const membership = await firebaseRead(`rooms/${room}/members`);
    if (!membership.ok) return reply(403, 'Room membership required');
    const members = await membership.json();
    if (!members || typeof members !== 'object' || Object.keys(members).length === 0) return reply(403, 'Room membership required');
    const base = Deno.env.get('SUPABASE_URL');
    const key = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
    if (!base || !key) return reply(503, 'Storage is not configured');
    const headers = { apikey: key, Authorization: `Bearer ${key}` };
    const path = `${room}/${object}`;
    const storage = `${base}/storage/v1/object/chat-media/${path}`;
    const remove = () => fetch(`${base}/storage/v1/object/chat-media`, {
      method: 'DELETE', headers: { ...headers, 'Content-Type': 'application/json' },
      body: JSON.stringify({ prefixes: [path] }), signal: AbortSignal.timeout(10000),
    });
    if (request.method === 'PUT') {
      if (request.headers.get('content-type') !== 'application/octet-stream') return reply(415, 'Encrypted binary required');
      const reader = request.body?.getReader();
      if (!reader) return reply(400, 'Missing encrypted photo');
      const chunks = [];
      let size = 0;
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        size += value.byteLength;
        if (size > maximumBytes) { await reader.cancel(); return reply(413, 'Photo too large'); }
        chunks.push(value);
      }
      if (size < 28) return reply(400, 'Invalid encrypted photo');
      const limit = await fetch(`${base}/rest/v1/rpc/reserve_chat_media_upload`, {
        method: 'POST', headers: { ...headers, 'Content-Type': 'application/json' },
        body: JSON.stringify({ p_room: room }), signal: AbortSignal.timeout(10000),
      });
      if (!limit.ok || await limit.json() !== true) return reply(429, 'Photo quota reached; try later');
      const bytes = new Uint8Array(size);
      let offset = 0;
      for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
      const result = await fetch(storage, { method: 'POST', headers: { ...headers, 'Content-Type': 'application/octet-stream', 'x-upsert': 'false' }, body: bytes, signal: AbortSignal.timeout(20000) });
      return result.ok ? new Response(null, { status: 201, headers: cors }) : reply(502, 'Upload failed');
    }
    if (request.method === 'DELETE') {
      const result = await remove();
      return result.ok ? new Response(null, { status: 204, headers: cors }) : reply(502, 'Delete failed');
    }
    // A readable room alone is insufficient: the live message must reference
    // this exact object and must not be expired according to server time.
    if (!message) return reply(409, 'Photo needs a bound message reference');
    const recordResponse = await firebaseRead(`rooms/${room}/messages/${message}`);
    if (!recordResponse.ok) return reply(403, 'Message access denied');
    const record = await recordResponse.json();
    if (!record || typeof record !== 'object') return reply(410, 'Message no longer exists');
    let stored;
    try { stored = new URL(record.imageUrl); } catch (_) { return reply(403, 'Photo reference mismatch'); }
    const canonical = new URL(endpoint);
    if (stored.origin !== canonical.origin || stored.pathname !== canonical.pathname || stored.username || stored.password || stored.hash || stored.searchParams.get('room') !== room || stored.searchParams.get('object') !== object || stored.searchParams.get('message') !== message) return reply(403, 'Photo reference mismatch');
    const ttl = record.expiresInSeconds;
    if (ttl !== undefined && ttl !== null && ![30, 300, 3600].includes(ttl)) return reply(403, 'Invalid message expiry');
    if (!Number.isFinite(record.timestamp) || record.timestamp < 0) return reply(503, 'Message timestamp unavailable');
    const derivedExpiry = ttl ? record.timestamp + ttl * 1000 : Infinity;
    const explicitExpiry = record.expiresAt === undefined || record.expiresAt === null ? Infinity : record.expiresAt;
    if (explicitExpiry !== Infinity && !Number.isFinite(explicitExpiry)) return reply(403, 'Invalid message expiry');
    if (Math.min(derivedExpiry, explicitExpiry) <= Date.now()) {
      // Deny even if physical deletion fails; do not return ciphertext.
      try { await remove(); } catch (_) { /* Retried on a later request. */ }
      return reply(410, 'Photo expired');
    }
    const result = await fetch(storage, { headers, signal: AbortSignal.timeout(20000) });
    if (!result.ok) return reply(404, 'Photo unavailable');
    const reader = result.body?.getReader();
    if (!reader) return reply(404, 'Photo unavailable');
    const chunks = []; let size = 0;
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > maximumBytes) { await reader.cancel(); return reply(413, 'Photo too large'); }
      chunks.push(value);
    }
    const bytes = new Uint8Array(size); let offset = 0;
    for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
    return new Response(bytes, { headers: { ...cors, 'Content-Type': 'application/octet-stream' } });
  } catch (_) {
    return reply(503, 'Photo service temporarily unavailable');
  }
});
