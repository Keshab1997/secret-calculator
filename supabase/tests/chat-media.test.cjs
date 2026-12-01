const { test } = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const source = fs.readFileSync('supabase/functions/chat-media/index.ts', 'utf8');
const endpoint = 'https://itjjtddqhswhlbzutocy.supabase.co/functions/v1/chat-media';
const query = '?room=ABC123&object=0123456789abcdef0123456789abcdef.bin';
const bound = endpoint + query + '&message=key123';
function setup({member=true, record, deletionFails=false, firebaseFails=false}={}) {
  let handler; const calls=[];
  const fetch = async (url, options={}) => {
    url=String(url); calls.push({url,options});
    if(url.includes('firebasedatabase.app')) {
      if(firebaseFails) throw new Error('network');
      if(url.includes('/members.json')) return new Response(JSON.stringify(member ? {uid:{peerId:'peer'}} : {error:'Permission denied'}),{status:member?200:401});
      return new Response(JSON.stringify(record ?? null));
    }
    if(options.method==='DELETE') {
      if(deletionFails) throw new Error('storage down');
      return new Response(null,{status:200});
    }
    if(url.includes('/rpc/')) return new Response('true');
    return new Response(new Uint8Array(28));
  };
  vm.runInNewContext(source, {URL,Response,Request,Uint8Array,AbortSignal,Date,fetch,Deno:{serve:h=>handler=h,env:{get:name=>name==='SUPABASE_URL'?'https://storage.example':'server-only-key'}}});
  return {calls, send:(url=bound,headers={Authorization:'Bearer firebase-token'})=>handler(new Request(url,{headers}))};
}
const validRecord=()=>({imageUrl:bound,timestamp:Date.now()-1000,expiresInSeconds:300});
test('no login: no Firebase or storage calls',async()=>{
 const s=setup();assert.equal((await s.send(bound,{})).status,401);assert.equal(s.calls.length,0);
});
test('valid token in a different room is denied before any storage call',async()=>{
 const s=setup({member:false});assert.equal((await s.send()).status,403);assert.equal(s.calls.length,1);
});
test('Firebase outage fails closed',async()=>{
 const s=setup({firebaseFails:true});assert.equal((await s.send()).status,503);assert.equal(s.calls.length,1);
});
test('unbound upload cannot be read',async()=>{
 const s=setup();assert.equal((await s.send(endpoint+query)).status,409);assert.equal(s.calls.length,1);
});
test('deleted message never downloads or deletes an unrelated object',async()=>{
 const s=setup();assert.equal((await s.send()).status,410);assert.equal(s.calls.length,2);
});
test('wrong-object or wrong-service reference is denied',async()=>{
 for(const imageUrl of [bound.replace('abcdef.bin','abcdee.bin'),bound.replace('itjjtddqhswhlbzutocy.supabase.co','evil.example')]) {
  const s=setup({record:{...validRecord(),imageUrl}});assert.equal((await s.send()).status,403);assert.equal(s.calls.length,2);
 }
});
test('live bound message downloads bounded encrypted bytes',async()=>{
 const s=setup({record:validRecord()});const r=await s.send();assert.equal(r.status,200);assert.equal((await r.arrayBuffer()).byteLength,28);
 const last=s.calls.at(-1);assert.ok(last.options.headers.Authorization.includes('server-only-key'));
 assert.equal(s.calls[0].options.headers,undefined);
});
test('server expiry denies and attempts physical deletion',async()=>{
 const s=setup({record:{...validRecord(),timestamp:Date.now()-400000}});assert.equal((await s.send()).status,410);assert.equal(s.calls.at(-1).options.method,'DELETE');
});
test('expiry still denies when storage deletion fails',async()=>{
 const s=setup({deletionFails:true,record:{...validRecord(),timestamp:Date.now()-400000}});assert.equal((await s.send()).status,410);
});
test('explicit expiry cannot extend the original duration',async()=>{
 const s=setup({record:{...validRecord(),timestamp:Date.now()-400000,expiresAt:Date.now()+999999}});assert.equal((await s.send()).status,410);
});
test('unsupported duration and invalid timestamp are not downloadable',async()=>{
 for(const record of [{...validRecord(),expiresInSeconds:42},{...validRecord(),timestamp:'pending'}]) {
  const s=setup({record});assert.notEqual((await s.send()).status,200);assert.equal(s.calls.length,2);
 }
});
