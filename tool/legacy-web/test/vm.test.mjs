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
