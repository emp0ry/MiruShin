import assert from 'node:assert/strict';
import {createHmac, randomBytes} from 'node:crypto';
import test from 'node:test';
import worker, {AiringSchedule} from '../index.mjs';

const key = randomBytes(32).toString('hex');
const device = randomBytes(16).toString('hex');
const origin = 'https://mirushin.emp0ry.com';
const sign = text => createHmac('sha256', key).update(text).digest('hex');

function request(path, data = {}) {
  const url = 'https://test.example.workers.dev/v1/' + path;
  const body = JSON.stringify({
    device, nonce:randomBytes(16).toString('hex'), time:Date.now(), ...data,
  });
  return new Request(url, {
    method:'POST', body,
    headers:{
      Origin:origin, 'Content-Type':'application/json',
      'Content-Length':String(Buffer.byteLength(body)),
      'X-Push-Signature':sign('POST\n'+url+'\n'+body),
    },
  });
}

const env = {PAIRING_KEY:key, LIMIT:{limit:async () => ({success:true})}};

test('invalid requests never reach a device queue', async () => {
  const preflight = new Request(request('pair').url, {method:'OPTIONS', headers:{Origin:origin}});
  const cors = await worker.fetch(preflight, {});
  assert.equal(cors.status, 204);
  assert.match(cors.headers.get('Access-Control-Allow-Headers'), /x-push-signature/);
  assert.equal((await worker.fetch(request('pair'), {})).status, 503);
  const unsigned = request('pair');
  unsigned.headers.delete('X-Push-Signature');
  assert.equal((await worker.fetch(unsigned, env)).status, 401);
  const stale = request('pair', {time:Date.now()-120000});
  assert.equal((await worker.fetch(stale, env)).status, 400);
  const extra = request('pair', {title:'private'});
  assert.equal((await worker.fetch(extra, env)).status, 400);
  assert.equal((await worker.fetch(request('schedule', {endpoint:'https://example.org', times:[]}), env)).status, 400);
});

test('scheduled empty push uses the public key verified at setup', async t => {
  const data = new Map();
  const storage = {
    get:k=>data.get(k), put:(k,v)=>data.set(k,v), delete:k=>data.delete(k),
    deleteAll:()=>data.clear(), setAlarm:at=>data.set('alarm',at), deleteAlarm:()=>data.delete('alarm'),
  };
  const queue = new AiringSchedule({storage,blockConcurrencyWhile:fn=>fn()});
  const SCHEDULE = {
    idFromName:id=>id,
    get(id) {
      assert.equal(id,device);
      return {fetch:(url,options)=>queue.fetch(new Request(url,options))};
    },
  };
  const send = req => worker.fetch(req, {...env,SCHEDULE});
  const pair = request('pair');
  const signature = pair.headers.get('X-Push-Signature');
  const {publicKey,proof} = await (await send(pair)).json();
  assert.equal(proof,sign('paired\n'+signature+'\n'+publicKey));
  const endpoint = 'https://web.push.apple.com/'+randomBytes(32).toString('hex');
  const due = (Math.floor(Date.now()/60000)+2)*60000;
  const schedule = request('schedule', {endpoint,times:[due]});
  const duplicate = schedule.clone();
  assert.equal((await send(schedule)).status, 204);
  assert.equal((await send(duplicate)).status, 409);
  assert.equal(data.get('alarm'),due);

  const sent = t.mock.method(globalThis,'fetch',async () => new Response(null,{status:201}));
  t.mock.method(Date,'now',()=>due);
  await queue.alarm();
  assert.equal(sent.mock.callCount(),1);
  const [target,init] = sent.mock.calls[0].arguments;
  assert.equal(target,endpoint);
  assert.equal(init.body,undefined);
  assert.equal(init.headers.Authorization.split(', k=')[1],publicKey);
  assert.equal(data.has('queue'),false);
  assert.equal(data.has('alarm'),false);
  assert.equal((await send(request('disconnect'))).status,204);
  assert.equal(data.size,0);
});

function receiverFixture(){
  const data=new Map();
  const storage={get:k=>data.get(k),put:(k,v)=>data.set(k,v),delete:k=>data.delete(k),
    deleteAll:()=>data.clear(),setAlarm:t=>data.set('alarm',t),deleteAlarm:()=>data.delete('alarm')};
  const config={...env};
  const queue=new AiringSchedule({storage,blockConcurrencyWhile:fn=>fn()},config);
  config.SCHEDULE={idFromName:id=>id,get(id){
    assert.equal(id,device);
    return {fetch:(url,options)=>queue.fetch(new Request(url,options))};
  }};
  const native=(path,extra)=>worker.fetch(request(path,extra),config);
  const site='https://test.example.workers.dev';
  const page=(path,extra={},from=site)=>{
    const body=JSON.stringify({code:device,...extra});
    return worker.fetch(new Request(site+'/push/'+path,{method:'POST',body,headers:{
      Origin:from,'Content-Type':'application/json','Content-Length':String(body.length),
    }}),config);
  };
  return {data,queue,native,page,config};
}

test('native enrollment requires a fresh single-use link and a signed schedule',async t=>{
  let now=Date.now();
  t.mock.method(Date,'now',()=>++now);
  const {data,queue,native,page,config}=receiverFixture();
  const endpoint='https://web.push.apple.com/'+randomBytes(32).toString('hex');
  const event={inbox:{viewer:42,types:['RELATED_MEDIA_ADDITION']}};
  assert.equal((await page('prepare')).status,410);
  const {publicKey}=await (await native('pair')).json();
  assert.equal((await native('begin')).status,204);
  assert.equal((await native('check')).status,425);
  assert.equal((await native('watch',event)).status,410);
  assert.equal((await page('prepare',{},origin)).status,403);
  assert.equal(await (await page('prepare')).text(),publicKey);
  assert.equal((await page('bind',{endpoint:'https://example.com/x'})).status,400);
  assert.equal((await page('bind',{endpoint})).status,204);
  assert.equal((await page('bind',{endpoint})).status,410);
  assert.equal((await native('check')).status,204);
  assert.equal((await native('watch',{...event,token:'ignored'})).status,400);
  assert.equal((await native('watch',event)).status,422);
  assert.equal(data.get('queue'),undefined);
  config.ANILIST_TOKEN=randomBytes(32).toString('hex');
  let latest=1,pushes=0;
  t.mock.method(globalThis,'fetch',async (url,req)=>{
    if(url===endpoint){
      pushes++;
      assert.equal(req.body,undefined);
      assert.equal(req.headers.Authorization.split(', k=')[1],publicKey);
      return new Response(null,{status:201});
    }
    assert.equal(url,'https://graphql.anilist.co');
    return Response.json({data:{Viewer:{id:42},Page:{notifications:[{id:latest,createdAt:latest}]}}});
  });
  assert.equal((await native('test')).status,204);
  assert.equal(pushes,1);
  assert.equal((await native('watch',event)).status,204);
  now=data.get('alarm');
  await queue.alarm();
  assert.equal(pushes,1);
  latest++;
  now=data.get('alarm');
  await queue.alarm();
  assert.equal(pushes,2);
  assert.equal((await native('cancel')).status,204);
  assert.equal(data.has('queue'),false);
  assert.equal((await native('check')).status,204);
  assert.equal((await native('disconnect')).status,204);
  assert.equal(data.size,0);
});

test('AniList checks never follow redirects or accept them as a baseline',async t=>{
  let now=Date.now();
  t.mock.method(Date,'now',()=>++now);
  const {data,native,config}=receiverFixture();
  config.ANILIST_TOKEN=randomBytes(32).toString('hex');
  const calls=[];
  t.mock.method(globalThis,'fetch',async (url,options)=>{
    calls.push([url,options.redirect]);
    return Response.redirect('https://example.org/',307);
  });
  await native('pair');
  const response=await native('schedule',{
    endpoint:'https://web.push.apple.com/'+randomBytes(32).toString('hex'),
    times:[],inbox:{viewer:42,types:['RELATED_MEDIA_ADDITION']},
  });
  assert.deepEqual(calls,[['https://graphql.anilist.co','manual']]);
  assert.equal(response.status,422);
  assert.equal(data.has('queue'),false);
  assert.equal(data.has('alarm'),false);
});

test('unused device codes expire and erase the temporary key',async t=>{
  let now=Date.now();
  t.mock.method(Date,'now',()=>++now);
  const {data,queue,native,page}=receiverFixture();
  await native('pair');
  await native('begin');
  now+=11*60000;
  assert.equal((await page('prepare')).status,410);
  await queue.alarm();
  assert.equal(data.size,0);
});

test('receiver is installable, isolated and opens the app via a user gesture',async()=>{
  const get=path=>worker.fetch(new Request('https://test.example.workers.dev/push/'+path),env);
  const html=await get('');
  assert.equal(html.headers.get('Referrer-Policy'),'no-referrer');
  assert.match(html.headers.get('Content-Security-Policy'),/frame-ancestors 'none'/);
  assert.match(await html.text(),/href="mirushin:\/\/notifications"/);
  assert.equal((await (await get('manifest.webmanifest')).json()).scope,'/push/');
  for(const path of ['receiver.js','sw.js']){
    const res=await get(path);
    assert.match(res.headers.get('Content-Type'),/javascript/);
    const js=await res.text();
    assert.doesNotMatch(js,/ANILIST_TOKEN|PAIRING_KEY|__name/);
    assert.doesNotThrow(()=>new Function(js));
  }
});
