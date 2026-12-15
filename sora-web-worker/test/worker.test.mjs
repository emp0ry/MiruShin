import test from 'node:test';
import assert from 'node:assert/strict';
import {createHmac, randomBytes} from 'node:crypto';
import worker from '../src/index.mjs';

const endpoint='https://personal.owner.workers.dev/v1/sora';
const origin='https://mirushin.emp0ry.com';
const key=randomBytes(32).toString('hex');
const env={PAIRING_KEY:key,ALLOWED_HOSTS:'api.example.org, raw.githubusercontent.com, localhost,127.0.0.1,other.workers.dev,auth.emp0ry.com'};
const mac=msg=>createHmac('sha256',key).update(msg).digest('hex');
function make(data, opts={}) {
  const body=JSON.stringify({nonce:randomBytes(16).toString('hex'),time:Date.now(),...data});
  const sig=mac(endpoint+'\n'+body);
  return new Request(endpoint,{method:'POST',body,headers:{Origin:origin,
    'Content-Type':'application/json','X-Sora-Signature':sig,...opts}});
}
const get=(url,options)=>worker.fetch(make({action:'get',url},options),env);
test('pairing proves possession and sends no key',async()=>{
  const req=make({action:'ping'});
  const res=await worker.fetch(req,env);
  assert.equal(res.status,200);
  assert.deepEqual(await res.json(),{version:1,proof:mac('paired\n'+req.headers.get('x-sora-signature')),
    hosts:['api.example.org','raw.githubusercontent.com']});
  assert.equal(res.headers.get('access-control-allow-origin'),origin);
  assert.equal(res.headers.get('cache-control'),'no-store');
});
test('only the app origin may preflight, unsigned and stale requests fail',async()=>{
  const req=o=>new Request(endpoint,{method:'OPTIONS',headers:{origin:o}});
  assert.equal((await worker.fetch(req(origin),env)).status,204);
  assert.equal((await worker.fetch(req('https://another.example'),env)).status,403);
  assert.equal((await worker.fetch(make({action:'ping'}),{})).status,503);
  assert.equal((await worker.fetch(make({time:1}),env)).status,401);
  assert.equal((await get('https://api.example.org/',{'X-Sora-Signature':'0'.repeat(64)})).status,401);
  assert.equal((await worker.fetch(make({action:'post'}),env)).status,400);
});
test('fixed HTTPS allowlist denies private, foreign and control destinations',async t=>{
  const network=t.mock.method(globalThis,'fetch',async()=>{throw Error()});
  for(const url of ['http://api.example.org','https://api.example.org:8080','https://user@api.example.org',
      'https://localhost','https://127.0.0.1','https://[::1]','https://other.workers.dev',
      'https://auth.emp0ry.com','https://api.example.org.other.org','https://other.org']){
    assert.equal((await get(url)).status,403,url);
  }
  assert.equal(network.mock.callCount(),0);
});
test('returns bounded documents with fresh headers, never cookies, redirects or media',async t=>{
  const target='https://api.example.org/document';
  const mock=t.mock.method(globalThis,'fetch',async(url,init)=>{
    assert.equal(url,target);
    assert.equal(init.redirect,'manual');
    assert.equal(init.method,'GET');
    assert.deepEqual(Object.keys(init.headers),['Accept']);
    return new Response('ok',{headers:{'Set-Cookie':'example=example'}});
  });
  const reply=await get(target,{'Cookie':'name=test','Authorization':'Bearer placeholder'});
  assert.equal(reply.headers.get('Set-Cookie'),null);
  assert.deepEqual(await reply.json(),{body:'ok',status:200});
  mock.mock.mockImplementation(async()=>Response.redirect('https://example.org'));
  assert.equal((await get(target)).status,422);
  mock.mock.mockImplementation(async()=>new Response('media',{headers:{'Content-Type':'video/mp4'}}));
  assert.equal((await get(target)).status,415);
  mock.mock.mockImplementation(async()=>new Response('x'.repeat(2*1024*1024+1)));
  assert.equal((await get(target)).status,413);
});
