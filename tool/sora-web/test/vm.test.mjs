import test from 'node:test';
import assert from 'node:assert/strict';
import {newQuickJSWASMModuleFromVariant} from 'quickjs-emscripten-core';
import variant from '@jitl/quickjs-wasmfile-release-sync';
import {run} from '../vm.mjs';
const wasm=await newQuickJSWASMModuleFromVariant(variant);
const invoke = (script,get=()=>assert.fail('unexpected request'))=>run(wasm,{
  script,action:'search',args:['A'],base:'https://api.example.org/',search:'',
},get);
test('Sora JSON search with a controlled GET',async()=>{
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
test('unsupported POST caught inside an addon is distinct from a genuine empty result',async()=>{
  await assert.rejects(invoke(`async function search(){
    try {await fetchv2('/search',{},'POST','q=A');}catch {return JSON.stringify([])}
  }`),/method/);
  assert.deepEqual(await invoke('function search(){return []}'),[]);
  assert.deepEqual(await invoke(`async function search(){
    try {await fetchv2('/search',{method:'POST'});}catch {return [1]}
  }`),[1]);
});
