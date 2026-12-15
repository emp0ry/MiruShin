// The account and addon VMs never receive the pairing key. All Sora document
// requests, including manifests and scripts, use this one transport.
(() => {
  const storage = 'mirushin.sora.connection.v1';
  const enc = new TextEncoder();
  const hex = buffer => Array.from(new Uint8Array(buffer), byte => byte.toString(16).padStart(2,'0')).join('');
  const active = new Map();
  const pending = [];
  const maxActive = 6, maxWaiting = 64;
  const documents = new Set();
  const failure = code => { throw new Error(code); };
  function endpoint(input) {
    const url = new URL(input);
    const label = '[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?';
    if (url.protocol !== 'https:' || url.port || url.username || url.password ||
        url.pathname !== '/' || url.search || url.hash ||
        !new RegExp('^'+label+'[.]'+label+'[.]workers[.]dev$').test(url.hostname)) failure('endpoint');
    return url.origin;
  }
  function current() {
    const record = localStorage.getItem(storage);
    if (!record) failure('offline');
    const conf = JSON.parse(record);
    conf.origin = endpoint(conf.origin);
    return conf;
  }
  // Read File objects directly. Re-fetching a short-lived blob URL can
  // fail in WebKit after the native file chooser closes.
  async function selectFiles() {
    const input = document.createElement('input');
    input.type='file';
    input.multiple=true;
    input.accept='.json,.js';
    input.hidden=true;
    document.body.append(input);
    try {
      const files = await new Promise(resolve => {
        input.oncancel=()=>resolve([]);
        input.onchange=()=>resolve(Array.from(input.files));
        input.click();
      });
      if (!files.length) return [];
      if (files.length!==2 || !files.some(f=>/[.]json$/i.test(f.name)) ||
          !files.some(f=>/[.]js$/i.test(f.name))) failure('files');
      if (files.some(f=>f.size>512*1024)) failure('fileSize');
      return await Promise.all(files.map(async f=>({
        name:f.name, text:new TextDecoder('utf-8',{fatal:true}).decode(await f.arrayBuffer()),
      })));
    } catch (e) {
      failure(e.message==='fileSize'?'fileSize':'files');
    } finally {input.remove();}
  }
  async function sign(key, message) {
    const imported = await crypto.subtle.importKey('raw',enc.encode(key),
      {name:'HMAC',hash:'SHA-256'},false,['sign']);
    return hex(await crypto.subtle.sign('HMAC',imported,enc.encode(message)));
  }
  function checkedUrl(input,hosts) {
    let u;
    try {u = new URL(input);} catch {failure('url');}
    if (u.protocol!=='https:' || u.port || u.username || u.password || u.hash ||
        u.hostname.length>253 || !/^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/.test(u.hostname) ||
        /(^|\.)(?:localhost|local|internal|home|arpa|test|invalid|onion|example|workers\.dev|emp0ry\.com|mirushin\.com|cloudflare\.com|supabase\.co|nip\.io|sslip\.io)$/.test(u.hostname)) failure('url');
    if (!hosts.includes(u.hostname)) throw Object.assign(new Error('host'),{host:u.hostname});
    return u.href;
  }
  async function request(conf, url, signal) {
    const address = conf.origin+'/v1/sora';
    const nonce = hex(crypto.getRandomValues(new Uint8Array(16)));
    const body = JSON.stringify({time:Date.now(),nonce,...(url===null ? {action:'ping'} :
      {action:'get',url:checkedUrl(url,conf.hosts)})});
    const signature = await sign(conf.key,address+'\n'+body);
    const response = await fetch(address,{
      method:'POST',credentials:'omit',redirect:'error',referrerPolicy:'no-referrer',cache:'no-store',
      signal, headers:{'Content-Type':'application/json','X-Sora-Signature':signature},body,
    });
    if (!response.body || !response.headers.get('content-type')?.startsWith('application/json')) failure('response');
    const reader = response.body.getReader(), decoder = new TextDecoder();
    let size=0,text='';
    try {
      for (;;) {
        const {value,done} = await reader.read();
        if (done) break;
        size += value.length;
        if (size>5*1024*1024) failure('limit');
        text+=decoder.decode(value,{stream:true});
      }
    } finally { await reader.cancel().catch(()=>{}); }
    const data=JSON.parse(text+decoder.decode());
    if(!response.ok) {
      if(data?.error==='host' && url!==null) checkedUrl(url,[]);
      failure(data?.error || 'network');
    }
    if(url===null) {
      if (data.version!==1 || !Array.isArray(data.hosts) || !data.hosts.length ||
          data.proof!==await sign(conf.key,'paired\n'+signature)) failure('pairing');
      return data.hosts;
    }
    if(typeof data.body!=='string'||data.body.length>2097152) failure('response');
    return {body:data.body,status:data.status};
  }
  async function documentRequest(conf,url) {
    const abort = new AbortController();
    documents.add(abort);
    const timer=setTimeout(()=>abort.abort(),20000);
    try { return await request(conf,url,abort.signal); }
    finally {clearTimeout(timer);documents.delete(abort);}
  }
  function cancel(id,searchOnly=false) {
    for (let i=pending.length-1;i>=0;i--) {
      const {cmd,reject}=pending[i];
      if ((!id || cmd.id===id) && (!searchOnly || cmd.action==='search')) {
        pending.splice(i,1);
        reject(new Error('cancel'));
      }
    }
    for (const job of active.values()) {
      if ((!id || job.id===id) && (!searchOnly || job.search)) job.stop('cancel');
    }
    if(!id&&!searchOnly) for(const doc of documents) doc.abort();
  }
  // Keep a bounded FIFO. Queued searches have no VM, timer or copy of the key.
  function pump() {
    while (pending.length && active.size<maxActive) {
      const {cmd,resolve,reject}=pending.shift();
      execute(cmd).then(resolve,reject);
    }
  }
  function run(cmd) {
    if (pending.length>=maxWaiting) failure('busy');
    return new Promise((resolve,reject)=>{
      pending.push({cmd,resolve,reject});
      pump();
    });
  }
  async function execute(cmd) {
    const conf=current();
    const worker=new Worker(new URL('sora/sandbox.js',document.baseURI),{type:'module'});
    const abort=new AbortController();
    try {
      return await new Promise((resolve,reject)=>{
        const stop=code=>reject(new Error(code));
        const timer=setTimeout(()=>stop('timeout'),30000);
        active.set(worker,{stop,id:cmd.id,search:cmd.action==='search',timer});
        worker.onerror=()=>stop('sandbox');
        let calls=0, busy=false;
        worker.onmessage=async ({data})=>{
          if (data.type==='done') return resolve(data.value);
          if (data.type==='error') return stop(data.code==='method'?'method':'module');
          if (data.type!=='get' || busy || ++calls>12 || typeof data.url!=='string') return stop('module');
          busy=true;
          try {worker.postMessage(await request(conf,data.url,abort.signal));}
          catch (e) {reject(e);}
          finally {busy=false;}
        };
        worker.postMessage(cmd);
      });
    } finally {
      clearTimeout(active.get(worker)?.timer);
      worker.terminate();
      active.delete(worker);
      abort.abort();
      pump();
    }
  }
  const errors = new Set(['files','fileSize','endpoint','host','pairing','clock','setup','offline','cancel','limit',
    'network','upstream','module','method','url','busy','timeout','sandbox','redirect','type']);
  window.miruSora = Object.freeze({
    cancel,
    status() {
      try { const {origin,hosts}=current();return JSON.stringify({origin,hosts}); }
      catch { return '{}'; }
    },
    async call(operation, json) {
      try {
        const cmd = JSON.parse(json);
        let value;
        switch(operation) {
          case 'files': value=await selectFiles();break;
          case 'connect': {
            let origin;
            try {origin=endpoint(cmd.origin);} catch {failure('endpoint');}
            let key=cmd.key;
            if (!key && localStorage.getItem(storage)) {
              const saved=current();
              if (saved.origin===origin) key=saved.key;
            }
            if (!/^[a-f0-9]{64}$/.test(key)) failure('pairing');
            const hosts=await documentRequest({origin,key},null);
            cancel();
            localStorage.setItem(storage,JSON.stringify({origin,key,hosts}));
            value={origin,hosts};
            break;
          }
          case 'disconnect': cancel();localStorage.removeItem(storage);break;
          case 'get': value=(await documentRequest(current(),cmd.url)).body;break;
          case 'run': value=await run(cmd);break;
          default: failure('module');
        }
        return JSON.stringify({value});
      } catch(e) {
        const error=errors.has(e?.message)?e.message:'network';
        return JSON.stringify({error,host:error==='host'?e.host:undefined});
      }
    },
  });
  window.addEventListener('storage',event=>{if(event.key===storage||event.key===null)cancel();});
})();
