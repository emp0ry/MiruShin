import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {randomBytes} from 'node:crypto';
import {runInNewContext} from 'node:vm';
import worker from '../../../sora-web-worker/src/index.mjs';

const client = await readFile(new URL('../../../web/sora-client.js',import.meta.url),'utf8');
const origin='https://my-sora.example.workers.dev';
const key=randomBytes(32).toString('hex');
const env={PAIRING_KEY:key,ALLOWED_HOSTS:'raw.githubusercontent.com'};
const target='https://raw.githubusercontent.com/emp0ry/MiruShin/main/sora-web-worker/example/demo.json';

function browser(network) {
  const store=new Map();
  function load() {
    const window={addEventListener(){}};
    runInNewContext(client,{
      window,localStorage:{
        getItem:k=>store.get(k),setItem:(k,v)=>store.set(k,v),removeItem:k=>store.delete(k),
      },URL,crypto,TextEncoder,TextDecoder,AbortController,setTimeout,clearTimeout,fetch:network,
    });
    const call=async (op,cmd={})=>JSON.parse(await window.miruSora.call(op,JSON.stringify(cmd)));
    return {call,status:()=>window.miruSora.status()};
  }
  return load;
}

test('client pairs with its own Worker, survives reload, and fails closed',async t=>{
  const upstream=t.mock.method(globalThis,'fetch',async url=>{
    assert.equal(url,target);
    return new Response('ok');
  });
  const requests=[];
  const load=browser(async(url,init)=>{
    requests.push(url);
    assert.equal(url,origin+'/v1/sora');
    assert.equal(init.credentials,'omit');
    assert.equal(init.redirect,'error');
    assert.ok(!JSON.stringify(init).includes(key));
    const request=new Request(url,{...init,headers:{...init.headers,Origin:'https://mirushin.emp0ry.com'}});
    return worker.fetch(request,env);
  });
  const {call,status}=load();
  assert.equal((await call('get',{url:target})).error,'offline');
  for(const invalid of ['https://auth.emp0ry.com',origin+'/path','http://my-sora.example.workers.dev',origin+'?key=bad']) {
    assert.equal((await call('connect',{origin:invalid,key})).error,'endpoint');
  }
  assert.equal(requests.length,0);
  assert.equal((await call('connect',{origin,key:'0'.repeat(64)})).error,'pairing');
  assert.equal(status(),'{}');
  const paired=await call('connect',{origin,key});
  assert.deepEqual(paired.value,{origin,hosts:['raw.githubusercontent.com']});
  assert.deepEqual(JSON.parse(load().status()),paired.value);
  assert.equal((await load().call('get',{url:target})).value,'ok');
  assert.equal((await call('get',{url:'https://unlisted.example.org'})).error,'host');
  assert.equal(requests.length,3);
  assert.equal(upstream.mock.callCount(),1);
  await call('disconnect');
  assert.equal(load().status(),'{}');
  assert.equal((await call('get',{url:target})).error,'offline');
});
test('unsigned success response never establishes a connection',async()=>{
  const {call,status}=browser(async()=>Response.json({version:1,hosts:['raw.githubusercontent.com']}))();
  assert.equal((await call('connect',{origin,key})).error,'pairing');
  assert.equal(status(),'{}');
});
