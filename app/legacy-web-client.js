// The account and addon VMs never receive the pairing key. Only the browser
// client can offer a public CORS read after the paired Worker reports a denial.
(() => {
  // Dart owns the protected IndexedDB slot. The module VM has no access to
  // these callbacks. Cross-tab notifications carry no credentials or grants.
  let readRecord, writeRecord, stored, channel;
  const lockName = 'mirushin.sora.connection.v1';
  const enc = new TextEncoder();
  const hex = buffer => Array.from(new Uint8Array(buffer), byte => byte.toString(16).padStart(2,'0')).join('');
  const active = new Map();
  const pending = [];
  // Each job owns a Worker, a QuickJS WASM heap and response buffers. On
  // iOS, let the queue drain in smaller batches, including in standalone PWAs.
  const nav = globalThis.navigator;
  const ios = /iPhone|iPad|iPod/.test(nav?.userAgent || '') ||
    (nav?.platform === 'MacIntel' && nav.maxTouchPoints > 1);
  const maxActive = ios ? 2 : 6, maxWaiting = 64;
  const documents = new Set();
  // A series can have over a thousand episodes, so its list may be long or
  // split over many pages. The total stays bounded for one operation.
  const lists = new Set(['episodes','chapters']);
  const maxDocument = 8*1024*1024, maxDocuments = 16*1024*1024;
  const decode = bytes => new TextDecoder().decode(bytes);
  const isJson = bytes => /^\s*[\[{]/.test(decode(bytes.subarray(0,64)));
  // Documents stay bytes on this side of the VM. Bytes are half the size of
  // the text and move to the Worker without a copy, which matters on phones.
  async function readBytes(response,limit) {
    const reader=response.body.getReader(), chunks=[];
    let size=0;
    try {
      for (;;) {
        const {value,done}=await reader.read();
        if(done) break;
        size+=value.byteLength;
        if(size>limit) failure('limit');
        chunks.push(value);
      }
    } finally {await reader.cancel().catch(()=>{});}
    const bytes=new Uint8Array(size);
    let offset=0;
    while(chunks.length){
      const chunk=chunks.shift();
      bytes.set(chunk,offset);
      offset+=chunk.byteLength;
    }
    return bytes;
  }
  // Offers and tab grants stay in memory. Only an explicit "always" choice is saved.
  const offers = new Map(), approvals = new Map();
  const episodeMedia = new Set();
  // Reuse only the last Worker-rendered title, never a search or a form.
  // A rapid episode selection should not need a second browser navigation.
  let renderedTitle;
  function forgetTitle() {
    clearTimeout(renderedTitle?.timer);
    renderedTitle=undefined;
  }
  const missingHosts = new Set();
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
    if (!stored) failure('offline');
    return stored;
  }
  function adopt(raw) {
    const before=stored;
    const after=raw ? JSON.parse(raw) : null;
    if (after) after.origin=endpoint(after.origin);
    stored=after;
    if (!before) return;
    if (!after || before.origin!==after.origin || before.key!==after.key ||
        JSON.stringify(before.hosts)!==JSON.stringify(after.hosts)) {
      cancel();
      return;
    }
    const saved=grants(after);
    for (const {id,host} of grants(before)) {
      if (!saved.some(g=>g.id===id && g.host===host)) {
        approvals.get(id)?.delete(host);
        if (offers.get(id)?.host===host) offers.delete(id);
      }
    }
  }
  // Serialize all grant edits across tabs. Never hold the lock during a
  // network request, and re-read consent before a direct browser fetch.
  async function withRecord(action) {
    if (!readRecord || !nav?.locks) failure('storage');
    return nav.locks.request(lockName,async()=>{
      try { adopt(await readRecord()); }
      catch { stored=null; failure('storage'); }
      return action();
    });
  }
  async function commit(conf) {
    const raw=conf ? JSON.stringify(conf) : null;
    try { await writeRecord(raw); } catch { failure('storage'); }
    stored=conf;
    channel?.postMessage('changed');
  }
  async function reload() {
    try { await withRecord(()=>{}); } catch { stored=null; cancel(); }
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
        refresh=documentRequest(conf,null).then(hosts=>withRecord(async()=>{
          const latest=current();
          if (latest.origin!==conf.origin || latest.key!==conf.key) failure('cancel');
          if (JSON.stringify(latest.hosts)!==JSON.stringify(hosts))
            await saveGrants({...latest,hosts},grants(latest).filter(g=>hosts.includes(g.host)));
        })).finally(()=>{refresh=null;});
      }
      if (refresh) await refresh;
      if (signal.aborted) failure('cancel');
      const latest=current();
      if (latest.origin!==conf.origin || latest.key!==conf.key) failure('cancel');
      return checkedUrl(url,latest.hosts);
    }
  }
  // Keep browser grants with the local pairing. The ID export reads only
  // origin and key. The sandbox never receives this record or the grant.
  function grants(conf) {
    if (!Array.isArray(conf.direct)) return [];
    return conf.direct.filter(g => typeof g?.id==='string' && g.id &&
      conf.hosts.includes(g.host) && typeof g.code==='string' && /^[a-f0-9]{64}$/.test(g.code));
  }
  function connectionInfo(conf,missing) {
    const direct=grants(conf).map(({id,host})=>({id,host}));
    return {origin:conf.origin,hosts:conf.hosts,...(missing.length?{missing}:{}),
      ...(direct.length?{direct}:{})};
  }
  function saveGrants(conf,direct) {
    const next={...conf};
    if (direct.length) next.direct=direct;
    else delete next.direct;
    return commit(next);
  }
  async function revokeDirect(id,host) {
    if (!id) failure('cancel');
    const conf=current(), saved=grants(conf);
    const next=saved.filter(g=>g.id!==id || (host && g.host!==host));
    if (next.length!==saved.length) await saveGrants(conf,next);
    if (!host) approvals.delete(id);
    else approvals.get(id)?.delete(host);
    if (!host || offers.get(id)?.host===host) offers.delete(id);
  }
  async function directStreamDocument(conf, destination, signal, stream) {
    const url = new URL(destination);
    const host = url.hostname;
    if (url.search || !stream?.id || signal.aborted) failure('upstream403');
    // A replacement script must ask again, even if the addon ID is reused.
    const {id,script,base,search}=stream.cmd;
    stream.code ??= hex(await crypto.subtle.digest('SHA-256',enc.encode(JSON.stringify([script,base,search]))));
    const code=stream.code;
    const latest=await withRecord(current);
    if (signal.aborted || latest.origin!==conf.origin || latest.key!==conf.key) failure('cancel');
    checkedUrl(destination, latest.hosts);
    if (approvals.get(id)?.get(host)!==code &&
        !grants(latest).some(g=>g.id===id && g.host===host && g.code===code)) {
      throw Object.assign(new Error('upstream403'), {directHost:host,code});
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
      for (const field of Object.values(group).slice(0,128)) {
        if (typeof field!=='string' || field.length>4096) continue;
        const value=field.trim();
        if (value.startsWith('https://') && stream.media.size<128) stream.media.add(value);
      }
    }
  }
  // Some addons return media in the episode list and perform no further
  // fetch when a user selects an episode. Retain exact URLs from the paired
  // Worker's JSON only, never from the addon's opaque episode payload.
  function collectEpisodeMedia(playlist,body,source) {
    if (typeof body!=='string') {
      if (!isJson(body)) return;
      body=decode(body);
    }
    const {urls}=playlist;
    // A long series can have two files per episode. Bound both the number
    // of entries and their combined size across all documents of this job.
    const full=()=>urls.size>=4096 || playlist.remaining<=0;
    function add(value) {
      if (full() || value.length>playlist.remaining || urls.has(value)) return;
      playlist.remaining-=value.length;
      urls.add(value);
    }
    if (!/^\s*[\[{]/.test(body)) return;
    let doc;
    try {doc=JSON.parse(body);} catch {return;}
    let left=40000;
    function record(raw,field) {
      if (raw.length>4096 || full()) return;
      try {
        const url=new URL(raw,source);
        const media=/\.(?:m3u8|mp4|webm)$/i.test(url.pathname) ||
          /^(?:hd|std|hls_(?:480|720|1080))$/.test(field);
        if (url.href.length<=4096 && media &&
            checkedUrl(url.href,[url.hostname])===url.href) add(url.href);
      } catch { /* Ignore unrelated fields. */ }
    }
    // Legacy playlists can advertise ordinary MP4 files over HTTP. Keep
    // the *original* for exact matching only. No insecure request is made.
    function recordLegacyFile(raw) {
      if (raw.length>4095) return;
      try {
        const secure='https:'+raw.slice(5);
        const url=new URL(secure);
        if (/\.mp4$/i.test(url.pathname) &&
            checkedUrl(secure,[url.hostname])===secure) add(raw);
      } catch { /* Ignore non-public or malformed URLs. */ }
    }
    function visit(node,depth,field) {
      if (--left<0 || depth>16 || full()) return;
      if (typeof node==='string') {
        node=node.trim();
        if (node.startsWith('https://')) record(node,field);
        else if (node.startsWith('http://')) recordLegacyFile(node);
        // A playlist file field can bundle several labelled, relative paths.
        else if (field==='file' && node.length<=16384 && node.startsWith('[')) {
          for (const part of node.split(',',16)) {
            const entry=part.trim().match(/^\[[^\]]{1,32}\]\s*((?:https:\/\/|\/)[^\r\n]+)$/);
            if (entry) record(entry[1]);
          }
        }
      } else if (node && typeof node==='object') {
        for (const key in node) {
          if (left<=0 || full()) break;
          if (Object.hasOwn(node,key)) visit(node[key],depth+1,key);
        }
      }
    }
    visit(doc,0);
  }
  function dropPlaylist(list) {
    clearTimeout(list.timer);
    episodeMedia.delete(list);
  }
  function forgetEpisodes(id) {
    for (const list of episodeMedia) if (!id || list.id===id) dropPlaylist(list);
  }
  function rememberEpisodes(cmd,urls,result) {
    // Two open titles from the same addon must not overwrite each other.
    // An opaque episode ID can only narrow the verified set, never add a URL.
    const source=cmd.args?.[0];
    for (const list of episodeMedia) {
      if (list.id===cmd.id && list.source===source) dropPlaylist(list);
    }
    if (!urls.size) return;
    if (typeof result==='string') {
      try {result=JSON.parse(result);} catch {result=null;}
    }
    const rows=result?.episodes ?? result?.items ?? result;
    const episodes=new Set();
    if (Array.isArray(rows)) {
      for (const row of rows.slice(0,4096)) {
        const href=row?.href ?? row?.url ?? row?.link;
        if (typeof href==='string' && href.trim()) episodes.add(href.trim());
      }
    }
    if (episodeMedia.size>=12) dropPlaylist(episodeMedia.values().next().value);
    const ttl=30*60*1000;
    const list={id:cmd.id,source,script:cmd.script,base:cmd.base,search:cmd.search,
      urls,episodes,expires:Date.now()+ttl};
    list.timer=setTimeout(()=>dropPlaylist(list),ttl);
    episodeMedia.add(list);
  }
  function playlistUrls(cmd) {
    const href=cmd.args?.[0];
    let match;
    for (const list of episodeMedia) {
      if (list.expires<=Date.now() || list.id!==cmd.id || list.script!==cmd.script ||
          list.base!==cmd.base || list.search!==cmd.search) continue;
      if (href && list.episodes.size && !list.episodes.has(href)) continue;
      match=list.urls;
    }
    return match;
  }
  function emptyStreams(value) {
    if (typeof value==='string') {
      if (!value.trim()) return true;
      try {value=JSON.parse(value);} catch {return false;}
    }
    const items=value?.streams ?? value?.sources ?? value;
    return items==null || (Array.isArray(items) && !items.length);
  }
  function collectPlayerLinks(stream,doc) {
    if (!doc?.links || typeof doc.links!=='object') return;
    for (const group of Object.values(doc.links).slice(0,128)) {
      const src=Array.isArray(group) && group[0]?.src;
      if (typeof src==='string' && src.length<=5500 && stream.links.size<128)
        stream.links.add(src.replace(/=+$/,''));
    }
  }
  function playerWire(value) {
    // The player rotates letters in the base64 alphabet by eight.
    return btoa(value).replace(/=+$/,'').replace(/[A-Za-z]/g,c=>{
      const n=c.charCodeAt(0), base=n>90?97:65;
      return String.fromCharCode(base+(n-base+8)%26);
    });
  }
  // Some HLS modules remove optional flags. Compare raw query fields, keeping
  // signatures and their order byte-for-byte. Play only the original URL.
  function withoutVideoFlags(url) {
    const q=url.indexOf('?');
    if (q<0) return url;
    const fields=url.slice(q+1).split('&').filter(part=>
      !/^(?:isWithVideoAds(?:Always)?|withVideoAds|videoAds|ads?)(?:=|$)/i.test(part));
    return url.slice(0,q)+(fields.length?'?'+fields.join('&'):'');
  }
  // Match a module's proposed HLS URL to the exact wire representation in
  // this operation's signed form response. Never invent or fetch a media URL.
  function confirmPlayerMedia(stream,input) {
    if (!stream) return input;
    const known=playlistUrls(stream.cmd);
    if (!stream.links.size && !known) return input;
    let result=input, restored=false;
    const originals=new Map();
    if (known) {
      for (const raw of known) {
        if (raw.startsWith('http://')) continue;
        const path=raw.split('?',1)[0];
        if (!originals.has(path)) originals.set(path,[]);
        originals.get(path).push(raw);
      }
    }
    if (typeof result==='string') {
      try {result=JSON.parse(result);} catch {return input;}
    }
    const entries=result?.streams ?? result?.sources ?? result;
    for (const item of (Array.isArray(entries)?entries:[entries]).slice(0,128)) {
      for (const key of ['streamUrl','url','file','src','url4k','url2k','url1080','url720','url480','url360','url240','url144']) {
        let value=item?.[key];
        if (typeof value!=='string' || value.length>4096) continue;
        // A module may have dropped trailing query fields. Use only a
        // unique complete URL supplied by the episode document itself.
        const query=value.indexOf('?');
        if (known && !known.has(value)) {
          const path=query<0?value:value.slice(0,query);
          const variants=originals.get(path);
          const matches=variants?.filter(raw=>
            (query>0 && query<value.length-1 && raw.startsWith(value+'&')) ||
            (/\.m3u8$/i.test(path) && withoutVideoFlags(raw)===value));
          if (matches?.length===1) {
            value=item[key]=matches[0];
            restored=true;
          }
        }
        if (known?.has(value) && stream.media.size<128) {
          if (value.startsWith('http://')) {
            value=item[key]='https:'+value.slice(5);
            restored=true;
          }
          stream.media.add(value);
        }
        if (!stream.links.size || !/^https:\/\/[!-~]+$/.test(value)) continue;
        try {
          const url=new URL(value);
          if (!/\.m3u8$/i.test(url.pathname) || checkedUrl(value,[url.hostname])!==value) continue;
        } catch {continue;}
        // A module may resolve //host/... to HTTPS. Match the entire response
        // including the query, never just its path or an unsigned variant.
        if (stream.links.has(playerWire(value)) || stream.links.has(playerWire(value.slice(6)))) {
          if (stream.media.size<128) stream.media.add(value);
        }
      }
    }
    return restored && typeof input==='string' ? JSON.stringify(result) : input;
  }
  async function request(conf, url, signal, method='GET', payload, moduleRequest=false, stream, page, image=false) {
    if (method!=='GET' && method!=='POST') failure('method');
    if (method==='POST' && (typeof payload!=='string'||!payload||payload.length>4096)) failure('limit');
    const destination=url===null ? null : await checkedTarget(conf,url,signal);
    const saved=renderedTitle;
    if (method==='GET' && page && saved && saved.url===destination &&
        saved.expires>Date.now() && saved.id===page.cmd.id && saved.script===page.cmd.script &&
        saved.origin===conf.origin && saved.key===conf.key) {
      page.url=destination;
      return {body:saved.body,status:200};
    }
    const title=method==='POST' && page?.url && new URL(page.url).origin===new URL(destination).origin
      ?page.url:undefined;
    const address = conf.origin+'/v1/sora';
    const nonce = hex(crypto.getRandomValues(new Uint8Array(16)));
    const body = JSON.stringify({time:Date.now(),nonce,...(url===null ? {action:'ping'} :
      {action:image?'image':method==='POST'?'post':'get',url:destination,
        ...(method==='POST'?{body:payload,title}:image?{}:{raw:true})})});
    if (enc.encode(body).byteLength>8192) failure('limit');
    const signature = await sign(conf.key,address+'\n'+body);
    const response = await fetch(address,{
      method:'POST',credentials:'omit',redirect:'error',referrerPolicy:'no-referrer',cache:'no-store',
      signal, headers:{'Content-Type':'application/json','X-Sora-Signature':signature},body,
    });
    if (image && response.ok) {
      const mime=response.headers.get('content-type')?.split(';')[0].trim().toLowerCase();
      const limit=12*1024*1024;
      if (!response.body || !/^image\/(?:jpeg|png|gif|webp|avif)$/.test(mime) ||
          Number(response.headers.get('content-length'))>limit) failure('type');
      const bytes=await readBytes(response,limit);
      const currentPair=await withRecord(current);
      if(signal.aborted || conf.key!==currentPair.key || conf.origin!==currentPair.origin) failure('cancel');
      return {bytes,mime};
    }
    if (method==='GET' && destination && response.ok && response.body &&
        response.headers.get('content-type')==='application/octet-stream') {
      const bytes=await readBytes(response,maxDocument);
      if (stream && isJson(bytes)) {
        try {collectMedia(stream,JSON.parse(decode(bytes)));} catch { /* Not a document with media. */ }
      }
      // Preserve the approved document's original bytes for either VM view.
      // TextDecoder otherwise strips a BOM and replaces invalid UTF-8.
      return {bytes,status:200};
    }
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
      if (title && data?.error==='browserLimit') page.form=destination;
      if (method==='POST' && data?.error==='format') failure('update');
      // Workers deployed before long lists were supported report no maximum.
      if (method==='GET' && url!==null && data?.error==='limit' && !data.max) failure('updateLimit');
      failure(data?.error || 'network');
    }
    if(url===null) {
      if (data.version!==1 || !Array.isArray(data.hosts) || !data.hosts.length ||
          data.proof!==await sign(conf.key,'paired\n'+signature)) failure('pairing');
      return data.hosts;
    }
    if(typeof data.body!=='string'||data.body.length>2097152) failure('response');
    if (page && data.status===200 && !signal.aborted) {
      if (method==='GET' && data.rendered==='title') {
        page.url=destination;
        forgetTitle();
        const ttl=90000;
        renderedTitle={id:page.cmd.id,script:page.cmd.script,origin:conf.origin,key:conf.key,
          url:destination,body:data.body,expires:Date.now()+ttl,timer:setTimeout(forgetTitle,ttl)};
      } else if (title && data.rendered==='form') {
        page.form=destination;
      }
    }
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
      if(!id || renderedTitle?.id===id) forgetTitle();
      if(id) {offers.delete(id);approvals.delete(id);forgetEpisodes(id);}
      else {
        offers.clear();
        approvals.clear();
        forgetEpisodes();
        missingHosts.clear();
      }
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
    const worker=new Worker(new URL('legacy-web/sandbox.js',document.baseURI),{type:'module'});
    const abort=new AbortController();
    try {
      return await new Promise((resolve,reject)=>{
        const stop=code=>reject(new Error(code));
        const timer=setTimeout(()=>stop('timeout'),remaining);
        active.set(worker,{stop,id:cmd.id,search:cmd.action==='search',timer});
        worker.onerror=()=>stop('sandbox');
        const stream=cmd.action==='streams'?{id:cmd.id,cmd,media:new Set(),links:new Set()}:null;
        const episodes=cmd.action==='episodes' && cmd.id
          ? {urls:new Set(),remaining:2*1024*1024}:null;
        const page=cmd.id && ['details','episodes','streams'].includes(cmd.action)?{cmd}:null;
        const deniedPosts=new Set();
        let pendingError;
        const reportFailure=()=>{
          if (pendingError.directHost) offers.set(cmd.id,{host:pendingError.directHost,code:pendingError.code,conf});
          reject(pendingError);
        };
        const maxCalls=lists.has(cmd.action)?40:12;
        let calls=0, received=0, playerUrl, lookups=0, busy=false, lastFailure=0;
        worker.onmessage=async ({data})=>{
          if (abort.signal.aborted) return;
          if (data.type==='done') {
            if (pendingError && emptyStreams(data.value)) return reportFailure();
            if (episodes) rememberEpisodes(cmd,episodes.urls,data.value);
            if (lastFailure && emptyStreams(data.value)) return stop(lastFailure===520?'upstream520':'upstream');
            const value=confirmPlayerMedia(stream,data.value);
            return resolve({value,media:stream?.media.size?[...stream.media]:undefined});
          }
          if (data.type==='error' && pendingError) return reportFailure();
          if (data.type==='error' && lastFailure===520 && data.code!=='method') return stop('upstream520');
          if (data.type==='error') return stop(['method','limit'].includes(data.code)?data.code:'module');
          if (data.type!=='get' || busy || typeof data.url!=='string') return stop('module');
          // A rendered lookup consumes a Browser Run request. Don't spend
          // the account quota on extra voices during the same resolution.
          if (data.method==='POST' && page?.form===data.url) {
            worker.postMessage({body:'',status:429});
            return;
          }
          if (data.method==='POST' && deniedPosts.has(data.url)) {
            worker.postMessage({body:'',status:403});
            return;
          }
          // Only repeat POSTs to an endpoint already confirmed by our
          // paired Worker qualify for the separate player budget.
          const lookup=stream && data.method==='POST' && data.url===playerUrl;
          if (lookup ? ++lookups>12 : ++calls>maxCalls) {
            worker.postMessage({body:'',status:429});
            return;
          }
          busy=true;
          try {
            const result=await request(conf,data.url,abort.signal,data.method,data.body,true,stream,page);
            const {bytes}=result;
            received+=(bytes??result.body).length;
            if (received>maxDocuments) failure('limit');
            if (episodes && result.status===200) collectEpisodeMedia(episodes,bytes??result.body,data.url);
            if (!playerUrl && stream && result.player===true) {
              playerUrl=data.url;
              calls--;
              lookups++;
            }
            lastFailure=result.status>=400?result.status:0;
            if (bytes) worker.postMessage(result,[bytes.buffer]);
            else worker.postMessage(result);
          }
          catch (e) {
            // Let the module finish trying alternatives. A failed document
            // never grants access, nor triggers an automatic direct fetch.
            if (abort.signal.aborted) return;
            if (e.message==='host' && e.host && missingHosts.size<16) missingHosts.add(e.host);
            if (!stream || !['upstream403','direct','host','post','redirect','type','upstream','browserLimit'].includes(e.message)) {
              return reject(e);
            }
            if (!pendingError || (e.directHost && !pendingError.directHost)) pendingError=e;
            if (e.message==='post') deniedPosts.add(data.url);
            worker.postMessage({body:'',status:403,
              blockedRead:!!e.directHost || e.message==='host'});
          }
          finally {busy=false;}
        };
        if (cmd.document) worker.postMessage(cmd,[cmd.document.buffer]);
        else worker.postMessage(cmd);
      });
    } finally {
      clearTimeout(active.get(worker)?.timer);
      worker.terminate();
      active.delete(worker);
      abort.abort();
      pump();
    }
  }
  const errors = new Set(['endpoint','storage','host','pairing','clock','setup','offline','cancel','limit','updateLimit',
    'network','direct','browserLimit','upstream','upstream403','upstream520','module','method','post','update','url','busy','timeout','sandbox','redirect','type']);
  window.miruLegacyJs = Object.freeze({
    async initialize(read,write) {
      if (readRecord) return;
      readRecord=read;
      writeRecord=write;
      try {
        if (typeof BroadcastChannel==='function') {
          channel=new BroadcastChannel(lockName);
          channel.onmessage=reload;
        }
      } catch { /* The storage lock and focus refresh still work. */ }
      window.addEventListener('pageshow',reload);
      window.addEventListener('focus',reload);
      await reload();
    },
    // This binary channel is available to the reader only, never to a module VM.
    async readerImage(url,signal) {
      return request(current(),url,signal,'GET',undefined,false,null,null,true);
    },
    cancel(id,searchOnly=false) {
      cancel(id,searchOnly);
      // Explicit disable, removal or replacement of an individual addon.
      // Global runtime teardown also runs on startup and must not erase consent.
      if (id && !searchOnly) {
        return withRecord(()=>revokeDirect(id)).catch(()=>{});
      }
    },
    status() {
      try {
        const conf=current();
        const missing=[...missingHosts].filter(h=>!conf.hosts.includes(h));
        return JSON.stringify(connectionInfo(conf,missing));
      }
      catch { return '{}'; }
    },
    async call(operation, json) {
      try {
        const cmd = JSON.parse(json);
        let value;
        switch(operation) {
          case 'connect': {
            let origin;
            try {origin=endpoint(cmd.origin);} catch {failure('endpoint');}
            let key=cmd.key;
            const previous=await withRecord(()=>stored);
            if (!key && previous?.origin===origin) key=previous.key;
            if (!/^[a-f0-9]{64}$/.test(key)) failure('pairing');
            const hosts=await documentRequest({origin,key},null);
            const missing=!cmd.key?[...missingHosts].filter(h=>!hosts.includes(h)):[];
            cancel();
            for (const host of missing) missingHosts.add(host);
            const conf={origin,key,hosts};
            await withRecord(async()=>{
              if (previous?.origin!==stored?.origin || previous?.key!==stored?.key) failure('cancel');
              const same=stored?.origin===origin && stored.key===key;
              await saveGrants(conf,same?grants(stored).filter(g=>hosts.includes(g.host)):[]);
              value=connectionInfo(stored,missing);
            });
            break;
          }
          case 'disconnect': cancel();await withRecord(()=>commit(null));break;
          case 'get': {
            const {bytes,body}=await documentRequest(await withRecord(current),cmd.url);
            value=bytes?decode(bytes):body;
            break;
          }
          case 'allowDirect': {
            await withRecord(async()=>{
              const {id,host}=cmd, offer=offers.get(id), conf=current();
              if (!id || !host || offer?.host!==host || !conf.hosts.includes(host) ||
                  offer.conf.origin!==conf.origin || offer.conf.key!==conf.key) failure('cancel');
              offers.delete(id);
              if (cmd.remember===true) {
                const next=grants(conf).filter(g=>g.id!==id || g.host!==host);
                next.push({id,host,code:offer.code});
                await saveGrants(conf,next);
              } else {
                if (!approvals.has(id)) approvals.set(id,new Map());
                approvals.get(id).set(host,offer.code);
              }
            });
            value=true;
            break;
          }
          case 'revokeDirect':
            if (!cmd.host) failure('cancel');
            await withRecord(()=>revokeDirect(cmd.id,cmd.host));
            value=true;
            break;
          case 'run': {
            // An older module receives the page itself. Hand it to the VM
            // directly, the app has no use for a copy of a long list.
            if (cmd.document) {
              const {bytes,body}=await documentRequest(await withRecord(current),cmd.document);
              cmd.document=bytes??enc.encode(body);
            }
            return JSON.stringify(await run(cmd));
          }
          default: failure('module');
        }
        return JSON.stringify({value});
      } catch(e) {
        const error=errors.has(e?.message)?e.message:'network';
        if (error==='host' && e.host && missingHosts.size<16) missingHosts.add(e.host);
        return JSON.stringify({error,host:error==='host'?e.host:undefined,directHost:error==='upstream403'?e.directHost:undefined});
      }
    },
  });
})();
