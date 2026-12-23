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

test('public POST requires an exact route, expected fields and an allowed host',async t=>{
  const url='https://api.example.org/index.php?do=search';
  const rules={[url]:'search'};
  const send=(endpoint,body,config=rules)=>worker.fetch(make({action:'post',url:endpoint,body},
    {Authorization:'Bearer example',Cookie:'abc=example'}),{...env,POST_RULES:JSON.stringify(config)});
  const network=t.mock.method(globalThis,'fetch',async(target,init)=>{
    assert.equal(target,url);
    assert.equal(init.method,'POST');
    assert.equal(init.redirect,'manual');
    assert.deepEqual(Object.keys(init.headers).sort(),['Accept','Content-Type']);
    assert.match(init.headers['Content-Type'],/^application\/x-www-form-urlencoded/);
    assert.equal(new URLSearchParams(init.body).get('story'),'Тест 1');
    return new Response('ok');
  });
  const body='do=search&subaction=search&story='+encodeURIComponent('Тест 1');
  assert.equal((await send(url,body)).status,200);
  for(const args of [[url,body,{}],[url+'/other',body],[url,body+'&extra=x'],[url,body+'&story=x'],
      [url,body.replace('do=search','do=edit')],[url,{}],[url,'x'.repeat(4097)],
      ['https://other.example.org/',body,{'https://other.example.org/':'search'}]]){
    assert.equal((await send(...args)).status,403);
  }
  assert.equal(network.mock.callCount(),1);
});
test('POST catalog query is pinned by its document hash and variables',async t=>{
  const {createHash}=await import('node:crypto');
  const url='https://api.example.org/graphql';
  const query='query search($query: String!) { search(query:$query){ name } }';
  const hash=createHash('sha256').update(query).digest('hex');
  const config={...env,POST_RULES:{[url]:{search:hash}}};
  const post=changes=>worker.fetch(make({action:'post',url,body:JSON.stringify({
    operationName:'search',query,variables:{query:'Demo',type:'RELEASE'},...changes})}),config);
  const network=t.mock.method(globalThis,'fetch',async(_,init)=>{
    assert.equal(init.headers['Content-Type'],'application/json');
    return Response.json({data:{}});
  });
  assert.equal((await post({})).status,200);
  for(const change of [{query:query+' ' + 'query other { name }'},{variables:{other:'A'}},
    {query:'mutation change { edit }'},{operationName:'other'},{extensions:{}}]) {
    assert.equal((await post(change)).status,403);
  }
  assert.equal(network.mock.callCount(),1);
});
test('lookup forms require the exact catalog action',async()=>{
  const {catalogPost}=await import('../src/catalog-post.mjs');
  const url='https://api.example.org/data';
  for(const [rule,valid,invalid] of [
    ['name','name=Test','name='],['playlist','id=345','id=xyz'],
    ['series','id=1&translator_id=2&action=get_episodes','id=1&translator_id=2&action=delete'],
    ['series','id=1&translator_id=2&action=get_stream&episode=1&season=1','id=1&translator_id=2&action=get_stream'],
  ]) {
    assert.ok(await catalogPost({[url]:rule},url,valid));
    assert.equal(await catalogPost({[url]:rule},url,invalid),undefined);
  }
});

test('signed player forms are opt-in, origin-bound and have no extensible fields',async t=>{
  const url='https://api.example.org/lookup';
  const sig='a'.repeat(64)+':1800000000';
  const data={d:'api.example.org',d_sign:sig,pd:'api.example.org',pd_sign:sig,
    ref:'',ref_sign:sig,bad_user:'false',cdn_is_working:'true',type:'seria',
    hash:'b'.repeat(32),id:'789',info:'{}'};
  const send=(changes={},dest=url,rule='signedPlayer',extra='')=>worker.fetch(
    make({action:'post',url:dest,body:new URLSearchParams({...data,...changes}).toString()+extra}),
    {...env,POST_RULES:{[url]:rule}});
  const network=t.mock.method(globalThis,'fetch',async(target,init)=>{
    assert.equal(target,url);
    assert.equal(init.method,'POST');
    assert.equal(init.redirect,'manual');
    assert.deepEqual(Object.keys(init.headers).sort(),['Accept','Content-Type']);
    assert.deepEqual(Object.fromEntries(new URLSearchParams(init.body)),data);
    return Response.json({links:{}});
  });
  for(const changes of [{d:'other.example.org'},{pd:'localhost'},{ref:'https://example.org'},
    {ref_sign:'junk'},{info:'{"x":1}'},{id:'1&x=1'},{type:'write'},{hash:'x'},
    {action:'get'},{bad_user:'true'},{cdn_is_working:'0'}]){
    assert.equal((await send(changes)).status,403);
  }
  assert.equal((await send({},url+'?test')).status,403);
  assert.equal((await send({},url,'search')).status,403);
  assert.equal((await send({},url,'signedPlayer','&id=789')).status,403);
  assert.equal(network.mock.callCount(),0);
  assert.equal((await (await send()).json()).player,true);
  assert.equal(network.mock.callCount(),1);
});

test('Browser Run is limited to opted-in public pages after 520', async t=>{
  const host='api.example.org', base='https://'+host;
  const rule={searchPath:'/search/',titlePrefixes:['/titles/'],readySelector:'.episode,#player',formPath:'/lookup/'};
  const title=base+'/titles/one.html';
  const calls=[];
  const config={
    ...env, BROWSER_RULES:JSON.stringify({[host]:rule}),
    POST_RULES:JSON.stringify({[base+'/lookup/']:'series',[base+'/other/']:'series'}),
    BROWSER:{quickAction:async (kind,opts)=>{
      assert.equal(kind,'content');
      calls.push(opts);
      const json=encodeURIComponent('{"success":true,"url":"movie"}');
      return Response.json({success:true,result:opts.addScriptTag?
        '<html><pre id="miru-series-result">'+json+'</pre></html>':'<html>episode</html>'});
    }},
  };
  const run=async data=>(await worker.fetch(make(data),config)).json();
  const get=url=>run({action:'get',url});
  const network=t.mock.method(globalThis,'fetch',async()=>new Response('',{status:520}));
  assert.equal((await get(base+'/search/?q=title')).rendered,'search');
  assert.deepEqual(await get(title),{body:'<html>episode</html>',rendered:'title',status:200});
  const form={action:'post',title,url:base+'/lookup/',body:'id=5&translator_id=2&action=get_movie'};
  assert.deepEqual(await run(form),{body:'{"success":true,"url":"movie"}',status:200,rendered:'form'});
  const opts=calls[2];
  assert.deepEqual(opts.allowRequestPattern,['^https://api[.]example[.]org/']);
  assert.equal(opts.url,title);
  assert.ok(opts.addScriptTag[0].content.includes(form.body));
  assert.ok(!JSON.stringify(calls).includes(key));
  for (const url of [base+'/other/',base+'/titles/../secret',title+'?other=1',base+'/titles/%2fadmin',
    'https://raw.githubusercontent.com/titles/a.html','https://other.org/titles/b.html']) {
    assert.equal((await get(url)).rendered,undefined);
    assert.equal((await run({...form,title:url})).rendered,undefined);
  }
  assert.equal((await run({...form,body:form.body+'&extra=1'})).error,'post');
  assert.equal((await run({...form,url:base+'/other/'})).rendered,undefined);
  for (const status of [200,401,403,429,500]) {
    network.mock.mockImplementation(async()=>new Response('plain',{status}));
    assert.equal((await get(title)).rendered,undefined);
  }
  assert.equal(calls.length,3);
});

test('browser quota and broken snapshots do not expose provider errors',async t=>{
  t.mock.method(globalThis,'fetch',async()=>new Response('',{status:520}));
  const req=()=>make({action:'get',url:'https://api.example.org/search/?q=test'});
  const conf={...env,BROWSER_RULES:'{"api.example.org":{"searchPath":"/search/"}}'};
  assert.deepEqual(await (await worker.fetch(req(),conf)).json(),{error:'upstream',status:520});
  for (const [status,error] of [[429,'browserLimit'],[502,'upstream'],[200,'upstream']]) {
    conf.BROWSER={quickAction:async()=>new Response('private',{status})};
    assert.deepEqual(await (await worker.fetch(req(),conf)).json(),{error});
  }
});

test('reader uses only configured paths, sites and bounded raster images',async t=>{
  const site='https://api.example.org';
  const rules={documents:{'api.example.org':{path:'/books',sites:['1','3']}},
    images:{'api.example.org':{path:'/pages/'}}};
  const config={...env,READER_RULES:JSON.stringify(rules)};
  const read=(path,action='image',conf=config)=>worker.fetch(make({action,url:site+path}),conf);
  const upstream=t.mock.method(globalThis,'fetch',async (url,opts)=>{
    assert.equal(opts.redirect,'manual');
    if(opts.headers.Accept.startsWith('image/') || url.includes('/books')) assert.equal(opts.headers.Referer,origin+'/');
    if(url.includes('/books')) {
      assert.equal(opts.headers['Site-Id'],'3');
      return Response.json({chapters:[]});
    }
    return new Response(new Uint8Array([1,2,3]),{headers:{'content-type':'image/png','set-cookie':'bad=1'}});
  });
  assert.equal((await read('/pages/a.jpg','image',env)).status,403);
  for(const path of ['/other','/pages-other/test','/pages/../x']){
    assert.equal((await read(path)).status,403);
  }
  assert.equal(upstream.mock.callCount(),0);
  assert.equal((await read('/books/a?site_id%5B%5D=3','get')).status,200);
  const ok=await read('/pages/1');
  assert.equal(ok.headers.get('Content-Type'),'image/png');
  assert.equal(ok.headers.get('Set-Cookie'),null);
  assert.deepEqual([...new Uint8Array(await ok.arrayBuffer())],[1,2,3]);
  assert.equal((await read('/pages/1','get')).status,415);
  upstream.mock.mockImplementation(async()=>new Response('<svg/>',{headers:{'content-type':'image/svg+xml'}}));
  assert.equal((await read('/pages/1')).status,415);
  upstream.mock.mockImplementation(async()=>new Response('a',{headers:{'content-type':'image/jpeg','content-length':'13000000'}}));
  assert.equal((await read('/pages/1')).status,413);
});
test('a long document reaches the current client in bounded chunks, an older client keeps its limit',async t=>{
  const target='https://api.example.org/episodes';
  const long='Я'.repeat(1.5*1024*1024);
  let type='application/json';
  const mock=t.mock.method(globalThis,'fetch',async()=>new Response(long,{headers:{'Content-Type':type,'Set-Cookie':'a=b'}}));
  const raw=url=>worker.fetch(make({action:'get',url,raw:true}),env);
  const reply=await raw(target);
  assert.equal(reply.headers.get('content-type'),'application/octet-stream');
  assert.equal(reply.headers.get('x-content-type-options'),'nosniff');
  assert.equal(reply.headers.get('set-cookie'),null);
  assert.equal(await reply.text(),long);
  const old=await get(target);
  assert.equal(old.status,413);
  assert.deepEqual(await old.json(),{error:'limit',max:2097152});
  type='video/mp4';
  assert.equal((await raw(target)).status,415);
  // Without a declared length the client still sees that the limit is passed.
  mock.mock.mockImplementation(async()=>new Response(new ReadableStream({
    pull(controller){controller.enqueue(new Uint8Array(1024*1024));},
  }),{headers:{'Content-Type':'text/html'}}));
  assert.equal((await (await raw(target)).arrayBuffer()).byteLength,8*1024*1024+1);
  mock.mock.mockImplementation(async()=>new Response('x',{headers:{'Content-Type':'text/html','Content-Length':'9000000'}}));
  assert.deepEqual(await (await raw(target)).json(),{error:'limit',max:8388608});
});
test('a source that breaks off or uses another encoding is not called too large',async t=>{
  const target='https://api.example.org/page';
  const mock=t.mock.method(globalThis,'fetch',async()=>new Response(new ReadableStream({
    start(controller){controller.error(new Error('reset'));},
  }),{headers:{'Content-Type':'text/html'}}));
  const reply=await get(target);
  assert.equal(reply.status,502);
  assert.deepEqual(await reply.json(),{error:'upstream'});
  mock.mock.mockImplementation(async()=>new Response(new Uint8Array([0x61,0xcf,0x62]),{headers:{'Content-Type':'text/html'}}));
  assert.deepEqual(await (await get(target)).json(),{body:'a\ufffdb',status:200});
});
