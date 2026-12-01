import { test } from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes, createECDH, webcrypto } from 'node:crypto';
let endpoint;
globalThis.Deno = { serve: handler => { endpoint = handler; }, env: { get: () => undefined } };
globalThis.crypto ??= webcrypto;
const { createHandlers, restDatabase, HttpsError, verifyFirebaseToken, handleRequest } = await import('../functions/spark-pairing/deploy.mjs');
function fixture() {
  let root = {}, revision = 0, forceConflict = false;
  const clone = value => structuredClone(value);
  const get = path => path.reduce((value, key) => value?.[key], root) ?? null;
  const set = (path, value, obj = root) => {
    if (!path.length) { root = value ?? {}; return; }
    const key = path[0];
    if (path.length === 1) { if(value === null) delete obj[key]; else obj[key] = clone(value); return; }
    obj[key] ??= {}; set(path.slice(1), value, obj[key]);
    if(typeof obj[key] === 'object' && Object.keys(obj[key]).length === 0) delete obj[key];
  };
  const fetcher = async (url, options) => {
    assert.equal(options.headers.Authorization, 'Bearer test-admin');
    const path = new URL(url).pathname.replace(/^\//, '').replace(/\.json$/, '').split('/').filter(Boolean).map(decodeURIComponent);
    if (options.method === 'GET') return new Response(JSON.stringify(clone(get(path))), { headers: { etag: String(revision) } });
    if (options.headers['if-match'] !== undefined && (forceConflict || options.headers['if-match'] !== String(revision))) {
      forceConflict = false; return new Response('null', { status: 412 });
    }
    const value = options.body === undefined ? null : JSON.parse(options.body);
    if (options.method === 'PATCH') for (const [child, item] of Object.entries(value)) set([...path, ...child.split('/')], item);
    else set(path, value);
    revision++;
    return new Response(JSON.stringify(clone(get(path))));
  };
  const database = restDatabase({ fetcher, token: async () => 'test-admin' });
  return { database, handlers: createHandlers(() => database, HttpsError), get, conflict: () => { forceConflict = true; } };
}
const request = (uid, data = {}) => ({ auth: { uid }, data });
const pub = () => { const k = createECDH('prime256v1'); k.generateKeys(); return k.getPublicKey().toString('base64url'); };
const peerA='0123456789abcdef', peerB='fedcba9876543210';
const code='AB23CD', hash='a'.repeat(64);
const errorCode = code => error => error.code === code;
test('HTTP endpoint rejects unauthenticated and arbitrary operations without admin access', async () => {
  assert.equal((await handleRequest(new Request('https://example.test', { method: 'POST' }))).status, 401);
  await assert.rejects(verifyFirebaseToken('unsigned.fake.token'), errorCode('unauthenticated'));
});
test('REST adapter retries an ETag conflict and never overwrites stale data', async () => {
  const f=fixture();await f.database.ref('counter').set(1);f.conflict();
  const r=await f.database.ref('counter').transaction(x=>x+1);assert.equal(r.committed,true);assert.equal(f.get(['counter']),2);
  const aborted=await f.database.ref('counter').transaction(()=>undefined);assert.equal(aborted.committed,false);assert.equal(aborted.snapshot.val(),2);
});
test('legacy pairing: creator plus one joiner only under concurrency', async () => {
 const f=fixture(),h=f.handlers;
 await h.createRoomSecure(request('alice',{roomId:code,inviteSecretHash:hash,peerId:peerA}));
 const settled=await Promise.allSettled(['bob','charlie'].map(uid=>h.joinRoomSecure(request(uid,{roomId:code,inviteSecretHash:hash,peerId:peerB}))));
 assert.equal(settled.filter(x=>x.status==='fulfilled').length,1);
 assert.equal(Object.keys(f.get(['rooms',code,'members'])).length,2);
 await assert.rejects(h.joinRoomSecure(request('mallory',{roomId:code,inviteSecretHash:'b'.repeat(64),peerId:peerB})),errorCode('permission-denied'));
});
test('Personal IDs are stable, unique and atomically allocated under concurrency', async () => {
 const f=fixture(),h=f.handlers;
 const [a,b,a2]=await Promise.all([h.getOrCreatePersonalId(request('alice')),h.getOrCreatePersonalId(request('bob')),h.getOrCreatePersonalId(request('alice'))]);
 assert.equal(a.personalId,a2.personalId);assert.notEqual(a.personalId,b.personalId);
 assert.equal(f.get(['personalIds',a.personalId]),'alice');
});
async function pending(f) {
 const target=await f.handlers.getOrCreatePersonalId(request('bob'));
 const id=randomBytes(16).toString('base64url');
 await f.handlers.sendContactRequest(request('alice',{personalId:target.personalId,requestId:id,peerId:peerA,publicKey:pub()}));
 return id;
}
test('approval flow: only intended recipient can approve; retry is idempotent',async()=>{
 const f=fixture(),id=await pending(f),key=pub();
 await assert.rejects(f.handlers.acceptContactRequest(request('mallory',{requestId:id,peerId:peerB,publicKey:key})),errorCode('not-found'));
 const result=await f.handlers.acceptContactRequest(request('bob',{requestId:id,peerId:peerB,publicKey:key}));
 const again=await f.handlers.acceptContactRequest(request('bob',{requestId:id,peerId:peerB,publicKey:key}));
 assert.equal(result.roomId,again.roomId);assert.equal(Object.keys(f.get(['rooms',result.roomId,'members'])).length,2);
 assert.equal(f.get(['users','alice','contacts',result.roomId,'otherUid']),'bob');
 await assert.rejects(f.handlers.rejectContactRequest(request('bob',{requestId:id})),errorCode('failed-precondition'));
 await f.handlers.leaveContactRoom(request('alice',{roomId:result.roomId}));
 assert.equal(f.get(['rooms',result.roomId,'members']),null);assert.equal(f.get(['users','bob','contacts',result.roomId]),null);
});
test('rejection releases pending locks and cannot be turned into acceptance',async()=>{
 const f=fixture(),id=await pending(f);
 await f.handlers.rejectContactRequest(request('bob',{requestId:id}));
 assert.equal(f.get(['users','bob','requests',id,'status']),'rejected');
 assert.equal(f.get(['pendingContactRequests','bob','alice']),null);
 await assert.rejects(f.handlers.acceptContactRequest(request('bob',{requestId:id,peerId:peerB,publicKey:pub()})),errorCode('failed-precondition'));
});
test('self requests, invalid ECDH keys and uninvited room creation are rejected',async()=>{
 const f=fixture(),own=await f.handlers.getOrCreatePersonalId(request('alice'));
 await assert.rejects(f.handlers.sendContactRequest(request('alice',{personalId:own.personalId,requestId:randomBytes(16).toString('base64url'),peerId:peerA,publicKey:pub()})),errorCode('invalid-argument'));
 await assert.rejects(f.handlers.sendContactRequest(request('alice',{personalId:own.personalId,requestId:randomBytes(16).toString('base64url'),peerId:peerA,publicKey:'bad'})),errorCode('invalid-argument'));
 await assert.rejects(f.handlers.createRoomSecure({data:{}}),errorCode('unauthenticated'));
});
test('JWT verifier accepts only signed tokens for the fixed Firebase project',async()=>{
 const pair=await crypto.subtle.generateKey({name:'RSASSA-PKCS1-v1_5',modulusLength:2048,publicExponent:new Uint8Array([1,0,1]),hash:'SHA-256'},true,['sign','verify']);
 const jwk=await crypto.subtle.exportKey('jwk',pair.publicKey);jwk.kid='test-kid';jwk.alg='RS256';
 const saved=globalThis.fetch;globalThis.fetch=async url=>{
  assert.equal(String(url),'https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com');
  return new Response(JSON.stringify({keys:[jwk]}));
 };
 try{
  const now=Math.floor(Date.now()/1000);
  const claims={aud:'secret-calculator-fce20',iss:'https://securetoken.google.com/secret-calculator-fce20',sub:'test-alice',iat:now,auth_time:now,exp:now+300};
  const sign=async value=>{
   const unsigned=Buffer.from(JSON.stringify({alg:'RS256',kid:'test-kid'})).toString('base64url')+'.'+Buffer.from(JSON.stringify(value)).toString('base64url');
   const sig=await crypto.subtle.sign('RSASSA-PKCS1-v1_5',pair.privateKey,new TextEncoder().encode(unsigned));
   return unsigned+'.'+Buffer.from(sig).toString('base64url');
  };
  const valid=await sign(claims);assert.equal(await verifyFirebaseToken(valid),'test-alice');
  for(const value of [{...claims,aud:'other-project'},{...claims,exp:now-1},{...claims,sub:'../admin'}]) {
   await assert.rejects(verifyFirebaseToken(await sign(value)),errorCode('unauthenticated'));
  }
  const parts=valid.split('.');parts[1]=Buffer.from(JSON.stringify({...claims,sub:'mallory'})).toString('base64url');
  await assert.rejects(verifyFirebaseToken(parts.join('.')),errorCode('unauthenticated'));
 }finally{globalThis.fetch=saved;}
});
