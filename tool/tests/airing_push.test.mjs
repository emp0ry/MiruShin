import test from 'node:test';
import assert from 'node:assert/strict';
import {generateKeyPairSync, randomBytes, verify} from 'node:crypto';
import service,{AiringSchedule,validSchedule,authorization} from '../../airing-push/index.mjs';
import {readFile} from 'node:fs/promises';
import {runInNewContext} from 'node:vm';

const origin='https://mirushin.emp0ry.com';
const endpoint='https://web.push.apple.com/'+ 'a'.repeat(80);
const pair=generateKeyPairSync('ec',{namedCurve:'P-256'});
const secret=JSON.stringify(pair.privateKey.export({format:'jwk'}));
const minute=60000;
const next = ()=>(Math.floor(Date.now()/minute)+2)*minute;

const token = 'test-token-0123456789%2BABC%2F456%3D';
const wns = 'https://wns2-sg2p.notify.windows.com';
const edge = wns+'/w/?token='+token;
const chrome = 'https://fcm.googleapis.com/wp/abc-def:0123456789_abcdefghijkl';
const firefox = 'https://updates.push.services.mozilla.com/wpush/v2/'+'a'.repeat(80)+'==';

test('allow only the expected push service hosts and paths for registration and updates', () => {
  const now = Date.now(), at = next();
  for (const url of [
    edge, wns+'/?token='+token,
    'https://fcm.googleapis.com/fcm/send/abc-def:0123456789_abcdefghijkl',
    chrome, firefox, endpoint,
  ]) {
    for (const times of [[], [at]]) {
      assert.equal(validSchedule({endpoint:url, times}, now), true, url);
    }
  }
  for (const url of [
    wns+'/other/?token='+token, wns+'/w/?token=short', edge+'&extra=1',
    edge+'#more', edge.replace('.com/', '.com.example.org/'),
    edge.replace('https:', 'http:'), edge.replace('wns2-', 'user@wns2-'),
  ]) {
    assert.equal(validSchedule({endpoint:url, times:[]}, now), false, url);
  }
});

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
  const other=generateKeyPairSync('ec',{namedCurve:'P-256'});
  const second=await authorization(JSON.stringify(other.privateKey.export({format:'jwk'})),audience);
  assert.notEqual(second.split(', k=')[1],token.split(', k=')[1]);
});

test('empty push wakes a browser, coalesces overdue slots, retries briefly and purges expired subscriptions',async t=>{
  let queued,alarm;
  const storage={get:key=>key==='vapid' ? secret : key==='queue' ? queued : undefined,put:(_,data)=>queued=data,delete:()=>queued=null,
    setAlarm:time=>alarm=time,deleteAlarm:()=>alarm=null};
  const queue=new AiringSchedule({storage});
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

const poster = 'https://s4.anilist.co/file/anilistcdn/media/anime/cover/large/bx21-test.jpg';
const scope = origin+'/app/';
const icon = scope+'icons/Icon-192.png';
const episode = {media:21, title:'One Piece', episode:45, at:Date.now()};

const worker='https://personal.example.workers.dev';
const pairingKey=randomBytes(32).toString('hex');
const connect=(client,address=worker,key=pairingKey)=>
  client.call('connect','',JSON.stringify({address,key}));

function workerEnv() {
  const devices=new Map();
  const env={
    PAIRING_KEY:pairingKey,LIMIT:{limit:async()=>({success:true})},
    SCHEDULE:{idFromName:id=>id,get:id=>{
      if (!devices.has(id)) {
        const data=new Map();
        const storage={
          get:k=>data.get(k),put:(k,v)=>data.set(k,v),delete:k=>data.delete(k),
          deleteAll:()=>data.clear(),setAlarm:t=>data.set('alarm',t),deleteAlarm:()=>data.delete('alarm'),
        };
        const queue=new AiringSchedule({storage,blockConcurrencyWhile:fn=>fn()},env);
        devices.set(id,{data,alarm:()=>queue.alarm(),fetch:(url,options)=>queue.fetch(new Request(url,options))});
      }
      return devices.get(id);
    }},
  };
  return {devices,env};
}

async function browserClient({url=edge,platform='Win32',userAgent='Edg',standalone}={},backend=workerEnv()) {
  const state={subscribed:false,unsubscribed:false,online:true,sent:[],storage:new Map(),backend};
  const {storage}=state;
  const subscription={endpoint:url,unsubscribe:async()=>{ state.unsubscribed=true;state.subscribed=false; }};
  const reg={
    scope,active:true,getNotifications:async()=>[],
    pushManager:{
      subscribe:async({applicationServerKey})=>{
        assert.equal(applicationServerKey.length,65);
        state.subscribed=true;
        return subscription;
      },
      getSubscription:async()=>state.subscribed ? subscription : null,
    },
  };
  const context={
    URL,Date,atob,crypto:globalThis.crypto,TextEncoder,AbortController,setTimeout,clearTimeout,isSecureContext:true,
    document:{baseURI:scope},indexedDB:{},Notification:{permission:'granted',requestPermission:async()=>'granted'},PushManager:{},
    localStorage:{getItem:k=>storage.get(k),setItem:(k,v)=>storage.set(k,v),removeItem:k=>storage.delete(k)},
    navigator:{
      userAgent,platform,standalone,locks:{request:(_,fn)=>fn()},
      serviceWorker:{register:async()=>reg,getRegistration:async()=>reg},
    },
    airingStore:async update=>state.local=update(state.local),
    airingConnection:async update=>{
      if (update) {
        state.beforeCommit?.();
        if (state.rejectWrite) throw new Error('QuotaExceededError');
        state.connection=structuredClone(update(state.connection));
      }
      return structuredClone(state.connection);
    },
    fetch:async(url,init)=>{
      if (!state.online) throw new Error('offline');
      const request=new Request(url,{...init, headers:{
        ...init.headers,Origin:origin,'Content-Length':String(Buffer.byteLength(init.body)),
      }});
      state.sent.push({request:request.clone(),body:JSON.parse(init.body)});
      if (state.fakeProof) return Response.json({publicKey:'A'.repeat(87),proof:'0'.repeat(64)});
      return service.fetch(request,backend.env);
    },
  };
  state.reg=reg;
  state.serviceWorker=context.navigator.serviceWorker;
  context.window=context;
  const code=await readFile(new URL('../../web/airing-client.js',import.meta.url),'utf8');
  state.load=()=>{runInNewContext(code,context);return context.miruAiring;};
  return state;
}

test('pairing rejects invalid addresses, mismatched secrets and forged responses before subscription',async()=>{
  const browser=await browserClient();
  const client=browser.load();
  assert.equal(client.status(),'unpaired');
  assert.equal(await client.call('enable','42'),'unpaired');
  for (const address of ['http://push.example.workers.dev',worker+'/extra',worker+'?key=x',
    'https://push.example.org','https://user@push.example.workers.dev',worker+':8443']) {
    assert.equal(await connect(client,address),'address');
  }
  assert.equal(browser.sent.length,0);
  assert.equal(await connect(client,worker,'b'.repeat(64)),'key');
  assert.equal(browser.backend.devices.size,0);
  browser.fakeProof=true;
  assert.equal(await connect(client),'key');
  assert.equal(client.address(),'');
  assert.equal(client.status(),'unpaired');
  assert.equal(browser.storage.size,0);
  for (const {body} of browser.sent)
    assert.deepEqual(Object.keys(body).sort(),['device','nonce','time']);
});

test('first pairing and ID restore need no access to prior browser subscriptions',async()=>{
  for (const restore of [false,true]) {
    const browser=await browserClient({platform:'MacIntel',userAgent:'Safari',standalone:true});
    let lookups=0;
    browser.serviceWorker.getRegistration=async()=>{ lookups++; throw new Error('NotAllowedError'); };
    const client=browser.load();
    if (restore) {
      const payload=JSON.stringify({address:worker,key:pairingKey});
      assert.equal(await client.call('restore','',payload,()=>true),'restored');
    } else assert.equal(await connect(client),'off');
    assert.equal(lookups,0);
    assert.equal(client.address(),worker);
    assert.equal(client.viewer(),'');
    assert.equal(browser.subscribed,false);
    assert.equal(browser.sent.length,1);
  }
});

test('unavailable notification history does not block legacy cleanup or switching Workers',async()=>{
  const browser=await browserClient();
  browser.storage.set('mirushin.airing.viewer.v1','42');
  browser.subscribed=true;
  browser.reg.getNotifications=async()=>{ throw new Error('InvalidStateError'); };
  const client=browser.load();
  assert.equal(await connect(client),'off');
  assert.equal(browser.subscribed,false);
  assert.equal(client.viewer(),'');
  assert.equal(await client.call('enable','42'),'on');
  const replacement='https://new.example.workers.dev';
  assert.equal(await connect(client,replacement),'off');
  assert.equal(browser.subscribed,false);
  assert.equal(client.address(),replacement);
  assert.equal(client.viewer(),'');
  assert.equal(await client.call('disconnect'),'unpaired');
});

test('pairing distinguishes browser storage, previous subscription and network failures',async()=>{
  const browser=await browserClient();
  const client=browser.load();
  browser.online=false;
  assert.equal(await connect(client),'network');
  browser.online=true;
  const {LIMIT}=browser.backend.env;
  browser.backend.env.LIMIT={limit:async()=>({success:false})};
  assert.equal(await connect(client),'limited');
  browser.backend.env.LIMIT=LIMIT;
  browser.storage.set('mirushin.airing.viewer.v1','42');
  browser.reg.pushManager.getSubscription=async()=>{throw new Error('InvalidStateError');};
  assert.equal(await connect(client),'subscription');
  assert.equal(client.address(),'');
  assert.equal(client.viewer(),'42');
  browser.reg.pushManager.getSubscription=async()=>null;
  browser.rejectWrite=true;
  assert.equal(await connect(client),'storage');
  assert.equal(client.address(),'');
  assert.equal(client.viewer(),'42');
});

test('personal Worker isolates devices, rejects replay and forgets only the disconnected device',async()=>{
  const backend=workerEnv();
  const a=await browserClient({},backend), b=await browserClient({url:firefox},backend);
  const first=a.load(), second=b.load();
  for (const client of [first,second]) {
    assert.equal(await connect(client),'off');
    assert.equal(await client.call('enable','42'),'on');
    assert.equal(await client.call('sync','42',JSON.stringify({items:[{...episode,at:next()}]})),'on');
  }
  const [one,two]=Array.from(backend.devices.values(),d=>d.data);
  assert.notEqual(one.get('vapid'),two.get('vapid'));
  assert.equal(one.get('queue').endpoint,edge);
  assert.equal(two.get('queue').endpoint,firefox);
  const {request}=a.sent.at(-1);
  assert.equal((await service.fetch(request,backend.env)).status,409);
  const headers={Origin:origin,'Content-Type':'application/json','Content-Length':'2'};
  const unsigned=new Request(worker+'/v1/schedule',{method:'POST',headers,body:'{}'});
  assert.equal((await service.fetch(unsigned,backend.env)).status,401);
  assert.equal(await connect(first,worker,''),'on');
  assert.equal(await connect(first,'https://other.example.workers.dev','a'.repeat(64)),'key');
  assert.equal(first.address(),worker);
  assert.equal(first.status(),'on');
  assert.equal(await first.call('disconnect'),'unpaired');
  assert.equal(first.viewer(),'');
  assert.equal(one.size,0);
  assert.equal(second.status(),'on');
  assert.equal(two.get('queue').endpoint,firefox);
  assert.equal(await connect(second,'https://other.example.workers.dev'),'off');
  assert.equal(two.size,0);
  assert.equal(b.unsubscribed,true);
});

test('cancel works after browser subscription loss and a recreated Worker requires a new opt-in',async()=>{
  const browser=await browserClient();
  const client=browser.load();
  assert.equal(await connect(client),'off');
  assert.equal(await client.call('enable','42'),'on');
  assert.equal(await client.call('sync','42',JSON.stringify({items:[{...episode,at:next()}]})),'on');
  const [device]=browser.backend.devices.values();
  assert.ok(device.data.has('queue'));
  browser.subscribed=false;
  assert.equal(await client.call('disable','42'),'off');
  assert.equal(device.data.has('queue'),false);
  assert.equal(device.data.has('vapid'),true);
  assert.equal(await client.call('enable','42'),'on');
  device.data.clear();
  assert.equal(await connect(client,worker,''),'off');
  assert.equal(browser.subscribed,false);
  assert.equal(device.data.has('vapid'),true);
  assert.equal(await client.call('enable','42'),'on');
  browser.online=false;
  assert.equal(await client.call('disconnect'),'unpaired');
  assert.equal(client.address(),'');
  assert.equal(browser.subscribed,false);
  assert.equal(browser.storage.size,0);
});

test('MiruShin ID restores only a verified pairing and never copies device opt-in',async()=>{
  const backend=workerEnv();
  const a=await browserClient({},backend), b=await browserClient({},backend);
  const first=a.load(), second=b.load();
  assert.equal(await connect(first),'off');
  assert.equal(await first.call('enable','42'),'on');
  const raw=()=>JSON.stringify({address:worker,key:pairingKey});
  assert.equal(await second.call('restore','',raw(),()=>true),'restored');
  assert.equal(second.status(),'off');
  assert.equal(second.viewer(),'');
  assert.equal(b.subscribed,false);
  assert.equal(b.sent.length,1);
  assert.equal(b.sent[0].request.url,worker+'/v1/pair');
  const record=tab=>tab.connection;
  assert.notEqual(record(a).device,record(b).device);
  assert.notEqual(record(a).publicKey,record(b).publicKey);
  const before=record(a);
  assert.equal(await first.call('restore','',raw(),()=>true),'restored');
  assert.deepEqual(before,record(a));
  assert.equal(first.status(),'on');
  const replacement=JSON.stringify({address:'https://new.example.workers.dev',key:pairingKey});
  let current=true;
  const handle=backend.env.LIMIT.limit;
  backend.env.LIMIT.limit=async()=>{current=false;return {success:true};};
  assert.equal(await first.call('restore','',replacement,()=>current),'failed');
  backend.env.LIMIT.limit=handle;
  assert.deepEqual(before,record(a));
  assert.equal(first.status(),'on');
  assert.equal(await first.call('restore','',replacement,()=>true),'restored');
  assert.equal(first.status(),'off');
  assert.equal(a.unsubscribed,true);
  assert.equal(first.viewer(),'');
});

test('full localStorage does not block pairing, alerts, ID export or disconnect across tabs',async()=>{
  const browser=await browserClient();
  browser.storage.set('flutter.metadata.cache.demo','untouched');
  browser.storage.set=()=>{throw new Error('QuotaExceededError');};
  const first=browser.load();
  assert.equal(await connect(first),'off');
  assert.equal(await first.call('enable','42'),'on');
  const second=browser.load();
  assert.equal(await second.call('refresh'),'on');
  assert.equal(second.viewer(),'42');
  assert.deepEqual(JSON.parse(await second.call('export')),{origin:worker,key:pairingKey});
  assert.equal(await second.call('sync','42',JSON.stringify({items:[],lang:'ru'})),'on');
  assert.equal(await first.call('disable','42'),'off');
  assert.equal(await second.call('refresh'),'off');
  assert.equal(await second.call('disconnect'),'unpaired');
  assert.equal(await first.call('export'),'');
  assert.equal(first.viewer(),'');
  assert.equal(browser.storage.get('flutter.metadata.cache.demo'),'untouched');
  assert.equal(browser.connection,null);
});

test('legacy pairing migrates only after the transaction commits and preserves device opt-in',async()=>{
  const browser=await browserClient();
  const client=browser.load();
  await connect(client);
  await client.call('enable','42');
  const {viewer,...old}=browser.connection;
  browser.connection=null;
  browser.storage.set('mirushin.airing.connection.v1',JSON.stringify(old));
  browser.storage.set('mirushin.airing.viewer.v1',viewer);
  browser.rejectWrite=true;
  const next=browser.load();
  assert.equal(await next.call('refresh'),'failed');
  assert.equal(browser.storage.size,2);
  browser.rejectWrite=false;
  assert.equal(await next.call('refresh'),'on');
  assert.deepEqual(browser.connection,{...old,viewer});
  assert.equal(browser.storage.size,0);
  assert.equal(browser.unsubscribed,false);
  assert.equal(await next.call('disconnect'),'unpaired');
  assert.equal(await browser.load().call('refresh'),'unpaired');
});

test('a cancelled ID restore cannot commit after IndexedDB opens',async()=>{
  const browser=await browserClient();
  let active=true;
  browser.beforeCommit=()=>{active=false;};
  const client=browser.load();
  const payload=JSON.stringify({address:worker,key:pairingKey});
  assert.equal(await client.call('restore','',payload,()=>active),'failed');
  assert.equal(client.address(),'');
  assert.equal(await client.call('export'),'');
});

test('legacy viewer is cleared locally without contacting a default server',async()=>{
  const browser=await browserClient();
  browser.storage.set('mirushin.airing.viewer.v1','42');
  browser.subscribed=true;
  const client=browser.load();
  assert.equal(client.status(),'unpaired');
  assert.equal(await client.call('disable','42'),'unpaired');
  assert.equal(client.viewer(),'');
  assert.equal(browser.unsubscribed,true);
  assert.equal(browser.sent.length,0);
});

async function checkSubscription(options) {
  const {url}=options;
  const browser=await browserClient(options);
  const {load,sent}=browser;
  const client=load();
  assert.equal(await connect(client),'off');
  assert.equal(client.address(),worker);
  assert.equal(await client.call('prepare'),'off');
  assert.equal(await client.call('enable','42'),'on');
  const reopened=load();
  await reopened.call('refresh');
  assert.equal(reopened.status(),'on');
  const at=next();
  const payload=JSON.stringify({lang:'ru',items:[{...episode,poster,at}]});
  assert.equal(await reopened.call('sync','42',payload),'on');
  assert.equal(browser.local.items[0].poster,poster);
  const schedules=()=>sent.slice(1).map(({body:{device,nonce,time,...data}})=>data);
  assert.deepEqual(schedules(),[{endpoint:url,times:[]},{endpoint:url,times:[at]}]);
  for (const {request,body} of sent) {
    assert.equal(new URL(request.url).origin,worker);
    assert.equal(JSON.stringify([body,...request.headers]).includes(pairingKey),false);
  }
  browser.online=false;
  assert.equal(await reopened.call('sync','42',payload),'failed');
  assert.equal(reopened.status(),'on');
  browser.online=true;
  assert.equal(await reopened.call('disable','42'),'off');
  assert.equal(browser.unsubscribed,true);
  assert.equal(browser.local,null);
  assert.equal(sent.at(-1).request.url,worker+'/v1/cancel');
  assert.deepEqual(schedules().at(-1),{});
  assert.equal([...browser.backend.devices.values()][0].data.has('queue'),false);
  assert.equal(reopened.address(),worker);
  browser.online=false;
  browser.unsubscribed=false;
  assert.equal(await reopened.call('enable','42'),'failed');
  assert.equal(browser.unsubscribed,true);
  assert.equal(reopened.status(),'off');
}

for (const browser of [
  {url:edge, platform:'Win32', userAgent:'Edg', standalone:true},
  {url:edge, platform:'Win32', userAgent:'Edg'},
  {url:chrome, platform:'Win32', userAgent:'Chrome'},
  {url:chrome, platform:'Linux armv8l', userAgent:'Android Chrome'},
  {url:chrome, platform:'Linux x86_64', userAgent:'Chrome'},
  {url:firefox, platform:'Linux x86_64', userAgent:'Firefox'},
  {url:endpoint, platform:'MacIntel', userAgent:'Safari'},
  {url:endpoint, platform:'iPhone', userAgent:'iPhone Safari', standalone:true},
]) {
  const name = [browser.platform,browser.userAgent,browser.standalone ? 'PWA' : 'tab'].join(' ');
  test(name+' registers, syncs times only and handles offline failures',()=>checkSubscription(browser));
}

async function pushWorker(items, {platform='Win32', image=true, thumbnail=true, rejectImage=false, inbox} = {}) {
  const handlers={};
  const attempts=[];
  let opened, data={lang:'ru',items,inbox};
  const self={
    navigator:{platform}, Notification:{prototype:{...(thumbnail ? {icon:''} : {}),...(image ? {image:''} : {})}},
    registration:{scope,async showNotification(title,options) {
      attempts.push({title,...options});
      if (rejectImage && (options.image || options.icon===poster)) throw new TypeError('Image unavailable');
    }},
    clients:{matchAll:async()=>[],openWindow:url=>opened=url},addEventListener:(type,fn)=>handlers[type]=fn};
  const code=await readFile(new URL('../../web/airing-worker.js',import.meta.url),'utf8');
  runInNewContext(code,{URL,self,importScripts(){},airingStore:async update=>data=update(data)});
  assert.equal(handlers.fetch,undefined);
  let task;
  const waitUntil=promise=>task=promise;
  handlers.push({waitUntil});
  await task;
  return {attempts, data, async click(media) {
    handlers.notificationclick({notification:{data:{media,inbox:attempts[0].data.inbox},close(){}},waitUntil});
    await task;
    return opened;
  }};
}

test('old schedules still show reminders and open only MiruShin',async()=>{
  const {attempts:[notice],data,click} = await pushWorker([episode]);
  assert.equal(notice.title,'One Piece');
  assert.equal(notice.body,'Вышла серия 45');
  assert.equal(notice.icon,icon);
  assert.equal(notice.image,undefined);
  assert.equal(data.items.length,0);
  assert.equal(await click(notice.data.media),scope+'#/media/anilist%3A21');
  assert.equal(await click('https://example.org'),scope+'#/library');
});

test('single releases attach a separate poster without replacing the app logo',async()=>{
  for (const platform of ['Win32','Windows','Linux x86_64','Android','MacIntel','iPhone','']) {
    const {attempts,click} = await pushWorker([{...episode,poster}], {platform});
    assert.equal(attempts.length,1);
    const [notice] = attempts;
    assert.equal(notice.image,poster);
    assert.equal(notice.icon,icon);
    assert.equal(await click(notice.data.media),scope+'#/media/anilist%3A21');
  }
});

test('thumbnail-only browsers can display the poster and keep the app badge',async()=>{
  const {attempts:[notice],click} = await pushWorker([{...episode,poster}], {image:false});
  assert.equal(notice.icon,poster);
  assert.equal(notice.badge,icon);
  assert.equal(notice.image,undefined);
  assert.equal(await click(notice.data.media),scope+'#/media/anilist%3A21');
  const {attempts} = await pushWorker([{...episode,poster}], {image:false,rejectImage:true});
  assert.equal(attempts.length,2);
  assert.equal(attempts[1].icon,icon);
  assert.equal(attempts[1].tag,notice.tag);
});

test('summaries, unsupported browsers and untrusted artwork keep just the app logo',async()=>{
  const item = {...episode,poster};
  for (const [items,options] of [
    [[item],{image:false,thumbnail:false}],
    [[{...item,poster:poster.replace('anilist.co','anilist.co.example.org')}]],
    [[{...item,poster:poster+'?private=1'}]], [[{...item,poster:'http://localhost/logo.jpg'}]],
    [[{...item,poster:poster.replace('/large/','/large/../')}]], [[]],
    [[item,{...item,media:99,title:'Other'}]],
  ]) {
    const {attempts,click} = await pushWorker(items,options);
    assert.equal(attempts.length,1);
    const [notice] = attempts;
    assert.equal(notice.icon,icon);
    assert.equal(notice.image,undefined);
    if (items.length !== 1) assert.equal(await click(notice.data.media),scope+'#/library');
  }
});

test('when showing a poster fails the same reminder is retried with the logo',async()=>{
  const {attempts} = await pushWorker([{...episode,poster}], {rejectImage:true});
  assert.equal(attempts.length,2);
  const [{image,...initial},fallback] = attempts;
  assert.equal(image,poster);
  assert.equal(fallback.icon,icon);
  assert.deepEqual(fallback,initial);
});

test('inbox opt-in verifies the account, skips history, polls once and preserves future episodes', async t => {
  const browser=await browserClient();
  const client=browser.load();
  await connect(client);
  assert.equal(await client.call('enable','42'),'on');
  const {env,devices}=browser.backend;
  const device=devices.get(browser.connection.device);
  const types=['RELATED_MEDIA_ADDITION'];
  const label='Related title added';
  const payload=JSON.stringify({types,label,lang:'en'});
  assert.equal(await client.call('events','41',payload),'failed');
  assert.equal(await client.call('events','42',payload),'failed');
  assert.equal(client.events(),'[]');
  let now=Date.now(), account=41, newest=1;
  const alerts=[];
  env.ANILIST_TOKEN=randomBytes(32).toString('hex');
  t.mock.method(Date,'now',()=>now);
  t.mock.method(globalThis,'fetch',async (url,init)=>{
    if (url===edge) {
      assert.equal(init.body,undefined);
      alerts.push(now);
      return new Response(null,{status:201});
    }
    assert.equal(url,'https://graphql.anilist.co');
    assert.equal(init.headers.Authorization,'Bearer '+env.ANILIST_TOKEN);
    const {query,variables}=JSON.parse(init.body);
    assert.match(query,/resetNotificationCount:false/);
    assert.deepEqual(variables.types,types);
    return Response.json({data:{Viewer:{id:account},Page:{notifications:[{id:newest,createdAt:12345}]}}});
  });
  assert.equal(await client.call('events','42',payload),'failed');
  account=42;
  assert.equal(await client.call('events','42',payload),'on');
  const at=Math.ceil((now+60*minute)/minute)*minute;
  assert.equal(await client.call('sync','42',JSON.stringify({items:[{...episode,at}],lang:'en'})),'on');
  assert.deepEqual(browser.sent.at(-1).body.inbox,{viewer:42,types});
  assert.equal(browser.local.inbox,label);
  assert.equal(JSON.stringify(browser.sent.map(s=>s.body)).includes(env.ANILIST_TOKEN),false);
  assert.equal(JSON.stringify(browser.sent.map(s=>s.body)).includes(label),false);
  now=device.data.get('alarm');
  await device.alarm();
  assert.equal(alerts.length,0);
  newest++;
  now=device.data.get('alarm');
  await device.alarm();
  assert.equal(alerts.length,1);
  now=device.data.get('alarm');
  await device.alarm();
  assert.equal(alerts.length,1);
  const reopened=browser.load();
  await reopened.call('refresh');
  assert.deepEqual(JSON.parse(reopened.events()),types);
  assert.equal(await reopened.call('events','42',JSON.stringify({types:[],lang:'en'})),'on');
  assert.equal(device.data.get('alarm'),at);
  assert.equal(device.data.get('queue').watch,undefined);
  assert.equal(browser.local.inbox,undefined);
  now=at;
  await device.alarm();
  assert.equal(alerts.length,2);
  assert.equal(device.data.has('queue'),false);
});

test('a refresh in the last minute keeps the reminder which is about to be sent',async t=>{
  const browser=await browserClient();
  const client=browser.load();
  await connect(client);
  await client.call('enable','42');
  let now=Math.ceil(Date.now()/minute)*minute;
  t.mock.method(Date,'now',()=>now);
  const at=now+10*minute, later=at+7*86400000;
  const sync=(items,extra)=>client.call('sync','42',JSON.stringify({items,lang:'en',...extra}));
  const soon={...episode,at}, following={...episode,episode:46,at:later};
  const saved=()=>JSON.parse(JSON.stringify(browser.local.items.map(item=>[item.episode,item.at])));
  const alarm=()=>browser.backend.devices.get(browser.connection.device).data.get('alarm');
  await sync([soon]);
  now=at-2*minute;
  await sync([following]);
  assert.deepEqual(saved(),[[46,later]]);
  await sync([soon]);
  now=at-30000;
  await sync([following]);
  assert.deepEqual(saved(),[[45,at],[46,later]]);
  assert.equal(alarm(),at);
  // The same or a rescheduled episode must not be listed twice.
  await sync([soon]);
  assert.deepEqual(saved(),[[45,at]]);
  await sync([{...soon,at:later}]);
  assert.deepEqual(saved(),[[45,later]]);
  await sync([soon]);
  await sync(Array.from({length:64},(_,i)=>({...episode,media:100+i,at:later+i*minute})));
  assert.equal(alarm(),at);
  assert.equal(browser.sent.at(-1).body.times.length,64);
  await sync([soon]);
  await sync([],{off:true});
  assert.deepEqual(saved(),[]);
  assert.equal(alarm(),undefined);
  // An inbox wake-up must not redisplay an overdue, disabled episode.
  await sync([{...soon,poster}]);
  now=at+minute;
  await sync([],{off:true});
  assert.deepEqual(saved(),[]);
  const {attempts:[alert]}=await pushWorker(browser.local.items,{inbox:'New follower'});
  assert.equal(alert.body,'New follower');
  assert.equal(alert.image,undefined);
});

test('episodes are saved when AniList refuses to restart the inbox check',async t=>{
  const browser=await browserClient();
  const client=browser.load();
  await connect(client);
  await client.call('enable','42');
  const {env,devices}=browser.backend;
  const {data}=devices.get(browser.connection.device);
  env.ANILIST_TOKEN=randomBytes(32).toString('hex');
  let blocked=false;
  t.mock.method(globalThis,'fetch',async()=>blocked ? new Response(null,{status:403}) :
    Response.json({data:{Viewer:{id:42},Page:{notifications:[]}}}));
  const types=['FOLLOWING'];
  assert.equal(await client.call('events','42',JSON.stringify({types,label:'Follower',lang:'en'})),'on');
  data.delete('queue');
  blocked=true;
  const at=Math.ceil(Date.now()/minute)*minute+10*minute;
  const payload=JSON.stringify({items:[{...episode,at}],lang:'en'});
  assert.equal(await client.call('sync','42',payload),'failed');
  assert.deepEqual(data.get('queue').times,[at]);
  assert.equal(data.get('alarm'),at);
  assert.deepEqual(JSON.parse(client.events()),types);
  blocked=false;
  assert.equal(await client.call('sync','42',payload),'on');
  assert.deepEqual(data.get('queue').watch.types,types);
  assert.deepEqual(data.get('queue').times,[at]);
});

test('a failed inbox check still delivers episodes and expires without polling forever',async t=>{
  const browser=await browserClient();
  const client=browser.load();
  await connect(client);
  await client.call('enable','42');
  const {env,devices}=browser.backend;
  const device=devices.get(browser.connection.device);
  env.ANILIST_TOKEN=randomBytes(32).toString('hex');
  let now=Date.now(), calls=0, delivered=0;
  t.mock.method(Date,'now',()=>now);
  t.mock.method(globalThis,'fetch',async url=>{
    if (url===edge) {
      delivered++;
      return new Response(null,{status:201});
    }
    if (++calls>1) return new Response(null,{status:429});
    return Response.json({data:{Viewer:{id:42},Page:{notifications:[]}}});
  });
  const at=Math.ceil((now+10*minute)/minute)*minute;
  await client.call('sync','42',JSON.stringify({items:[{...episode,at}],lang:'en'}));
  assert.equal(await client.call('events','42',JSON.stringify({types:['FOLLOWING'],label:'Follower',lang:'en'})),'on');
  now=at;
  await device.alarm();
  assert.equal(delivered,1);
  assert.equal(device.data.get('alarm'),now+minute);
  now=device.data.get('alarm');
  await device.alarm();
  assert.equal(device.data.get('alarm'),now+30*minute);
  const second=now+31*minute;
  await client.call('sync','42',JSON.stringify({items:[{...episode,at:second}],lang:'en'}));
  now=device.data.get('alarm');
  await device.alarm();
  assert.equal(calls,3);
  assert.equal(device.data.get('alarm'),second);
  now=second;
  await device.alarm();
  assert.equal(delivered,2);
  now=device.data.get('queue').watch.expires;
  await device.alarm();
  assert.equal(calls,3);
  assert.equal(device.data.has('queue'),false);
  assert.equal(device.data.has('alarm'),false);
});

test('a failed local commit cannot silently enable remote polling',async t=>{
  const browser=await browserClient();
  const client=browser.load();
  await connect(client);
  await client.call('enable','42');
  const {env,devices}=browser.backend;
  const device=devices.get(browser.connection.device);
  env.ANILIST_TOKEN=randomBytes(32).toString('hex');
  t.mock.method(globalThis,'fetch',async ()=>{
    browser.rejectWrite=true;
    return Response.json({data:{Viewer:{id:42},Page:{notifications:[]}}});
  });
  const payload=JSON.stringify({types:['FOLLOWING'],label:'Follower',lang:'en'});
  assert.equal(await client.call('events','42',payload),'failed');
  assert.equal(device.data.has('queue'),false);
  assert.equal(client.events(),'[]');
  assert.equal(browser.local.inbox,undefined);
});

test('inbox signals show the saved label and open the inbox',async()=>{
  const {attempts:[notice],click}=await pushWorker([],{inbox:'Related title added'});
  assert.equal(notice.body,'Related title added');
  assert.equal(notice.data.inbox,true);
  assert.equal(await click(),scope+'#/profile/notifications');
});

test('inbox schedule rejects secrets, episode polling and unknown events',()=>{
  const data={endpoint:edge,times:[]}, viewer=1;
  for(const item of [{viewer,types:['AIRING']},{viewer,types:['UNKNOWN']},
      {viewer,types:[]},{viewer,types:['FOLLOWING'],token:'unwanted'}]) {
    assert.equal(validSchedule({...data,inbox:item},Date.now()),false);
  }
});
