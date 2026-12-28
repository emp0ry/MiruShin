import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {randomBytes} from 'node:crypto';
import {runInNewContext} from 'node:vm';
import worker from '../../../legacy-web-worker/src/index.mjs';

const client = await readFile(new URL('../../../web/legacy-web-client.js',import.meta.url),'utf8');
const origin='https://my-worker.example.workers.dev';
const key=randomBytes(32).toString('hex');
const env={PAIRING_KEY:key,ALLOWED_HOSTS:'raw.githubusercontent.com'};
const target='https://raw.githubusercontent.com/emp0ry/MiruShin/main/legacy-web-worker/example/demo.json';

function browser(network,Worker,navigator) {
  let record=null, tail=Promise.resolve();
  const locks={request(_,run){
    const pending=tail.then(run);
    tail=pending.catch(()=>{});
    return pending;
  }};
  const channels=new Set();
  class BroadcastChannel {
    constructor(){channels.add(this);}
    postMessage(msg){
      assert.equal(msg,'changed');
      for (const other of channels) if(other!==this) other.onmessage();
    }
  }
  function load() {
    const window={addEventListener(){}};
    runInNewContext(client,{
      window,Worker,navigator:{...navigator,locks},BroadcastChannel,document:{baseURI:"https://mirushin.emp0ry.com/app/"},
      localStorage:{setItem(){throw new Error('QuotaExceededError');}},URL,Date,btoa,crypto,TextEncoder,TextDecoder,AbortController,setTimeout,clearTimeout,fetch:network,
    });
    const ready=window.miruLegacyJs.initialize(async()=>record,async raw=>{
      if(load.rejectWrite) throw new Error('storage');
      record=raw;
    });
    const call=async (op,cmd={})=>JSON.parse(await window.miruLegacyJs.call(op,JSON.stringify(cmd)));
    return {ready,settled:()=>tail,call,readerImage:window.miruLegacyJs.readerImage,cancel:window.miruLegacyJs.cancel,status:()=>window.miruLegacyJs.status()};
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
  for(const invalid of ['https://auth.emp0ry.com',origin+'/path','http://my-worker.example.workers.dev',origin+'?key=bad']) {
    assert.equal((await call('connect',{origin:invalid,key})).error,'endpoint');
  }
  assert.equal(requests.length,0);
  assert.equal((await call('connect',{origin,key:'0'.repeat(64)})).error,'pairing');
  assert.equal(status(),'{}');
  const paired=await call('connect',{origin,key});
  assert.deepEqual(paired.value,{origin,hosts:['raw.githubusercontent.com']});
  const reopened=load();
  await reopened.ready;
  assert.deepEqual(JSON.parse(reopened.status()),paired.value);
  load.rejectWrite=true;
  assert.equal((await call('connect',{origin,key})).error,'storage');
  assert.deepEqual(JSON.parse(status()),paired.value);
  load.rejectWrite=false;
  assert.equal((await load().call('get',{url:target})).value,'ok');
  assert.equal((await call('get',{url:'https://unlisted.example.org'})).error,'host');
  assert.equal(requests.length,5);
  assert.equal(upstream.mock.callCount(),1);
  await call('disconnect');
  const cleared=load();
  await cleared.ready;
  assert.equal(cleared.status(),'{}');
  assert.equal((await call('get',{url:target})).error,'offline');
});
test('unsigned success response never establishes a connection',async()=>{
  const {call,status}=browser(async()=>Response.json({version:1,hosts:['raw.githubusercontent.com']}))();
  assert.equal((await call('connect',{origin,key})).error,'pairing');
  assert.equal(status(),'{}');
});

async function pool(direct,settings=env,navigator) {
  const started=[],running=new Set();
  class Sandbox {
    postMessage(cmd) {
      started.push(cmd.id);
      running.add(this);
      assert.ok(running.size<=6);
      assert.ok(!JSON.stringify(cmd).includes(key));
      this.cmd=cmd;
    }
    finish(){this.onmessage({data:{type:'done',value:this.cmd.id}});}
    terminate(){running.delete(this);}
  }
  const load=browser(async(url,init)=>direct && url!==origin+'/v1/sora'?direct(url,init):worker.fetch(new Request(url,{
    ...init,headers:{...init.headers,Origin:'https://mirushin.emp0ry.com'},
  }),settings),Sandbox,navigator);
  const page=load();
  assert.ok((await page.call('connect',{origin,key})).value);
  const run=(id,action='search')=>page.call('run',{id:String(id),action});
  return {...page,load,started,running,run};
}

for (const device of [
  {userAgent:'iPhone AppleWebKit Mobile', standalone:true},
  {userAgent:'Macintosh', platform:'MacIntel', maxTouchPoints:5},
]) {
  test('iOS limits simultaneous VMs, drains all addons and cancels queued searches '+device.userAgent,async()=>{
    const {run,running,started,cancel}=await pool(undefined,env,device);
    const batch=Array.from({length:9},(_,i)=>run(i));
    for(let i=0;i<batch.length;i+=2) {
      assert.equal(running.size,Math.min(2,batch.length-i));
      for(const w of [...running])w.finish();
      await Promise.all(batch.slice(i,i+2));
    }
    assert.deepEqual((await Promise.all(batch)).map(x=>x.value),Array.from({length:9},(_,i)=>String(i)));
    const searches=[run('a'),run('b'),run('c')];
    const episodes=run('picked','episodes');
    cancel('',true);
    for(const x of await Promise.all(searches))assert.equal(x.error,'cancel');
    assert.equal(started.includes('c'),false);
    assert.equal(running.size,1);
    [...running][0].finish();
    assert.equal((await episodes).value,'picked');
    assert.equal(running.size,0);
  });
}

test('eight searches drain in order without busy errors or leaked workers',async()=>{
  const {run,running,started}=await pool();
  const batch=Array.from({length:8},(_,i)=>run(i));
  assert.equal(started.length,6);
  for(const w of [...running])w.finish();
  await Promise.all(batch.slice(0,6));
  assert.deepEqual(started,['0','1','2','3','4','5','6','7']);
  for(const w of [...running])w.finish();
  assert.deepEqual((await Promise.all(batch)).map(x=>x.value),started);
  assert.equal(running.size,0);
});

test('cancelling queued searches preserves other actions, disconnect drops everything',async()=>{
  const {run,running,started,cancel,call}=await pool();
  const batch=Array.from({length:8},(_,i)=>run(i));
  const stream=run('player','streams');
  cancel('',true);
  for(const item of await Promise.all(batch))assert.equal(item.error,'cancel');
  assert.deepEqual(started,['0','1','2','3','4','5','player']);
  const more=Array.from({length:8},(_,i)=>run(i));
  await call('disconnect');
  for(const item of await Promise.all([stream,...more]))assert.equal(item.error,'cancel');
  assert.equal(running.size,0);
  assert.equal(started.length,12);
});

test('display only a public hostname and never URL parameters from the sandbox',async()=>{
  const {run,running,call}=await pool();
  const search=run('one');
  const url='https://API.example.org/a?private=hidden';
  await [...running][0].onmessage({data:{type:'get',url}});
  assert.deepEqual(await search,{error:'host',host:'api.example.org'});
  for(const url of ['https://user:pass@api.example.org/','https://localhost/','http://api.example.org/','https://192.168.1.2/']){
    assert.deepEqual(await call('get',{url}),{error:'url'});
  }
  const next=run('two');
  await [...running][0].onmessage({data:{type:'error',code:'method'}});
  assert.deepEqual(await next,{error:'method'});
});

test('a second batch waits while all six slots are occupied',async()=>{
  const {run,running,started,cancel}=await pool();
  const first=Array.from({length:6},(_,i)=>run('old-'+i));
  const second=Array.from({length:8},(_,i)=>run('new-'+i));
  assert.equal(started.length,6);
  for(let i=0;i<6;i++)cancel('old-'+i,true);
  for(const result of await Promise.all(first))assert.equal(result.error,'cancel');
  assert.equal(running.size,6);
  for(const worker of [...running])worker.finish();
  await Promise.all(second.slice(0,6));
  for(const worker of [...running])worker.finish();
  assert.deepEqual((await Promise.all(second)).map(x=>x.value),Array.from({length:8},(_,i)=>'new-'+i));
});

test('a full queue is bounded and cancelled jobs never start',async()=>{
  const {run,started,cancel}=await pool();
  const batch=Array.from({length:70},(_,i)=>run(i));
  assert.equal((await run('overflow')).error,'busy');
  cancel();
  for(const result of await Promise.all(batch))assert.equal(result.error,'cancel');
  assert.equal(started.length,6);
});

test('stale host list refreshes once for concurrent searches and POST is owner-approved',async t=>{
  const destination='https://api.example.org/search';
  const settings={...env};
  const network=t.mock.method(globalThis,'fetch',async(url,init)=>{
    assert.equal(url,destination);assert.equal(init.method,'POST');
    assert.equal(init.body,'name=Test');return new Response('ok');
  });
  let pings=0;
  class Sandbox {
    postMessage(data){
      if(data.status) this.onmessage({data:{type:'done',value:data.body}});
      else this.onmessage({data:{type:'get',url:destination,method:'POST',body:'name=Test'}});
    }
    terminate(){}
  }
  const {call}=browser(async(url,init)=>{
    if(JSON.parse(init.body).action==='ping')pings++;
    return worker.fetch(new Request(url,{...init,headers:{...init.headers,Origin:'https://mirushin.emp0ry.com'}}),settings);
  },Sandbox)();
  await call('connect',{origin,key});
  settings.ALLOWED_HOSTS+=',api.example.org';
  const run=()=>call('run',{action:'search'});
  assert.equal((await run()).error,'post');
  settings.POST_RULES={[destination]:'name'};
  assert.deepEqual(await Promise.all([run(),run()]),[{value:'ok'},{value:'ok'}]);
  assert.equal(network.mock.callCount(),2);
  assert.equal(pings,2);
});

test('stream deadline includes time spent waiting for a VM',async t=>{
  t.mock.timers.enable({apis:['setTimeout','Date'],now:Date.now()});
  const {run,running,started,cancel}=await pool();
  const batch=Array.from({length:6},(_,i)=>run(i));
  const stream=run('episode','streams');
  t.mock.timers.tick(20000);
  [...running][0].finish();
  await batch[0];
  assert.equal(started.at(-1),'episode');
  t.mock.timers.tick(10000);
  assert.equal((await stream).error,'timeout');
  await Promise.all(batch);
  assert.equal(running.size,0);

  const backlog=Array.from({length:12},(_,i)=>run(i));
  const expired=run('expired','streams');
  t.mock.timers.tick(30000);
  assert.equal((await expired).error,'timeout');
  cancel('',true);
  await Promise.all(backlog);
  assert.ok(!started.includes('expired'));
  assert.equal(running.size,0);
});

test('preserves a 520 on empty or failed module results and clears it on recovery',async t=>{
  t.mock.method(globalThis,'fetch',async url=>url===target?
    new Response('unavailable',{status:520}):new Response('ok'));
  const {run,running}=await pool();
  for(const [action,reply] of [
    ['search',{type:'done',value:'[]'}],
    ['episodes',{type:'error',code:'module'}],
    ['streams',{type:'done',value:'{"streams":[]}'}],
  ]){
    const result=run(action,action);
    const [sandbox]=running;
    await sandbox.onmessage({data:{type:'get',url:target}});
    await sandbox.onmessage({data:reply});
    assert.deepEqual(await result,{error:'upstream520'});
  }
  const result=run('recovered');
  const [sandbox]=running;
  await sandbox.onmessage({data:{type:'get',url:target}});
  await sandbox.onmessage({data:{type:'get',url:target+'?fallback=1'}});
  await sandbox.onmessage({data:{type:'done',value:'recovered'}});
  assert.deepEqual(await result,{value:'recovered'});
});

test('upstream 403 is distinct from Worker policy, without replay or response data',async t=>{
  const upstream=t.mock.method(globalThis,'fetch',async()=>new Response('private denial',{status:403}));
  const {run,running,call}=await pool();
  const result=run('video','streams');
  await [...running][0].onmessage({data:{type:'get',url:target}});
  await [...running][0].onmessage({data:{type:'done',value:'{"streams":[]}'}});
  assert.deepEqual(await result,{error:'upstream403',directHost:'raw.githubusercontent.com'});
  assert.equal(running.size,0);
  assert.equal((await call('get',{url:'https://unlisted.example.org/movie'})).error,'host');
  assert.equal(upstream.mock.callCount(),1);
});

test('direct playback needs consent and a Worker denial for this host and module',async t=>{
  t.mock.method(globalThis,'fetch',async()=>new Response('denied',{status:403}));
  const host=new URL(target).hostname;
  const media='https://video.example.org/episode.mp4';
  const direct=t.mock.fn(async(url,init)=>{
    assert.equal(url,target);
    assert.equal(init.method,'GET');
    assert.equal(init.mode,'cors');
    assert.equal(init.credentials,'omit');
    assert.equal(init.redirect,'error');
    assert.equal(init.referrerPolicy,'no-referrer');
    assert.equal(init.headers,undefined);
    assert.equal(init.body,undefined);
    const res=Response.json({sources:{high:media}});
    return Object.defineProperty(res,'type',{value:'cors'});
  });
  const {call,run,running,cancel}=await pool(direct);
  const grant=id=>call('allowDirect',{id,host});
  assert.equal((await grant('addon')).error,'cancel');
  async function start(id,action='streams',url=target) {
    const result=run(id,action);
    const vm=[...running][0];
    await vm.onmessage({data:{type:'get',url,method:'GET'}});
    if (vm.cmd.status===403) await vm.onmessage({data:{type:'done',value:[]}});
    return {result,vm};
  }
  assert.deepEqual(await (await start('addon','search')).result,{error:'upstream403'});
  assert.deepEqual(await (await start('addon','streams',target+'?x=1')).result,{error:'upstream403'});
  assert.equal((await grant('addon')).error,'cancel');
  assert.deepEqual(await (await start('addon')).result,{error:'upstream403',directHost:host});
  assert.equal((await grant('other')).error,'cancel');
  assert.equal((await call('allowDirect',{id:'addon',host:'another.example.org'})).error,'cancel');
  assert.equal((await grant('addon')).value,true);
  assert.equal((await (await start('other')).result).error,'upstream403');
  assert.equal(direct.mock.callCount(),0);
  const {vm,result}=await start('addon');
  assert.equal(JSON.parse(vm.cmd.body).sources.high,media);
  await vm.onmessage({data:{type:'get',url:target,method:'POST',body:'test=ignored'}});
  assert.equal(vm.cmd.status,403);
  await vm.onmessage({data:{type:'done',value:'video'}});
  assert.deepEqual(await result,{value:'video',media:[media]});
  cancel('addon',false);
  assert.equal((await (await start('addon')).result).error,'upstream403');
  assert.equal(direct.mock.callCount(),1);
});

async function playbackTabs(t) {
  const host=new URL(target).hostname;
  t.mock.method(globalThis,'fetch',async()=>new Response('denied',{status:403}));
  const direct=t.mock.fn(async()=>Object.defineProperty(Response.json({}), 'type',{value:'cors'}));
  const settings={...env,ALLOWED_HOSTS:host+',other.example.org'};
  const page=await pool(direct,settings);
  const grant={id:'one',host,remember:true};
  async function attempt(client,{url=target,...cmd}={}) {
    await client.ready;
    await client.settled();
    const result=client.call('run',{id:'one',script:'v1',action:'streams',...cmd});
    const vm=[...page.running][0];
    await vm.onmessage({data:{type:'get',url,method:'GET'}});
    await vm.onmessage({data:{type:'done',value:vm.cmd.status===403?[]:'ok'}});
    return result;
  }
  return {page,tab:page.load(),host,grant,attempt,direct,settings};
}

test('direct access is tab-only unless the user confirms always for an offered host',async t=>{
  const {page,tab,host,grant,attempt,direct}=await playbackTabs(t);
  assert.equal((await page.call('allowDirect',grant)).error,'cancel');
  assert.equal((await attempt(page)).directHost,host);
  assert.equal((await page.call('allowDirect',{...grant,remember:false})).value,true);
  assert.equal((await attempt(page)).value,'ok');
  assert.equal((await attempt(tab)).directHost,host);
  assert.equal((await attempt(page.load())).directHost,host);
  assert.equal(JSON.parse(page.status()).direct,undefined);
  assert.equal(direct.mock.callCount(),1);
});

test('always applies in existing and new tabs only to the agreed module and host',async t=>{
  const {page,tab,host,grant,attempt,direct}=await playbackTabs(t);
  assert.equal((await attempt(page)).directHost,host);
  assert.equal((await page.call('allowDirect',grant)).value,true);
  await tab.settled();
  assert.deepEqual(JSON.parse(tab.status()).direct,[{id:'one',host}]);
  page.cancel('',false);
  assert.equal((await attempt(tab)).value,'ok');
  assert.equal((await attempt(page.load())).value,'ok');
  assert.equal((await attempt(tab,{id:'two'})).directHost,host);
  assert.equal((await attempt(tab,{script:'v2'})).directHost,host);
  assert.equal((await attempt(tab,{url:'https://other.example.org/video'})).directHost,'other.example.org');
  assert.equal((await attempt(tab,{url:target+'?private=1'})).error,'upstream403');
  assert.equal((await attempt(tab,{action:'search'})).error,'upstream403');
  assert.equal((await tab.call('revokeDirect',{id:'one',host})).value,true);
  assert.equal((await attempt(page)).directHost,host);
  assert.equal((await attempt(page.load())).directHost,host);
  assert.equal(direct.mock.callCount(),2);
});

test('testing the Worker keeps a grant, disabling the addon, unlisting the host or disconnecting clears it',async t=>{
  const {page,tab,host,grant,attempt,settings}=await playbackTabs(t);
  async function approve(){
    assert.equal((await attempt(page)).directHost,host);
    assert.equal((await page.call('allowDirect',grant)).value,true);
  }
  await approve();
  await page.call('connect',{origin,key:''});
  assert.equal((await attempt(tab)).value,'ok');
  page.cancel(grant.id,false);
  await approve();
  settings.ALLOWED_HOSTS='other.example.org';
  await page.call('connect',{origin,key:''});
  settings.ALLOWED_HOSTS=host;
  await page.call('connect',{origin,key:''});
  await approve();
  await page.call('disconnect');
  await page.call('connect',{origin,key});
  assert.equal((await attempt(tab)).directHost,host);
});

test('direct stream lookup rejects opaque, HTML and oversized browser responses',async t=>{
  t.mock.method(globalThis,'fetch',async()=>new Response('denied',{status:403}));
  for(const [type,body,error] of [['opaque',Response.json({}),'direct'],['cors',new Response('html'),'direct'],
    ['cors',Response.json('x'.repeat(2097152)),'limit']]){
    const {run,call,running}=await pool(async()=>Object.defineProperty(body,'type',{value:type}));
    async function lookup(){
      const outcome=run('video','streams');
      const active=[...running][0];
      await active.onmessage({data:{type:'get',url:target}});
      if (active.cmd.status===403) await active.onmessage({data:{type:'done',value:[]}});
      return outcome;
    }
    const first=await lookup();
    assert.equal((await call('allowDirect',{id:'video',host:first.directHost})).value,true);
    assert.deepEqual(await lookup(),{error});
  }
});

test('only signed response matches can relax native media hints, scoped to one playback',async t=>{
  const url='https://api.example.org/lookup';
  const settings={...env,ALLOWED_HOSTS:'api.example.org',POST_RULES:{[url]:'signedPlayer'}};
  const sig='a'.repeat(64)+':1800000000';
  const form=new URLSearchParams({d:'api.example.org',d_sign:sig,pd:'api.example.org',pd_sign:sig,
    ref:'',ref_sign:sig,bad_user:'false',cdn_is_working:'true',type:'seria',
    hash:'b'.repeat(32),id:'789',info:'{}'}).toString();
  const media='https://video.example.org/a.m3u8';
  const signed='https://video.example.org/b.m3u8?token=a%2Fb';
  const relative='https://video.example.org/c.m3u8?key=value';
  const value=JSON.stringify({streams:[
    {url720:media,url480:signed,url360:relative},
    {url720:signed.split('?')[0],url480:signed+'x',url360:'https://video.example.org/script.js?text=.m3u8'},
  ]});
  const network=t.mock.method(globalThis,'fetch',async()=>Response.json({
    links:{
      720:[{src:'iPZ0kPU6Tg92iEZtjg5tmONbkOftTu9gHg9pTu0hlBo='}],
      480:[{src:'iPZ0kPU6Tg92iEZtjg5tmONbkOftTu9gHg9qTu0hlBo/lO9zHE49GACgZuQ='}],
      360:[{src:'Tg92iEZtjg5tmONbkOftTu9gHg9rTu0hlBo/i2D5XFHpjPDt'}],
      240:[{src:'iPZ0kPU6Tg92iEZtjg5tmONbkOftTu9gHg9hG3RxkPYcivU/lOD4lL0cjBV1WI=='}],
    },player:true,
  }));
  const {run,running}=await pool(null,settings);
  const result=run('one','streams');
  const vm=[...running][0];
  for(let i=0;i<12;i++){
    await vm.onmessage({data:{type:'get',url:url+'/'+i,method:'GET'}});
    await vm.onmessage({data:{type:'get',url,method:'POST',body:form}});
    assert.equal(vm.cmd.status,200);
  }
  for(const path of [url,url+'/other']){
    await vm.onmessage({data:{type:'get',url:path,method:'POST',body:form}});
    assert.equal(vm.cmd.status,429);
  }
  assert.equal(network.mock.callCount(),24);
  await vm.onmessage({data:{type:'done',value}});
  assert.deepEqual(await result,{value,media:[media,signed,relative]});
  const next=run('one','streams');
  const second=[...running][0];
  await second.onmessage({data:{type:'get',url,method:'GET'}});
  await second.onmessage({data:{type:'done',value}});
  assert.deepEqual(await next,{value});
});

test('a denied optional POST preserves prior HTTPS playlist choices',async t=>{
  const media='https://video.example.org/episode.mp4';
  const network=t.mock.method(globalThis,'fetch',async()=>Response.json({qualities:{high:media}}));
  const {run,running}=await pool();
  const result=run('one','streams');
  const vm=[...running][0];
  await vm.onmessage({data:{type:'get',url:target,method:'GET'}});
  await vm.onmessage({data:{type:'get',url:target,method:'POST',body:'foo=1'}});
  assert.equal(vm.cmd.status,403);
  await vm.onmessage({data:{type:'done',value:'ok'}});
  assert.deepEqual(await result,{value:'ok',media:[media]});
  assert.equal(network.mock.callCount(),1);
});

test('unavailable voices never force a direct connection if another source works',async t=>{
  t.mock.method(globalThis,'fetch',async()=>new Response('no',{status:403}));
  const {call,run,running,status}=await pool();
  const result=run('episode','streams');
  const vm=[...running][0];
  for (const url of [target,'https://unlisted.example.org/path?private=hidden']) {
    await vm.onmessage({data:{type:'get',url,method:'GET'}});
    assert.equal(vm.cmd.status,403);
  }
  const value={streams:[{streamUrl:'https://video.example.org/one.mp4'}]};
  await vm.onmessage({data:{type:'done',value}});
  assert.deepEqual(await result,{value});
  assert.deepEqual(JSON.parse(status()).missing,['unlisted.example.org']);
  assert.equal((await call('allowDirect',{id:'episode',host:new URL(target).hostname})).error,'cancel');
});

test('episode document links are scoped to their module and discarded on cancellation',async t=>{
  const url='https://video.example.org/one.m3u8?quality=hd';
  t.mock.method(globalThis,'fetch',async()=>Response.json({episodes:[{hls:url}]}));
  const {run,running,cancel}=await pool();
  const list=run('one','episodes');
  const vm=[...running][0];
  await vm.onmessage({data:{type:'get',url:target,method:'GET'}});
  await vm.onmessage({data:{type:'done',value:[]}});
  await list;
  async function check(id) {
    const result=run(id,'streams');
    const value={streams:[{url720:url,url480:url+'x'}]};
    await [...running][0].onmessage({data:{type:'done',value}});
    return (await result).media;
  }
  assert.equal(await check('other'),undefined);
  assert.deepEqual(await check('one'),[url]);
  cancel('one');
  assert.equal(await check('one'),undefined);
});

test('use only unambiguous original query fields and labelled document paths',async t=>{
  const url='https://video.example.org/one.m3u8?quality=hd';
  const original=url+'&extra=1', other=url.replace('one','two');
  t.mock.method(globalThis,'fetch',async()=>Response.json([
    {file:'[720p]/episode one.m3u8,[360p]http://insecure.example.org/no.mp4'},
    {hls:original}, {hls:other+'&extra=a'}, {hls:other+'&extra=b'},
  ]));
  const {run,running,cancel}=await pool();
  t.after(()=>cancel());
  const list=run('one','episodes');
  const vm=[...running][0];
  await vm.onmessage({data:{type:'get',url:target,method:'GET'}});
  await vm.onmessage({data:{type:'done',value:[]}});
  await list;
  const result=run('one','streams');
  const file=new URL('/episode%20one.m3u8',target).href;
  const entries={url720:url,url480:other,url360:url+'x',streamUrl:file};
  await [...running][0].onmessage({data:{type:'done',value:JSON.stringify({streams:[entries]})}});
  const resolved=await result;
  assert.deepEqual(JSON.parse(resolved.value).streams,[{...entries,url720:original}]);
  assert.deepEqual(resolved.media,[file,original]);
});

test('testing the same connection keeps only outstanding hostnames',async()=>{
  const settings={...env};
  const {call,status}=await pool(null,settings);
  for (const host of ['one.example.org','two.example.org']) {
    assert.equal((await call('get',{url:'https://'+host+'/item?hidden=1'})).error,'host');
  }
  settings.ALLOWED_HOSTS+=',one.example.org';
  const result=await call('connect',{origin});
  assert.deepEqual(result.value.missing,['two.example.org']);
  assert.deepEqual(JSON.parse(status()).missing,['two.example.org']);
  await call('disconnect',{});
  assert.deepEqual(JSON.parse(status()),{});
});

test('only a matching legacy MP4 from the paired playlist can upgrade to HTTPS',async t=>{
  const hd='http://video.example.org/hd/one.mp4?size=720&v=1';
  const sd='http://video.example.org/one.mp4';
  const invalid=[
    'http://127.0.0.1/a.mp4','http://private.local/a.mp4',
    'http://user@video.example.org/a.mp4','http://video.example.org:8080/a.mp4',
    'http://video.example.org/a.m3u8','http://video.example.org/a.mp4#frag',
  ];
  const network=t.mock.method(globalThis,'fetch',async()=>Response.json([
    ...Array.from({length:1200},(_,i)=>({
      hd:`http://video.example.org/hd/${i}.mp4`,std:`http://video.example.org/${i}.mp4`,
    })),
    {hd,std:sd},...invalid.map(hd=>({hd})),
  ]));
  const {run,running,cancel}=await pool(null,{...env,POST_RULES:JSON.stringify({[target]:'playlist'})});
  t.after(()=>cancel());
  const list=run('one','episodes');
  const vm=[...running][0];
  await vm.onmessage({data:{type:'get',url:target,method:'POST',body:'id=123'}});
  await vm.onmessage({data:{type:'done',value:[{href:'opaque'}]}});
  await list;
  const other=[...invalid,hd.split('&')[0],hd+'&extra=1',sd+'?other'];
  const entries=[{streamUrl:hd,url720:hd,url480:sd},...other.map(url=>({url}))];
  async function play(id) {
    const result=run(id,'streams');
    await [...running][0].onmessage({data:{type:'done',value:JSON.stringify({streams:entries})}});
    return result;
  }
  const resolved=await play('one');
  const high=hd.replace('http:','https:'),low=sd.replace('http:','https:');
  assert.deepEqual(JSON.parse(resolved.value).streams,[
    {streamUrl:high,url720:high,url480:low},...entries.slice(1),
  ]);
  assert.deepEqual(resolved.media,[high,low]);
  assert.equal((await play('other')).media,undefined);
  cancel('one');
  assert.equal((await play('one')).media,undefined);
  assert.equal(network.mock.callCount(),1);
});

test('a rendered title is reused only by its own module and form on the paired host', async t=>{
  const title=new URL('/titles/public.html',target).href;
  const url=new URL('/lookup/',target).href;
  const host=new URL(title).hostname;
  const settings={...env,POST_RULES:JSON.stringify({[url]:'series'}),
    BROWSER_RULES:JSON.stringify({[host]:{titlePrefixes:['/titles/'],formPath:'/lookup/',readySelector:'#player'}})};
  const actions=[];
  settings.BROWSER={quickAction:async (action,options)=>{
    actions.push(options.url);
    const body=options.addScriptTag?'<pre id="miru-series-result">%7B%22success%22%3Atrue%7D</pre>':'title';
    return Response.json({success:true,result:body});
  }};
  const network=t.mock.method(globalThis,'fetch',async()=>new Response('',{status:520}));
  const {run,running,cancel}=await pool(null,settings);
  t.after(()=>cancel());
  const get={type:'get',url:title,method:'GET'};
  const post={type:'get',url,method:'POST',body:'id=1&translator_id=1&action=get_movie'};
  const list=run('one','episodes');
  const tab=[...running][0];
  await tab.onmessage({data:get});
  await tab.onmessage({data:{type:'done',value:['ok']}});
  await list;
  const result=run('one','streams');
  const player=[...running][0];
  await player.onmessage({data:get});
  assert.equal(player.cmd.body,'title');
  assert.equal(network.mock.callCount(),1);
  await player.onmessage({data:post});
  assert.equal(player.cmd.body,'{"success":true}');
  await player.onmessage({data:post});
  assert.equal(player.cmd.status,429);
  await player.onmessage({data:{type:'done',value:['video']}});
  await result;
  assert.deepEqual(actions,[title,title]);
  assert.equal(network.mock.callCount(),2);
  const other=run('other','streams');
  const next=[...running][0];
  await next.onmessage({data:post});
  assert.equal(next.cmd.status,520);
  await next.onmessage({data:get});
  await next.onmessage({data:{type:'done',value:['ok']}});
  await other;
  assert.equal(network.mock.callCount(),4);
  assert.deepEqual(actions,[title,title,title]);
});

test('paired reader returns only the signed Worker image bytes',async t=>{
  const url='https://raw.githubusercontent.com/pages/a.jpg';
  const config={...env,READER_RULES:JSON.stringify({images:{'raw.githubusercontent.com':{path:'/pages/'}}})};
  const upstream=t.mock.method(globalThis,'fetch',async address=>{
    assert.equal(address,url);
    return new Response(new Uint8Array([7,5,9]),{headers:{'content-type':'image/jpeg'}});
  });
  const {call,readerImage}=browser(async(address,init)=>{
    assert.equal(address,origin+'/v1/sora');
    assert.equal(init.credentials,'omit');
    assert.ok(!init.body.includes(key));
    return worker.fetch(new Request(address,{...init,headers:{...init.headers,Origin:'https://mirushin.emp0ry.com'}}),config);
  })();
  await call('connect',{origin,key});
  const ac=new AbortController();
  const image=await readerImage(url,ac.signal);
  assert.equal(image.mime,'image/jpeg');
  assert.deepEqual([...image.bytes],[7,5,9]);
  await assert.rejects(readerImage('https://raw.githubusercontent.com/other',ac.signal));
  await call('disconnect');
  await assert.rejects(readerImage(url,ac.signal));
  assert.equal(upstream.mock.callCount(),1);
});

test('returning to an episode list uses just its own verified links', async t=>{
  const a='https://video.example.org/one.m3u8', b='https://video.example.org/two.m3u8';
  let doc;
  t.mock.method(globalThis,'fetch',async()=>Response.json(doc));
  const {call,running,cancel}=await pool();
  t.after(()=>cancel());
  async function list(title,href,url) {
    doc={episodes:[{hls_720:url}]};
    const task=call('run',{id:'addon',script:'v1',action:'episodes',args:[title]});
    const vm=[...running][0];
    await vm.onmessage({data:{type:'get',url:target}});
    await vm.onmessage({data:{type:'done',value:JSON.stringify([{href}])}});
    await task;
  }
  async function play(href,script='v1'){
    const task=call('run',{id:'addon',script,action:'streams',args:[href]});
    await [...running][0].onmessage({data:{type:'done',value:{streams:[{url720:a,url480:b}]}}});
    return (await task).media;
  }
  await list('title A','episode A',a);
  await list('title B','episode B',b);
  assert.deepEqual(await play('episode A'),[a]);
  assert.deepEqual(await play('episode B'),[b]);
  assert.equal(await play('episode A','v2'),undefined);
  await list('title A','new episode A',b);
  assert.equal(await play('episode A'),undefined);
  cancel('addon');
  assert.equal(await play('new episode A'),undefined);
  assert.equal(await play('episode B'),undefined);
});

test('the exact HLS response survives optional playlist flags without changing signed fields',async t=>{
  const path='https://video.example.org/episode.m3u8';
  const original=path+'?isWithVideoAds=true&token=a%2Fb&ads=1&quality=720';
  const simple=path.replace('episode','simple');
  const ambiguous=path.replace('episode','duplicate');
  const doc={episodes:[
    {hls_720:original,hls_480:simple+'?isWithVideoAds=true'},
    {hls_720:ambiguous+'?ads=1',hls_480:ambiguous+'?ads=2'},
  ]};
  t.mock.method(globalThis,'fetch',async()=>Response.json(doc));
  const {run,running,cancel}=await pool();
  t.after(()=>cancel());
  const list=run('one','episodes');
  const vm=[...running][0];
  await vm.onmessage({data:{type:'get',url:target}});
  await vm.onmessage({data:{type:'done',value:[]}});
  await list;
  const result=run('one','streams');
  const entries={url720:path+'?token=a%2Fb&quality=720',url480:simple,url360:ambiguous,
    url240:path+'?token=other&quality=720',url144:path};
  await [...running][0].onmessage({data:{type:'done',value:JSON.stringify({streams:[entries]})}});
  const resolved=await result;
  assert.deepEqual(resolved.media,[original,doc.episodes[0].hls_480]);
  assert.deepEqual(JSON.parse(resolved.value).streams,[{...entries,url720:original,url480:doc.episodes[0].hls_480}]);
});

test('media fields are trimmed the same way as module and Dart stream URLs',async t=>{
  const url='https://video.example.org/one.mp4';
  t.mock.method(globalThis,'fetch',async()=>Response.json({sources:{mpegHighUrl:' '+url+' '}}));
  const {run,running}=await pool();
  const result=run('one','streams');
  const vm=[...running][0];
  await vm.onmessage({data:{type:'get',url:target}});
  await vm.onmessage({data:{type:'done',value:{streamUrl:url}}});
  assert.deepEqual((await result).media,[url]);
});

test('only explicit playlist fields can confirm extensionless HTTPS media',async t=>{
  const hd='https://video.example.org/clip?id=1';
  const image=hd+'2',local='https://127.0.0.1/clip';
  t.mock.method(globalThis,'fetch',async()=>Response.json([{hd,preview:image,std:local}]));
  const {run,running,cancel}=await pool();
  t.after(()=>cancel());
  const list=run('one','episodes');
  const vm=[...running][0];
  await vm.onmessage({data:{type:'get',url:target}});
  await vm.onmessage({data:{type:'done',value:[]}});
  await list;
  const result=run('one','streams');
  const value={streams:[{url720:hd,url480:image,url360:local,url240:hd+'x'}]};
  await [...running][0].onmessage({data:{type:'done',value}});
  assert.deepEqual((await result).media,[hd]);
});

// The real Worker, client and VM together. Only the browser is simulated.
async function chain(t,upstream,workerReply=request=>worker.fetch(request,env)) {
  t.mock.method(globalThis,'fetch',upstream);
  const {newQuickJSWASMModuleFromVariant}=await import('quickjs-emscripten-core');
  const {default:variant}=await import('@jitl/quickjs-wasmfile-release-sync');
  const {run}=await import('../vm.mjs');
  const wasm=await newQuickJSWASMModuleFromVariant(variant);
  const moved=[];
  class Sandbox {
    postMessage(data,transfer=[]) {
      moved.push(...transfer.map(buffer=>buffer.byteLength));
      const message=structuredClone(data,{transfer});
      if (this.reply) return this.reply(message);
      run(wasm,message,(url,method,body)=>new Promise(resolve=>{
        this.reply=resolve;
        this.onmessage({data:{type:'get',url,method,body}});
      })).then(value=>this.onmessage({data:{type:'done',value}}),
        error=>this.onmessage({data:{type:'error',code:error.message}}));
    }
    terminate(){}
  }
  const page=browser(async(url,init)=>workerReply(new Request(url,{
    ...init,headers:{...init.headers,Origin:'https://mirushin.emp0ry.com'}})),Sandbox)();
  assert.ok((await page.call('connect',{origin,key})).value);
  return {...page,moved};
}
const longList=JSON.stringify({episodes:Array.from({length:1200},(_,i)=>({ordinal:i+1,name:'Серия '+(i+1),
  description:'Описание '.repeat(200),hls_720:`https://video.example.org/${i+1}.m3u8?sig=${i}`}))});

test('stream documents keep their original bytes and exact media provenance',async t=>{
  const media='https://cdn.example.org/public.m3u8';
  const raw=Buffer.from('\ufeff'+JSON.stringify({sources:{hd:media}}));
  const {call,moved}=await chain(t,async()=>new Response(raw,{headers:{'Content-Type':'application/json'}}));
  const result=await call('run',{id:'one',action:'streams',args:[target],base:'',search:'',
    script:`async function extractStreamUrl(url){
      const doc=await fetchv2(url,{},'GET',null,{responseType:'bytes'});
      const json=await (await fetchv2(url)).json();
      return {bytes:[...(await doc.bytes()).slice(0,3)],streams:[{streamUrl:json.sources.hd}]};
    }`});
  assert.deepEqual(result.value,{bytes:[239,187,191],streams:[{streamUrl:media}]});
  assert.deepEqual(result.media,[media]);
  assert.deepEqual(moved,[raw.length]);
});

test('the episode list of a very long series goes through Worker, client and VM',async t=>{
  const {call,moved,cancel}=await chain(t,async()=>new Response(longList,{headers:{'Content-Type':'application/json'}}));
  const listed=await call('run',{id:'one',action:'episodes',args:[target],base:'',search:'',script:
    'async function extractEpisodes(url){const d=await (await fetchv2(url)).json();'+
    'return JSON.stringify(d.episodes.map(e=>({number:e.ordinal,href:e.hls_720})))}'
    +'\nfunction extractStreamUrl(href){return JSON.stringify({streams:[{url720:href}]})}'});
  const episodes=JSON.parse(listed.value);
  assert.equal(episodes.length,1200);
  assert.deepEqual(moved,[Buffer.byteLength(longList)]);
  cancel('');
});
test('an older module gets a long page directly in the VM',async t=>{
  const page='<li><a href="/watch/1">Серия</a></li>'.repeat(80000);
  const {call,moved}=await chain(t,async()=>new Response(page,{headers:{'Content-Type':'text/html'}}));
  const listed=await call('run',{id:'one',action:'episodes',args:[target],document:target,base:'',search:'',
    script:'function extractEpisodes(html){return html.match(/href="[^"]+"/g).length}'});
  assert.equal(listed.value,80000);
  assert.deepEqual(moved,[Buffer.byteLength(page)]);
  assert.equal((await call('run',{id:'one',action:'episodes',args:['x'],document:'https://unlisted.example.org/',base:'',search:'',
    script:''})).error,'host');
});
test('an outdated Worker asks for an update, a current one reports the real limit',async t=>{
  const script='async function extractEpisodes(url){return (await fetchv2(url)).json()}';
  const cmd={id:'one',action:'episodes',args:[target],base:'',search:'',script};
  let max;
  const {call}=await chain(t,undefined,async request=>{
    const copy=request.clone();
    if ((await copy.json()).action==='ping') return worker.fetch(request,env);
    return Response.json({error:'limit',max},{status:413});
  });
  assert.equal((await call('run',cmd)).error,'updateLimit');
  max=8388608;
  assert.equal((await call('run',cmd)).error,'limit');
});
test('documents of one operation are bounded together',async t=>{
  const {call}=await chain(t,async()=>new Response('x'.repeat(6*1024*1024),{headers:{'Content-Type':'text/plain'}}));
  assert.equal((await call('run',{id:'one',action:'chapters',args:[target],base:'',search:'',script:
    'async function extractChapters(url){for(let i=0;i<3;i++)await fetchv2(url+"?"+i);return []}'})).error,'limit');
});
