// Nothing from this function is installed in the actual browser global scope.
function bootstrap(base, search) {
  globalThis.__miruLegacyJsBaseUrl = base;
  globalThis.__miruLegacyJsSearchBaseUrl = search;
  globalThis.console = {log(){}, warn(){}, error(){}, info(){}, debug(){}};
  globalThis.window = globalThis;
  // QuickJS lacks the URL helpers used by modules to select their next
  // document. This class only edits strings. The browser and Worker each
  // independently parse the resulting URL and validate its destination.
  globalThis.URL = class {
    constructor(input) {
      const match=/^(https?:)\/\/([^\s/?#@]+)([^?#]*)(\?[^#]*)?(#.*)?$/i.exec(String(input).trim());
      if (!match) throw TypeError('Expected an absolute HTTP(S) URL');
      const [,protocol,host,path,search,hash]=match;
      this.protocol=protocol;
      this.host=host;
      this.pathname=path||'/';
      this.search=search||'';
      this.hash=hash||'';
      const split=()=>this.search.slice(1).split('&').filter(Boolean);
      const decode=value=>decodeURIComponent(value.replace(/\+/g,' '));
      const key=pair=>decode(pair.split('=',1)[0]);
      this.searchParams={
        get:name=>{
          const pair=split().find(p=>key(p)===name);
          return pair==null?null:decode(pair.split('=').slice(1).join('='));
        },
        delete:name=>{
          const kept=split().filter(p=>key(p)!==name);
          this.search=kept.length?'?'+kept.join('&'):'';
        },
      };
    }
    get hostname(){return this.host.replace(/:\d+$/,'');}
    get origin(){return this.protocol+'//'+this.host;}
    get href(){return this.origin+this.pathname+this.search+this.hash;}
    toString(){return this.href;}
  };
  const pending = new Map();
  let serial = 0;
  const state = {queue:[], done:false};
  globalThis.__take = () => JSON.stringify(state.done ? state : state.queue.shift() ?? null);
  globalThis.__resolve = (id, body, status, buffer) => {
    const resolve = pending.get(id);
    pending.delete(id);
    resolve({body,status,buffer});
  };
  globalThis.__finish = value => { state.done=true;state.value=value ?? null; };
  globalThis.__failure = () => {state.done=true;state.failed=true;};
  globalThis.fetchv2 = async (target, options, method, body, mode=undefined) => {
    // Public document requests cannot establish or clear a private session.
    if (mode?.session===true || mode?.session==='clear') {
      state.unsupportedMethod=true;
      throw Error('Unsupported public document request');
    }
    const binary=mode?.responseType==='bytes';
    if (typeof target === 'object') {options=target;target=target.url;}
    method = String(method || options?.method || 'GET').toUpperCase();
    body = body ?? options?.body;
    if (method==='POST' ? typeof body!=='string' || !body || body.length>4096 :
        method!=='GET' || !!body) {
      // Some modules catch this rejection and return [] as if search succeeded.
      state.unsupportedMethod=true;
      throw Error('Unsupported public document request');
    }
    const url=String(target);
    const id=++serial;
    const response=await new Promise(resolve=>{
      pending.set(id,resolve);
      state.queue.push({url,id,method,binary,...(method==='POST'?{body}:{})});
    });
    return {ok:response.status>=200 && response.status<300,status:response.status,headers:{},url,body:response.body,
      text:async()=>response.body,json:async()=>response.status>=400 && !response.body ? {} : JSON.parse(response.body),
      toString:()=>response.body,valueOf:()=>response.body,
      ...(binary?{bytes:async()=>new Uint8Array(response.buffer.slice(0)),
        arrayBuffer:async()=>response.buffer.slice(0)}:{})};
  };
  globalThis.fetchv2.capabilities=Object.freeze({bytes:true});
  globalThis.fetch = async (...args) => (await globalThis.fetchv2(...args)).text();
}

const actions = {
  search:['searchResults','searchContent','search','searchAnime','searchAnimes','searchResult'],
  details:['extractDetails','getContentData','getDetails','details'],
  chapters:['extractChapters','getChapters','extractChapterList','getChapterList'],
  pages:['extractPages','getPages','extractChapterPages'],
  episodes:['extractEpisodes','extractChapters','extractChapterList','getChapters','getChapterList','getEpisodes','episodes'],
  streams:['extractStreamUrl','extractStream','getStreamUrl','streams'],
};

const MiB=1024*1024;
// A series can have over a thousand episodes, in one document or split over
// pages. Only these lists get more requests and a larger result.
const lists=new Set(['episodes','chapters']);
const baseMemory=24*MiB, maxMemory=96*MiB;

export async function run(module, command, get) {
  const {script,action,args,base,search,document}=command;
  if (!Object.hasOwn(actions, action) || script.length>512*1024) throw Error('module');
  const vm=module.newContext();
  const rt=vm.runtime;
  // When a job makes the WASM heap grow, quickjs-emscripten reads its result
  // through a detached view, takes the context for a new one and later aborts.
  // This runtime has a single context, so the answer is always the same.
  rt.newContext=()=>vm;
  rt.setMemoryLimit(baseMemory);
  rt.setMaxStackSize(512*1024);
  let deadline=Date.now()+1200;
  rt.setInterruptHandler(()=>Date.now()>deadline);
  function evaluate(code, text=false) {
    const result=vm.evalCode(code, 'module.js', {type:'global'});
    if (result.error) {result.error.dispose();throw Error('module');}
    try {
      if (text) {
        if (vm.typeof(result.value)!=='string') throw Error('response');
        const json=vm.getString(result.value);
        if(json.length>(lists.has(action)?8*MiB:MiB))throw Error('limit');
        return JSON.parse(json);
      }
    } finally {result.value.dispose();}
  }
  // Memory and CPU time follow the size of the documents that arrived, so an
  // ordinary module keeps the small budget. Pass text as a value: a literal
  // in evaluated code would need several more copies of it.
  let received=0;
  function text({bytes,body}) {
    const value=bytes ? new TextDecoder().decode(bytes) : body ?? '';
    received+=value.length;
    rt.setMemoryLimit(Math.min(maxMemory,baseMemory+received*8));
    deadline=Date.now()+850+value.length/4096;
    return vm.newString(value);
  }
  function resolve({id,binary},result) {
    let {body,status,bytes}=result;
    if (binary) {
      // Preserve the approved document's original octets where available.
      // Text-only replies have a UTF-8 representation. Match native limits
      // before allocating a buffer and the legacy base64 body in QuickJS.
      const limit=(action==='search'?96:256)*1024;
      if (!bytes && (body??'').length<=limit) bytes=new TextEncoder().encode(body??'');
      if (!bytes || bytes.byteLength>limit) {
        bytes=new Uint8Array();
        status=0;
      }
      let raw='';
      for(let i=0;i<bytes.length;i+=8192) raw+=String.fromCharCode(...bytes.subarray(i,i+8192));
      body=btoa(raw);
    }
    const values=[vm.newNumber(id),text(binary?{body}:result),vm.newNumber(status)];
    if (binary) values.push(vm.newArrayBuffer(bytes));
    const target=vm.getProp(vm.global,'__resolve');
    try {
      const done=vm.callFunction(target,vm.undefined,...values);
      if (done.error) {done.error.dispose();throw Error('module');}
      done.value.dispose();
    } finally {
      target.dispose();
      for (const value of values) value.dispose();
    }
  }
  try {
    evaluate('('+bootstrap.toString()+')('+JSON.stringify(base)+','+JSON.stringify(search)+')');
    const source=script.replace(/\bexport\s+default\s+/g,'module.exports.default = ')
      .replace(/\bexport\s+(?=(?:async\s+)?function\s+|const\s+|let\s+|var\s+)/g,'');
    const methods=actions[action].map(name=>
      '(typeof '+name+'==="function" ? '+name+' : module.exports.'+name+' || module.exports.default?.'+name+')');
    if (document) {
      const value=text({bytes:document});
      vm.setProp(vm.global,'__document',value);
      value.dispose();
    }
    const absent=action==='details' ? 'null' : 'Promise.reject()';
    evaluate('(async function(){ const module={exports:{}};const exports=module.exports,global=globalThis;\n'+
      source+'\n;const fn=('+methods.join(' || ')+');return fn ? fn.apply(module.exports,'+
      (document?'[__document]':JSON.stringify(args))+') : '+absent+';})().then(__finish,__failure)');
    // Several voices can share one playlist. Reuse successful GETs only
    // inside a single stream resolution, with separate CPU and I/O bounds.
    const cache=new Map();
    let requests=0, cachedBytes=0, playerUrl, lookups=0;
    // Loops over voices also consume steps for cached and denied entries.
    // Bound those separately from network traffic and the overall deadline.
    const maxRequests=lists.has(action)?40:12;
    const steps=action==='streams'?128:maxRequests;
    const blockedReads=new Set();
    for(let i=0;i<=steps;i++){
      const jobs=rt.executePendingJobs(8192);
      if (jobs.error) {jobs.error.dispose();throw Error('module');}
      if (rt.hasPendingJob()) throw Error('module');
      const data=evaluate('__take()',true);
      if (data?.unsupportedMethod && (data.failed || data.value==null || data.value==='' ||
          data.value==='[]' || (Array.isArray(data.value) && !data.value.length))) throw Error('method');
      if (!data || data.failed) throw Error('module');
      if (data.done) return data.value;
      if (i===steps || typeof data.url!=='string'||data.url.length>4096||!Number.isSafeInteger(data.id))throw Error('request');
      const url=base ? new URL(data.url,base) : new URL(data.url);
      if (data.method!=='GET' && data.method!=='POST') throw Error('method');
      if (data.method==='POST' && (typeof data.body!=='string'||!data.body||data.body.length>4096)) throw Error('method');
      const reuse=action==='streams' && data.method==='GET';
      let result=reuse?cache.get(url.href):undefined;
      if (reuse && blockedReads.has(url.hostname)) result={status:403,body:''};
      if (!result) {
        // A stream module may still return the choices it already collected.
        // Refuse further I/O, but let its optional player loop finish.
        const playerPost=action==='streams' && data.method==='POST';
        const limited=playerPost && url.href===playerUrl ? ++lookups>12 : ++requests>maxRequests;
        result=limited ? {status:429,body:''} : await get(url.href,data.method,data.body);
        if (reuse && result.blockedRead===true) blockedReads.add(url.hostname);
        if (!playerUrl && playerPost && result.player===true) {
          playerUrl=url.href;
          requests--;
          lookups++;
        }
        const size=(result.bytes??result.body)?.length;
        if (reuse && result.status===200 && cachedBytes+size<=2097152) {
          cachedBytes+=size;
          cache.set(url.href,result);
        }
      }
      resolve(data,result);
    }
  } finally { vm.dispose(); }
}
