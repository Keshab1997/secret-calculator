// Small REST adapter for the Firebase operations used by existing callables.
// ETag compare-and-swap preserves transactions; root PATCH preserves atomic
// multi-location updates. No service-account credentials leave this runtime.
export const databaseUrl = 'https://secret-calculator-fce20-default-rtdb.asia-southeast1.firebasedatabase.app';
export const projectId = 'secret-calculator-fce20';
export class HttpsError extends Error {
  constructor(code, message) { super(message); this.code = code; }
}
const b64 = bytes => btoa(String.fromCharCode(...bytes)).replace(/=/g, '').replace(/\+/g, '-').replace(/\//g, '_');
const encode = data => b64(new TextEncoder().encode(JSON.stringify(data)));
let cachedToken;
let tokenFlight;
export async function adminToken() {
  if (cachedToken && cachedToken.until > Date.now()) return cachedToken.value;
  if (tokenFlight) return tokenFlight;
  tokenFlight = (async () => {
    const account = JSON.parse(Deno.env.get('FIREBASE_SERVICE_ACCOUNT_JSON') ?? '{}');
    if (account.project_id !== projectId || account.type !== 'service_account') throw new HttpsError('unavailable', 'Server identity is not configured.');
    const pem = account.private_key.replace(/-----BEGIN PRIVATE KEY-----|-----END PRIVATE KEY-----|\s/g, '');
    const key = await crypto.subtle.importKey('pkcs8', Uint8Array.from(atob(pem), x => x.charCodeAt(0)), { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['sign']);
    const now = Math.floor(Date.now() / 1000);
    const unsigned = encode({ alg: 'RS256', typ: 'JWT' }) + '.' + encode({ iss: account.client_email, scope: 'https://www.googleapis.com/auth/firebase.database https://www.googleapis.com/auth/userinfo.email', aud: 'https://oauth2.googleapis.com/token', iat: now, exp: now + 3600 });
    const sig = await crypto.subtle.sign('RSASSA-PKCS1-v1_5', key, new TextEncoder().encode(unsigned));
    const response = await fetch('https://oauth2.googleapis.com/token', { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' }, body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion: unsigned + '.' + b64(new Uint8Array(sig)) }), signal: AbortSignal.timeout(10000) });
    if (!response.ok) throw new HttpsError('unavailable', 'Server authentication unavailable.');
    const token = await response.json();
    if (typeof token.access_token !== 'string') throw new HttpsError('unavailable', 'Server authentication unavailable.');
    cachedToken = { value: token.access_token, until: Date.now() + Math.min(Number(token.expires_in) || 300, 3300) * 1000 };
    return cachedToken.value;
  })();
  try { return await tokenFlight; } finally { tokenFlight = undefined; }
}
export function restDatabase({ fetcher = fetch, token = adminToken } = {}) {
  const snapshot = value => ({ val: () => value, exists: () => value !== null && value !== undefined });
  class Reference {
    constructor(path = '') { this.path = path.replace(/^\/+|\/+$/g, ''); }
    child(path) { return new Reference([this.path, path].filter(Boolean).join('/')); }
    async request(method, value, extraHeaders = {}) {
      const encoded = this.path.split('/').map(encodeURIComponent).join('/');
      const response = await fetcher(`${databaseUrl}/${encoded}.json`, { method, headers: { Authorization: 'Bearer ' + await token(), 'Content-Type': 'application/json', ...extraHeaders }, ...(value === undefined ? {} : { body: JSON.stringify(value) }), signal: AbortSignal.timeout(10000) });
      if (!response.ok && response.status !== 412) throw new HttpsError('unavailable', 'Database operation failed.');
      return response;
    }
    async get() { return snapshot(await (await this.request('GET')).json()); }
    async once(event) { if (event !== 'value') throw new Error('Unsupported event'); return this.get(); }
    async set(value) { const r = await this.request('PUT', value); await r.body?.cancel(); }
    async update(value) { const r = await this.request('PATCH', value); await r.body?.cancel(); }
    async remove() { const r = await this.request('DELETE'); await r.body?.cancel(); }
    async transaction(update) {
      for (let attempt = 0; attempt < 12; attempt++) {
        const read = await this.request('GET', undefined, { 'X-Firebase-ETag': 'true' });
        const value = await read.json();
        const next = update(value);
        if (next === undefined) return { committed: false, snapshot: snapshot(value) };
        const etag = read.headers.get('etag');
        if (!etag) throw new HttpsError('unavailable', 'Database transaction unavailable.');
        const write = await this.request('PUT', next, { 'if-match': etag });
        if (write.status === 412) { await write.body?.cancel(); continue; }
        return { committed: true, snapshot: snapshot(await write.json()) };
      }
      throw new HttpsError('aborted', 'Concurrent update. Retry.');
    }
  }
  return { ref: path => new Reference(path) };
}
export const getDatabase = () => restDatabase();
export const onCall = (_options, handler) => handler;

let jwks;
let jwksUntil = 0;
export async function verifyFirebaseToken(value) {
  try {
    if (typeof value !== 'string' || value.length > 8192) throw new Error();
    const parts = value.split('.');
    if (parts.length !== 3) throw new Error();
    const decode = text => Uint8Array.from(atob(text.replace(/-/g, '+').replace(/_/g, '/')), c => c.charCodeAt(0));
    const header = JSON.parse(new TextDecoder().decode(decode(parts[0])));
    const claims = JSON.parse(new TextDecoder().decode(decode(parts[1])));
    const now = Math.floor(Date.now() / 1000);
    if (header.alg !== 'RS256' || typeof header.kid !== 'string' || claims.aud !== projectId || claims.iss !== `https://securetoken.google.com/${projectId}` || typeof claims.sub !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(claims.sub) || !Number.isFinite(claims.exp) || claims.exp <= now || !Number.isFinite(claims.iat) || claims.iat > now + 30 || !Number.isFinite(claims.auth_time) || claims.auth_time > now + 30) throw new Error();
    if (!jwks || jwksUntil <= Date.now()) {
      const r = await fetch('https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com', { signal: AbortSignal.timeout(10000) });
      if (!r.ok) throw new Error();
      jwks = (await r.json()).keys; jwksUntil = Date.now() + 3600000;
    }
    const jwk = jwks.find(key => key.kid === header.kid);
    if (!jwk) throw new Error();
    const key = await crypto.subtle.importKey('jwk', jwk, { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['verify']);
    if (!await crypto.subtle.verify('RSASSA-PKCS1-v1_5', key, decode(parts[2]), new TextEncoder().encode(parts[0] + '.' + parts[1]))) throw new Error();
    return claims.sub;
  } catch (_) { throw new HttpsError('unauthenticated', 'Sign in to pair devices.'); }
}
