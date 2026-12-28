import test from 'node:test';
import assert from 'node:assert/strict';
import {newQuickJSWASMModuleFromVariant} from 'quickjs-emscripten-core';
import variant from '@jitl/quickjs-wasmfile-release-sync';
import {run} from '../vm.mjs';
const wasm=await newQuickJSWASMModuleFromVariant(variant);
const invoke = (script,get=()=>assert.fail('unexpected request'))=>run(wasm,{
  script,action:'search',args:['A'],base:'https://api.example.org/',search:'',
},get);
test('Legacy JS JSON search with a controlled GET',async()=>{
  assert.deepEqual(await invoke(`export async function searchResults(q) {
    const x=await fetchv2('/search?q='+q);return x.json();
  }`,async url=>{
    assert.equal(url,'https://api.example.org/search?q=A');
    return {body:'[{"title":"A"}]',status:200};
  }),[{title:'A'}]);
});
test('no browser APIs, session state or worker key cross into QuickJS',async()=>{
  assert.equal(await invoke('module.exports.search=()=>[typeof document,typeof indexedDB,typeof process,typeof localStorage,typeof postMessage,typeof importScripts].join()'),'undefined,undefined,undefined,undefined,undefined,undefined');
  assert.equal(await invoke('function search(){globalThis.prev=true;return 1}'),1);
  assert.equal(await invoke('const search=()=>typeof prev'),'undefined');
});
test('module exceptions and unsupported methods stop execution',async()=>{
  await assert.rejects(invoke('function search(){return fetchv2("/x",{method:"POST"})}'));
  await assert.rejects(invoke('throw Error("test")'));
});
test('infinite scripts are interrupted',async()=>{
  await assert.rejects(invoke('function search(){while(true){}}'));
});
test('unsupported method caught inside an addon is distinct from a genuine empty result',async()=>{
  await assert.rejects(invoke(`async function search(){
    try {await fetchv2('/search',{},'PUT','q=A');}catch {return JSON.stringify([])}
  }`),/method/);
  assert.deepEqual(await invoke('function search(){return []}'),[]);
  assert.deepEqual(await invoke(`async function search(){
    try {await fetchv2('/search',{method:'POST'});}catch {return [1]}
  }`),[1]);
});
test('Legacy JS positional and options POST send only the body and method',async()=>{
  const calls=[];
  const result=await invoke(`async function search() {
    const a=await fetchv2('/index',{Cookie:'private'},'POST','story=A');
    const b=await fetchv2({url:'/graphql',method:'post',headers:{Authorization:'private'},body:'{}'});
    return [await a.text(),b.status];
  }`,async (...args)=>{calls.push(args);return {body:'test',status:200}});
  assert.deepEqual(result,['test',200]);
  assert.deepEqual(calls,[['https://api.example.org/index','POST','story=A'],
    ['https://api.example.org/graphql','POST','{}']]);
});
test('a missing document allows the module to try its next playlist',async()=>{
  assert.equal(await invoke(`async function search(){
    const a=await fetchv2('/first');
    if(!a.ok && a.status===404)return (await fetchv2('/second')).text();
  }`,async url=>url.endsWith('first')?{status:404,body:''}:{status:200,body:'ok'}),'ok');
});
test('a module can choose its declared secondary host after an upstream failure',async()=>{
  const attempts=[];
  const result=await invoke(`async function search(){
    const u=new URL('https://api.example.org/media?a=1&b=2');
    if((await fetchv2(u.href)).ok) return 'unexpected';
    u.host=new URL('https://backup.example.org/').host;
    u.searchParams.delete('a');
    return [u.hostname,u.searchParams.get('b'),(await fetchv2(u.toString())).status];
  }`,async url=>{
    attempts.push(url);return {body:'',status:attempts.length===1?520:200};
  });
  assert.deepEqual(attempts,['https://api.example.org/media?a=1&b=2','https://backup.example.org/media?b=2']);
  assert.deepEqual(result,['backup.example.org','2',200]);
});

test('stream resolution reuses a shared playlist and preserves earlier results at the network limit',async()=>{
  const cmd={action:'streams',args:[],base:'https://api.example.org/',search:'',
    script:`async function extractStreamUrl(){
      const urls=[];
      for(let i=0;i<16;i++){
        await fetchv2('/playlist');
        const r=await fetchv2('/video/'+i);
        if(r.ok)urls.push(r.body);
      }
      return urls;
    }`};
  for(let i=0;i<2;i++){
    const sent=[];
    const result=await run(wasm,cmd,async url=>{sent.push(url);return {body:'media',status:200};});
    assert.equal(sent.length,12);
    assert.equal(sent.filter(url=>url.endsWith('playlist')).length,1);
    assert.equal(result.length,11);
  }
});

test('only verified repeat player POSTs get a separate bounded stream budget',async()=>{
  const cmd={action:'streams',args:[],base:'https://api.example.org/',search:'',
    script:`async function extractStreamUrl(){
      let count=0;
      for(let i=0;i<13;i++){
        await fetchv2('/video/'+i);
        const r=await fetchv2('/lookup',{method:'POST',body:'value='+i});
        if(r.ok)count++;
      }
      const other=await fetchv2('/different',{method:'POST',body:'value=0'});
      return [count,other.status];
    }`};
  for(const verified of [true,false]){
    let requests=0;
    const result=await run(wasm,cmd,async(url,method)=>{
      requests++;
      return {body:'{}',status:200,player:verified && method==='POST'};
    });
    assert.deepEqual(result,[verified?12:6,429]);
    assert.equal(requests,verified?24:12);
  }
});

test('long voice lists finish with usable choices despite denied and exhausted lookups',async()=>{
  const cmd={action:'streams',args:[],base:'https://api.example.org/',search:'',
    script:`async function extractStreamUrl(){
      const streams=[];
      for(let i=0;i<37;i++){
        await fetchv2('/shared');
        const r=await fetchv2('https://blocked.example.org/'+i);
        if(r.ok) throw Error();
        const data=await (await fetchv2('/voice/'+i)).json();
        if(data.url)streams.push(data.url);
      }
      return streams;
    }`};
  let blocked=0,requests=0;
  const result=await run(wasm,cmd,async url=>{
    requests++;
    if (url.includes('blocked.')){
      blocked++;
      return {status:403,body:'',blockedRead:true};
    }
    return {status:200,body:JSON.stringify({url})};
  });
  assert.equal(blocked,1);
  assert.equal(requests,12);
  assert.equal(result.length,10);
});

test('reader resolves independent chapter and page actions inside QuickJS', async()=>{
  const script='async function extractChapters(id){return [{number:"0.5",href:id+"|1"}]} '+
    'module.exports.extractPages=async href=>(await fetchv2("/pages?c="+encodeURIComponent(href))).json()';
  const read=(action,arg)=>run(wasm,{script,action,args:[arg],base:'https://api.example.org/',search:''},
    async url=>{
      assert.equal(url,'https://api.example.org/pages?c=a%7C1');
      return {status:200,body:JSON.stringify({pages:['https://images.example.org/a.jpg']})};
    });
  const chapters=await read('chapters','a');
  assert.deepEqual(chapters,[{number:'0.5',href:'a|1'}]);
  assert.deepEqual((await read('pages',chapters[0].href)).pages,['https://images.example.org/a.jpg']);
});

const episodeDocument=(count,extra='')=>JSON.stringify({episodes:Array.from({length:count},(_,i)=>({
  ordinal:i+1,name:'Серия '+(i+1),extra,hls:'https://video.example.org/'+(i+1)+'/'+'a'.repeat(900)+'.m3u8'}))});
const jsonEpisodes='async function extractEpisodes(url){const d=await (await fetchv2(url)).json();'+
  'return JSON.stringify(d.episodes.map(e=>({number:e.ordinal,href:e.hls})))}';

test('a series with over a thousand episodes fits, a small job keeps the small budget',async()=>{
  const long=episodeDocument(1200,'Описание '.repeat(300));
  const bytes=new TextEncoder().encode(long);
  assert.ok(bytes.length>5*1024*1024);
  for (const reply of [{bytes,status:200},{body:long,status:200}]) {
    const list=JSON.parse(await run(wasm,{script:jsonEpisodes,action:'episodes',args:['/one-piece'],
      base:'https://api.example.org/',search:''},async()=>reply));
    assert.equal(list.length,1200);
    assert.equal(list.at(-1).number,1200);
  }
  // The WASM module must stay usable: growing its heap inside a job once
  // confused the bindings and aborted it.
  assert.equal(await invoke('function search(){return 1}'),1);
  await assert.rejects(invoke('function search(){return "x".repeat(30*1024*1024).length}'));
  await assert.rejects(invoke('function search(){return "x".repeat(2*1024*1024)}'),/limit/);
});
test('an episode list split over pages may use more requests than a search',async()=>{
  const script=name=>`async function ${name}(){
    const all=[];
    for(let page=1;page<=20;page++){
      const r=await fetchv2('/list?page='+page);
      if(!r.ok)break;
      all.push(...await r.json());
    }
    return all;
  }`;
  const page=async()=>({body:'[1,2]',status:200});
  const cmd={args:[],base:'https://api.example.org/',search:''};
  assert.equal((await run(wasm,{...cmd,action:'episodes',script:script('extractEpisodes')},page)).length,40);
  assert.equal((await run(wasm,{...cmd,action:'search',script:script('searchResults')},page).catch(()=>[])).length,0);
});
test('an older module receives a page as text without evaluating it',async()=>{
  const page='<a href="/1">"+(()=>{throw 1})()+"\u2028 Серия</a>'.repeat(40000);
  const result=await run(wasm,{action:'episodes',args:['https://api.example.org/one-piece'],
    document:new TextEncoder().encode(page),base:'https://api.example.org/',search:'',
    script:'function extractEpisodes(html){return [typeof html,html.length,html.match(/href=/g).length]}'},
    ()=>assert.fail('unexpected request'));
  assert.deepEqual(result,['string',page.length,40000]);
});

test('binary mode exposes exact octets and independent copies without forwarding headers',async()=>{
  const data=Uint8Array.from({length:258},(_,i)=>i-1).subarray(1,257);
  const result=await invoke(`async function search(){
    const r=await fetchv2('/document',{Cookie:'ignored'},'GET',null,{responseType:'bytes'});
    const bytes=await r.bytes();
    bytes[0]=42;
    const buffer=await r.arrayBuffer();
    return [fetchv2.capabilities,bytes instanceof Uint8Array,buffer instanceof ArrayBuffer,
      [...new Uint8Array(buffer)],r.body,await r.text(),r.status,r.headers];
  }`,async (...args)=>{
    assert.deepEqual(args,['https://api.example.org/document','GET',undefined]);
    return {bytes:data,status:200};
  });
  const base64=Buffer.from(data).toString('base64');
  assert.deepEqual(result,[{bytes:true},true,true,[...data],base64,base64,200,{}]);
});

test('public document requests reject sessions before any host call',async()=>{
  for (const session of [true,'clear']) {
    await assert.rejects(invoke(`async function search(){
      return fetchv2('/document',{},'GET',null,{session:${JSON.stringify(session)},responseType:'bytes'});
    }`),/method/);
  }
});

test('binary and text views reuse the same stream document in either order',async()=>{
  const body='Серия 漢字 🎬';
  const utf8=new TextEncoder().encode(body);
  for (const reply of [{body},{bytes:utf8}]) {
    let calls=0;
    const result=await run(wasm,{action:'streams',args:[],base:'https://api.example.org/',search:'',
      script:`async function extractStreamUrl(){
        const read=async(url,binary)=>{
          const r=await fetchv2(url,{},'GET',null,binary?{responseType:'bytes'}:{});
          return binary?[...await r.bytes()]:await r.text();
        };
        return [await read('/a',true),await read('/a',false),await read('/b',false),await read('/b',true)];
      }`},async()=>{calls++;return {...reply,status:200};});
    assert.equal(calls,2);
    assert.deepEqual(result,[[...utf8],body,body,[...utf8]]);
  }
});

test('binary limits count bytes and keep errors empty without truncation',async()=>{
  const script=`async function search(){
    const r=await fetchv2('/document',{},'GET',null,{responseType:'bytes'});
    return [r.status,r.ok,(await r.bytes()).length,(await r.arrayBuffer()).byteLength];
  }`;
  const limit=96*1024;
  assert.deepEqual(await invoke(script,()=>({bytes:new Uint8Array(limit),status:200})),[200,true,limit,limit]);
  for (const reply of [{bytes:new Uint8Array(limit+1)},{body:'漢'.repeat(limit/3+1)}]) {
    assert.deepEqual(await invoke(script,()=>({...reply,status:200})),[0,false,0,0]);
  }
  assert.deepEqual(await invoke(script,()=>({body:'',status:403})),[403,false,0,0]);
});
