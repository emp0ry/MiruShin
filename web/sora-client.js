// The account and addon VMs never receive the pairing key. Only the browser
// client can offer a public CORS read after the paired Worker reports a denial.
(() => {
  const storage = 'mirushin.sora.connection.v1';
  const enc = new TextEncoder();
  const hex = buffer => Array.from(new Uint8Array(buffer), byte => byte.toString(16).padStart(2,'0')).join('');
  const active = new Map();
  const pending = [];
  const maxActive = 6, maxWaiting = 64;
  const documents = new Set();
  // Scoped to an enabled module in this tab. Never persisted or passed to QuickJS.
  const offers = new Map(), approvals = new Map();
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
  // Refresh a previously paired browser on its first missing hostname. An
  // in-flight ping must never reinstall a disconnected or changed pairing.
  let refresh, refreshAt=0;
  async function checkedTarget(conf,url,signal) {
    try { return checkedUrl(url,conf.hosts); }
    catch (error) {
      if (error.message!=='host') throw error;
      const saved=current();
      if (saved.origin!==conf.origin || saved.key!==conf.key) failure('cancel');
      if (saved.hosts.includes(error.host)) return checkedUrl(url,saved.hosts);
      if (!refresh && Date.now()>=refreshAt) {
        refreshAt=Date.now()+30000;
        refresh=documentRequest(conf,null).then(hosts=>{
          const latest=current();
          if (latest.origin!==conf.origin || latest.key!==conf.key) failure('cancel');
          if (JSON.stringify(latest.hosts)!==JSON.stringify(hosts))
            localStorage.setItem(storage,JSON.stringify({...latest,hosts}));
        }).finally(()=>{refresh=null;});
      }
      if (refresh) await refresh;
      if (signal.aborted) failure('cancel');
      const latest=current();
      if (latest.origin!==conf.origin || latest.key!==conf.key) failure('cancel');
      return checkedUrl(url,latest.hosts);
    }
  }
  async function directStreamDocument(conf, destination, signal, stream) {
    const url = new URL(destination);
    const host = url.hostname;
    if (url.search || !stream?.id || signal.aborted) failure('upstream403');
    const latest = current();
    if (latest.origin!==conf.origin || latest.key!==conf.key) failure('cancel');
    checkedUrl(destination, latest.hosts);
    const id = stream.id;
    if (!approvals.get(id)?.has(host)) {
      offers.set(id,host);
      throw Object.assign(new Error('upstream403'), {directHost:host});
    }
    // Use only an anonymous CORS response. No addon headers, credentials, redirects
    // or opaque responses. Keep source URLs inside this operation.
    let res;
    try {
      res = await fetch(destination, {method:'GET',mode:'cors',credentials:'omit',
        referrerPolicy:'no-referrer',redirect:'error',cache:'no-store',signal});
    } catch { failure('direct'); }
    if (!res.ok || res.type!=='cors' || !res.body ||
        !/^application\/(?:json|[a-z0-9.-]+\+json)(?:;|$)/i.test(res.headers.get('content-type')||'')) {
      await res.body?.cancel().catch(()=>{});
      failure('direct');
    }
    const reader=res.body.getReader(), decoder=new TextDecoder('utf-8',{fatal:true});
    let body='', size=0;
    try {
      for (;;) {
        const chunk=await reader.read();
        if(chunk.done) break;
        size+=chunk.value.length;
        if(size>2097152) failure('limit');
        body+=decoder.decode(chunk.value,{stream:true});
      }
      body+=decoder.decode();
    } finally { await reader.cancel().catch(()=>{}); }
    let data;
    try {data=JSON.parse(body);} catch {failure('direct');}
    collectMedia(stream,data);
    return {body,status:res.status};
  }
  // Only response-backed URLs may discard native Referer and User-Agent
  // hints. A module cannot grant that permission in its own result.
  function collectMedia(stream,doc) {
    for (const group of [doc?.sources,doc?.qualities]) {
      if (!group || typeof group!=='object') continue;
      for (const value of Object.values(group).slice(0,128)) {
        if (typeof value==='string' && /^https:\/\//.test(value) &&
            value.length<=4096 && stream.media.size<128) stream.media.add(value);
      }
    }
  }
  function collectPlayerLinks(stream,doc) {
    if (!doc?.links || typeof doc.links!=='object') return;
    for (const group of Object.values(doc.links).slice(0,128)) {
      const src=Array.isArray(group) && group[0]?.src;
      if (typeof src==='string' && src.length<=5500 && stream.links.size<128)
        stream.links.add(src.replace(/=+$/,''));
    }
  }
  // Match a module's proposed HLS URL to the exact wire representation in
  // this operation's signed form response. Never invent or fetch a media URL.
  function confirmPlayerMedia(stream,result) {
    if (!stream?.links.size) return;
    if (typeof result==='string') {
      try {result=JSON.parse(result);} catch {return;}
    }
    const entries=result?.streams ?? result;
    if (!Array.isArray(entries)) return;
    for (const item of entries.slice(0,128)) {
      for (const key of ['streamUrl','url4k','url2k','url1080','url720','url480','url360','url240','url144']) {
        const value=item?.[key];
        if (typeof value!=='string' || value.length>4096 ||
            !/^https:\/\/[!-~]+\.m3u8$/.test(value) || value.includes('?')) continue;
        try {
          if (checkedUrl(value,[new URL(value).hostname])!==value) continue;
        } catch {continue;}
        // The player rotates letters in the base64 alphabet by eight.
        const wire=btoa(value).replace(/=+$/,'').replace(/[A-Za-z]/g,c=>{
          const n=c.charCodeAt(0), base=n>90?97:65;
          return String.fromCharCode(base+(n-base+8)%26);
        });
        if (stream.links.has(wire) && stream.media.size<128) stream.media.add(value);
      }
    }
  }
  async function request(conf, url, signal, method='GET', payload, moduleRequest=false, stream) {
    if (method!=='GET' && method!=='POST') failure('method');
    if (method==='POST' && (typeof payload!=='string'||!payload||payload.length>4096)) failure('limit');
    const destination=url===null ? null : await checkedTarget(conf,url,signal);
    const address = conf.origin+'/v1/sora';
    const nonce = hex(crypto.getRandomValues(new Uint8Array(16)));
    const body = JSON.stringify({time:Date.now(),nonce,...(url===null ? {action:'ping'} :
      {action:method==='POST'?'post':'get',url:destination,...(method==='POST'?{body:payload}:{})})});
    if (enc.encode(body).byteLength>8192) failure('limit');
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
      // A provider denial is distinct from our Worker's pairing/host rules.
      if (data?.error==='upstream' && data.status===403) {
        if (response.status===502 && stream && method==='GET' && destination) {
          return directStreamDocument(conf,destination,signal,stream);
        }
        failure('upstream403');
      }
      // Modules may try an alternative document on 404 or upstream failure.
      // Do not leak upstream error pages, client credentials or policy errors.
      if (moduleRequest && data?.error==='upstream' && Number.isInteger(data.status) &&
          (data.status===404 || (data.status>=500 && data.status<600))) {
        return {body:'',status:data.status};
      }
      if (method==='POST' && data?.error==='format') failure('update');
      failure(data?.error || 'network');
    }
    if(url===null) {
      if (data.version!==1 || !Array.isArray(data.hosts) || !data.hosts.length ||
          data.proof!==await sign(conf.key,'paired\n'+signature)) failure('pairing');
      return data.hosts;
    }
    if(typeof data.body!=='string'||data.body.length>2097152) failure('response');
    if (stream && data.status===200) {
      const player=method==='POST' && data.player===true;
      if (method==='GET' || player) {
        let doc;
        try {doc=JSON.parse(data.body);} catch { /* An HTML document has no media fields. */ }
        if (player) {
          collectPlayerLinks(stream,doc);
          return {body:data.body,status:data.status,player:true};
        }
        collectMedia(stream,doc);
      }
    }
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
      const {cmd,reject,queueTimer}=pending[i];
      if ((!id || cmd.id===id) && (!searchOnly || cmd.action==='search')) {
        pending.splice(i,1);
        clearTimeout(queueTimer);
        reject(new Error('cancel'));
      }
    }
    for (const job of active.values()) {
      if ((!id || job.id===id) && (!searchOnly || job.search)) job.stop('cancel');
    }
    if(!searchOnly) {
      if(id) {offers.delete(id);approvals.delete(id);}
      else {offers.clear();approvals.clear();}
    }
    if(!id&&!searchOnly) {
      refreshAt=0;
      for(const doc of documents) doc.abort();
    }
  }
  // Searches get their full budget once a slot opens. For playback, the same
  // 30-second budget covers both the queue and the running VM.
  const jobTimeout=30000;
  function pump() {
    while (pending.length && active.size<maxActive) {
      const {cmd,resolve,reject,queueTimer,deadline}=pending.shift();
      clearTimeout(queueTimer);
      const remaining=deadline===undefined?jobTimeout:deadline-Date.now();
      if (remaining<=0) reject(new Error('timeout'));
      else execute(cmd,remaining).then(resolve,reject);
    }
  }
  function run(cmd) {
    if (pending.length>=maxWaiting) failure('busy');
    return new Promise((resolve,reject)=>{
      const job={cmd,resolve,reject};
      if (cmd.action==='streams' && active.size>=maxActive) {
        job.deadline=Date.now()+jobTimeout;
        job.queueTimer=setTimeout(()=>{
          const index=pending.indexOf(job);
          if (index<0) return;
          pending.splice(index,1);
          reject(new Error('timeout'));
        },jobTimeout);
      }
      pending.push(job);
      pump();
    });
  }
  async function execute(cmd,remaining) {
    const conf=current();
    const worker=new Worker(new URL('sora/sandbox.js',document.baseURI),{type:'module'});
    const abort=new AbortController();
    try {
      return await new Promise((resolve,reject)=>{
        const stop=code=>reject(new Error(code));
        const timer=setTimeout(()=>stop('timeout'),remaining);
        active.set(worker,{stop,id:cmd.id,search:cmd.action==='search',timer});
        worker.onerror=()=>stop('sandbox');
        const stream=cmd.action==='streams'?{id:cmd.id,media:new Set(),links:new Set()}:null;
        const deniedPosts=new Set();
        let calls=0, playerUrl, lookups=0, busy=false, lastFailure=0;
        worker.onmessage=async ({data})=>{
          if (data.type==='done') {
            if (lastFailure && (data.value==null || data.value==='[]' || data.value==='' ||
                (Array.isArray(data.value) && !data.value.length))) return stop(lastFailure===520?'upstream520':'upstream');
            confirmPlayerMedia(stream,data.value);
            return resolve({value:data.value,media:stream?.media.size?[...stream.media]:undefined});
          }
          if (data.type==='error') return stop(data.code==='method'?'method':'module');
          if (data.type!=='get' || busy || typeof data.url!=='string') return stop('module');
          if (data.method==='POST' && deniedPosts.has(data.url)) {
            worker.postMessage({body:'',status:403});
            return;
          }
          // Only repeat POSTs to an endpoint already confirmed by our
          // paired Worker qualify for the separate player budget.
          const lookup=stream && data.method==='POST' && data.url===playerUrl;
          if (lookup ? ++lookups>12 : ++calls>12) {
            worker.postMessage({body:'',status:429});
            return;
          }
          busy=true;
          try {
            const result=await request(conf,data.url,abort.signal,data.method,data.body,true,stream);
            if (!playerUrl && stream && result.player===true) {
              playerUrl=data.url;
              calls--;
              lookups++;
            }
            lastFailure=result.status>=400?result.status:0;
            worker.postMessage(result);
          }
          catch (e) {
            // A later, optional player must not erase already resolved voices.
            // The denied request stays denied. Never send its body directly.
            if (stream?.media.size && data.method==='POST' && e.message==='post') {
              deniedPosts.add(data.url);
              worker.postMessage({body:'',status:403});
            } else reject(e);
          }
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
    'network','direct','upstream','upstream403','upstream520','module','method','post','update','url','busy','timeout','sandbox','redirect','type']);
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
          case 'allowDirect': {
            if (!cmd.id || !cmd.host || offers.get(cmd.id)!==cmd.host ||
                !current().hosts.includes(cmd.host)) failure('cancel');
            offers.delete(cmd.id);
            if(!approvals.has(cmd.id)) approvals.set(cmd.id,new Set());
            approvals.get(cmd.id).add(cmd.host);
            value=true;
            break;
          }
          case 'run': return JSON.stringify(await run(cmd));
          default: failure('module');
        }
        return JSON.stringify({value});
      } catch(e) {
        const error=errors.has(e?.message)?e.message:'network';
        return JSON.stringify({error,host:error==='host'?e.host:undefined,directHost:error==='upstream403'?e.directHost:undefined});
      }
    },
  });
  window.addEventListener('storage',event=>{if(event.key===storage||event.key===null)cancel();});
})();
