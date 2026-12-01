// Connector deployment cannot package sibling modules. Fetch the immutable
// public bundle once per isolate, VERIFY its digest, then import a data module.
// Never use a mutable main/tag URL or return internal module-load details.
const source = 'https://raw.githubusercontent.com/Keshab1997/secret-calculator/69803d41a94358e377ecd88b20d53df215214599/supabase/functions/spark-pairing/deploy.mjs';
const digest = 'c122834f444c36829006a1ce43e2a535f4e87aef0dd4fe1634ef5a4a0255be63';
let loaded;
Deno.serve(async request => {
  if (!['POST', 'OPTIONS'].includes(request.method)) return new Response(null, { status: 405 });
  if (request.method === 'POST' && !(request.headers.get('authorization') ?? '').startsWith('Bearer ')) {
    return new Response(JSON.stringify({ error: { code: 'unauthenticated', message: 'Sign in to pair devices.' } }), { status: 401, headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });
  }
  try {
    if (!loaded) loaded = (async () => {
      const response = await fetch(source, { signal: AbortSignal.timeout(10000) });
      if (!response.ok) throw new Error();
      const bytes = new Uint8Array(await response.arrayBuffer());
      const hash = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)), b => b.toString(16).padStart(2, '0')).join('');
      if (hash !== digest) throw new Error();
      return import('data:text/javascript;base64,' + btoa(String.fromCharCode(...bytes)));
    })();
    return (await loaded).handleRequest(request);
  } catch (_) {
    loaded = undefined;
    return new Response(JSON.stringify({ error: { code: 'unavailable', message: 'Pairing server temporarily unavailable.' } }), { status: 503, headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });
  }
});
