import { createHandlers } from './handlers.generated.ts';
import { getDatabase, HttpsError, verifyFirebaseToken } from './runtime.mjs';
const handlers = createHandlers(getDatabase, HttpsError);
const cors = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, content-type', 'Access-Control-Allow-Methods': 'POST, OPTIONS', 'Cache-Control': 'no-store' };
const reply = (status, value) => new Response(JSON.stringify(value), { status, headers: { ...cors, 'Content-Type': 'application/json' } });
export async function handleRequest(request) {
  if (request.method === 'OPTIONS') return new Response(null, { headers: cors });
  if (request.method !== 'POST') return reply(405, { error: { code: 'invalid-argument', message: 'POST required.' } });
  try {
    const authorization = request.headers.get('authorization') ?? '';
    if (!authorization.startsWith('Bearer ')) throw new HttpsError('unauthenticated', 'Sign in to pair devices.');
    const uid = await verifyFirebaseToken(authorization.slice(7));
    const reader = request.body?.getReader();
    if (!reader) throw new HttpsError('invalid-argument', 'Missing request.');
    const chunks = []; let size = 0;
    while (true) {
      const { done, value } = await reader.read(); if (done) break;
      size += value.byteLength;
      if (size > 8192) { await reader.cancel(); throw new HttpsError('invalid-argument', 'Request too large.'); }
      chunks.push(value);
    }
    const bytes = new Uint8Array(size); let offset = 0;
    for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
    let payload;
    try { payload = JSON.parse(new TextDecoder().decode(bytes)); } catch (_) { throw new HttpsError('invalid-argument', 'Invalid request.'); }
    if (!payload || !Object.hasOwn(handlers, payload.method)) throw new HttpsError('not-found', 'Unknown operation.');
    const data = await handlers[payload.method]({ auth: { uid }, data: payload.data ?? {} });
    return reply(200, { data });
  } catch (error) {
    const known = error instanceof HttpsError;
    const code = known ? error.code : 'internal';
    const status = { unauthenticated: 401, 'permission-denied': 403, 'not-found': 404, 'invalid-argument': 400, 'resource-exhausted': 429, unavailable: 503 }[code] ?? 409;
    return reply(status, { error: { code, message: known ? error.message : 'The operation could not be completed. Retry.' } });
  }
}
// Exports let regression tests exercise exactly the deployed bundle.
export { createHandlers };
export { restDatabase, verifyFirebaseToken, HttpsError } from './runtime.mjs';
