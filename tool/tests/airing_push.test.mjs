import test from 'node:test';
import assert from 'node:assert/strict';
import {generateKeyPairSync, verify} from 'node:crypto';
import service,{AiringSchedule,validSchedule,authorization} from '../../airing-push/index.mjs';
import {readFile} from 'node:fs/promises';
import {runInNewContext} from 'node:vm';

const origin='https://mirushin.emp0ry.com';
const endpoint='https://web.push.apple.com/'+ 'a'.repeat(80);
const pair=generateKeyPairSync('ec',{namedCurve:'P-256'});
const secret=JSON.stringify(pair.privateKey.export({format:'jwk'}));
const minute=60000;
const next = ()=>(Math.floor(Date.now()/minute)+2)*minute;

test('push API accepts only limited provider endpoints and a bounded future queue',async()=>{
  const at=next(), data={endpoint,times:[at]};
  assert.equal(validSchedule(data,Date.now()),true);
  for(const bad of [{title:'Example'},{times:[at,at]},{times:[at-2*minute]},
    {times:[at+32*86400000]},{times:Array.from({length:65},(_,i)=>at+i*minute)},
    {endpoint:'https://evil.example/data'},{endpoint:endpoint+'?x=1'},
    {endpoint:endpoint.replace('.com/','.com.evil.org/')},{endpoint:endpoint.replace('https:','http:')}])
    assert.equal(validSchedule({...data,...bad},Date.now()),false);
  const request=new Request('https://worker.invalid/v1/schedule',{method:'POST',headers:{Origin:'https://other.invalid'}});
  assert.equal((await service.fetch(request,{})).status,403);
});

test('VAPID uses a signed ES256 token limited to the push service',async()=>{
  const audience=new URL(endpoint).origin;
  const token=await authorization(secret,audience);
  const [a,b,sig]=token.split('t=')[1].split(',')[0].split('.');
  const payload=JSON.parse(Buffer.from(b,'base64url'));
  assert.equal(payload.sub,origin);
  assert.equal(payload.aud,audience);
  assert.ok(payload.exp>Date.now()/1000 && payload.exp<Date.now()/1000+86400);
  assert.ok(verify('sha256',Buffer.from(a+'.'+b),{key:pair.publicKey,dsaEncoding:'ieee-p1363'},Buffer.from(sig,'base64url')));
  assert.equal(await authorization(secret,audience),token);
});

test('empty push wakes a browser, coalesces overdue slots, retries briefly and purges expired subscriptions',async t=>{
  let queued,alarm;
  const storage={get:()=>queued,put:(_,data)=>queued=data,deleteAll:()=>queued=null,
    setAlarm:time=>alarm=time,deleteAlarm:()=>alarm=null};
  const queue=new AiringSchedule({storage},{VAPID_KEY:secret});
  let code=201;
  const calls=t.mock.method(globalThis,'fetch',async()=>new Response(null,{status:code}));
  const at=next(),now=Date.now();
  await queue.replace(endpoint,[now-minute,now,at]);
  await queue.alarm();
  assert.equal(calls.mock.callCount(),1);
  const [target,init]=calls.mock.calls[0].arguments;
  assert.equal(target,endpoint);
  assert.equal(init.body,undefined);
  assert.equal(init.redirect,'manual');
  assert.equal(alarm,at);
  await queue.replace(endpoint,[now,at]);
  code=503;
  await queue.alarm();
  assert.equal(queued.retries,1);
  code=410;
  await queue.alarm();
  assert.equal(queued,null);
  assert.equal(alarm,null);
});

test('push worker builds localized reminders locally, opens only MiruShin and never intercepts HTTP',async()=>{
  const handlers={};
  const scope=origin+'/app/';
  let opened,notice;
  let data={lang:'ru',items:[{media:21,title:'One Piece',episode:45,at:Date.now()}]};
  const self={registration:{scope,showNotification:(title,options)=>notice={title,...options}},
    clients:{matchAll:async()=>[],openWindow:url=>opened=url},addEventListener:(type,fn)=>handlers[type]=fn};
  const code=await readFile(new URL('../../web/airing-worker.js',import.meta.url),'utf8');
  runInNewContext(code,{URL,self,importScripts(){},airingStore:async update=>data=update(data)});
  assert.equal(handlers.fetch,undefined);
  let task;
  const waitUntil=promise=>task=promise;
  handlers.push({waitUntil});
  await task;
  assert.equal(notice.title,'One Piece');
  assert.equal(notice.body,'Вышла серия 45');
  assert.equal(data.items.length,0);
  handlers.notificationclick({notification:{...notice,close(){}},waitUntil});
  await task;
  assert.equal(opened,scope+'#/media/anilist%3A21');
  handlers.notificationclick({notification:{data:{media:'https://example.org'},close(){}},waitUntil});
  await task;
  assert.equal(opened,scope+'#/library');
});
