// Nothing from this function is installed in the actual browser global scope.
function bootstrap(base, search) {
  globalThis.__miruSoraBaseUrl = base;
  globalThis.__miruSoraSearchBaseUrl = search;
  globalThis.console = {log(){}, warn(){}, error(){}, info(){}, debug(){}};
  globalThis.window = globalThis;
  const pending = new Map();
  let serial = 0;
  const state = {queue:[], done:false};
  globalThis.__take = () => JSON.stringify(state.done ? state : state.queue.shift() ?? null);
  globalThis.__resolve = (id, response) => {
    const resolve = pending.get(id);
    pending.delete(id);
    resolve(response);
  };
  globalThis.__finish = value => { state.done=true;state.value=value ?? null; };
  globalThis.__failure = () => {state.done=true;state.failed=true;};
  globalThis.fetchv2 = async (target, options, method, body) => {
    if (typeof target === 'object') {options=target;target=target.url;}
    if (String(method || options?.method || 'GET').toUpperCase() !== 'GET' || body || options?.body) {
      // Some modules catch this rejection and return [] as if search succeeded.
      state.unsupportedMethod=true;
      throw Error('Only public GET requests are available');
    }
    const url=String(target);
    const id=++serial;
    const response=await new Promise(resolve=>{
      pending.set(id,resolve);
      state.queue.push({url,id});
    });
    return {ok:true,status:response.status,headers:{},url,body:response.body,
      text:async()=>response.body,json:async()=>JSON.parse(response.body),
      toString:()=>response.body,valueOf:()=>response.body};
  };
  globalThis.fetch = async (...args) => (await globalThis.fetchv2(...args)).text();
}

const actions = {
  search:['searchResults','searchContent','search','searchAnime','searchAnimes','searchResult'],
  details:['extractDetails','getContentData','getDetails','details'],
  episodes:['extractEpisodes','extractChapters','extractChapterList','getChapters','getChapterList','getEpisodes','episodes'],
  streams:['extractStreamUrl','extractStream','getStreamUrl','streams'],
};

export async function run(module, command, get) {
  const {script,action,args,base,search}=command;
  if (!Object.hasOwn(actions, action) || script.length>512*1024) throw Error('module');
  const vm=module.newContext();
  const rt=vm.runtime;
  rt.setMemoryLimit(24*1024*1024);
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
        if(json.length>1024*1024)throw Error('limit');
        return JSON.parse(json);
      }
    } finally {result.value.dispose();}
  }
  try {
    evaluate('('+bootstrap.toString()+')('+JSON.stringify(base)+','+JSON.stringify(search)+')');
    const source=script.replace(/\bexport\s+default\s+/g,'module.exports.default = ')
      .replace(/\bexport\s+(?=(?:async\s+)?function\s+|const\s+|let\s+|var\s+)/g,'');
    const methods=actions[action].map(name=>
      '(typeof '+name+'==="function" ? '+name+' : module.exports.'+name+' || module.exports.default?.'+name+')');
    const absent=action==='details' ? 'null' : 'Promise.reject()';
    evaluate('(async function(){ const module={exports:{}};const exports=module.exports,global=globalThis;\n'+
      source+'\n;const fn=('+methods.join(' || ')+');return fn ? fn.apply(module.exports,'+
      JSON.stringify(args)+') : '+absent+';})().then(__finish,__failure)');
    for(let i=0;i<=12;i++){
      const jobs=rt.executePendingJobs(8192);
      if (jobs.error) {jobs.error.dispose();throw Error('module');}
      if (rt.hasPendingJob()) throw Error('limit');
      const data=evaluate('__take()',true);
      if (data?.unsupportedMethod && (data.failed || data.value==null || data.value==='' ||
          data.value==='[]' || (Array.isArray(data.value) && !data.value.length))) throw Error('method');
      if (!data || data.failed) throw Error('module');
      if (data.done) return data.value;
      if (i===12 || typeof data.url!=='string'||data.url.length>4096||!Number.isSafeInteger(data.id))throw Error('request');
      const url=base ? new URL(data.url,base) : new URL(data.url);
      const result=await get(url.href);
      deadline=Date.now()+850;
      evaluate('__resolve('+data.id+','+JSON.stringify(result)+')');
    }
  } finally { vm.dispose(); }
}
