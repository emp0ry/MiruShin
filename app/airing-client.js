(() => {
  'use strict';
  const pairing = 'mirushin.airing.connection.v1';
  const hex = buffer => Array.from(new Uint8Array(buffer),b=>b.toString(16).padStart(2,'0')).join('');
  const randomId = () => hex(crypto.getRandomValues(new Uint8Array(16)));
  const utf8 = text => new TextEncoder().encode(text);
  const validKey = value => typeof value==='string' && /^[a-f0-9]{64}$/.test(value);
  function address(input) {
    const url = new URL(input);
    const label = '[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?';
    if (url.protocol!=='https:' || url.port || url.username || url.password ||
        url.pathname!=='/' || url.search || url.hash || /[\s\\@?#]/.test(input) ||
        !new RegExp('^'+label+'[.]'+label+'[.]workers[.]dev$').test(url.hostname))
      throw new Error('address');
    return url.origin;
  }
  const key = 'mirushin.airing.viewer.v1';
  // Synchronous UI and the subscribe gesture use the last committed snapshot.
  // Reload under the cross-tab lock before every operation, including ID export.
  let saved = null, legacyViewer = '';
  const current = () => saved;
  const viewerId = () => saved?.viewer || legacyViewer;
  function checked(conf) {
    if (!conf || !validKey(conf.key) || !/^[a-f0-9]{32}$/.test(conf.device) ||
        !/^[a-zA-Z0-9_-]{87}$/.test(conf.publicKey) || address(conf.origin)!==conf.origin)
      throw new Error('storage');
    return conf;
  }
  async function save(conf, active) {
    // Check account consent inside the IndexedDB transaction as well.
    let cancelled = false;
    const next = await airingConnection(previous => {
      if (active && !active()) { cancelled = true; return previous; }
      return conf;
    });
    if (cancelled) return false;
    saved = next || null;
    legacyViewer = '';
    return true;
  }
  async function load() {
    const record = await airingConnection();
    if (record) {
      saved = checked(record);
      legacyViewer = '';
      return;
    }
    saved = null;
    legacyViewer = '';
    let raw;
    try {
      legacyViewer = localStorage.getItem(key) || '';
      raw = localStorage.getItem(pairing);
    } catch { return; }
    if (!raw) return;
    let old;
    try { old = checked(JSON.parse(raw)); } catch { return; }
    // Preserve the same device and its opt-in. Keep the original if the
    // IndexedDB commit fails, and never reset a live browser subscription.
    await save({...old,viewer:legacyViewer});
    localStorage.removeItem(pairing);
    localStorage.removeItem(key);
  }
  const scope = new URL('./',document.baseURI).href;
  const locked = fn => navigator.locks.request('mirushin-airing',async () => {
    await load();
    return fn();
  });
  let registration, preparing;

  function status() {
    try {
      const ios = /iPhone|iPad|iPod/.test(navigator.userAgent) ||
        (navigator.platform === 'MacIntel' && navigator.maxTouchPoints>1);
      if (ios && !navigator.standalone && !matchMedia('(display-mode: standalone)').matches)
        return 'install';
      if (!isSecureContext || !navigator.serviceWorker || !navigator.locks || !window.indexedDB ||
          !window.crypto?.subtle || !window.Notification || !window.PushManager || !window.airingStore) return 'unavailable';
      if (!current()) return 'unpaired';
      if (Notification.permission === 'denied') return 'denied';
      return viewerId() && Notification.permission === 'granted' ? 'on' : 'off';
    } catch { return 'unavailable'; }
  }

  function prepare() {
    if (!preparing) preparing = (async () => {
      const reg = await navigator.serviceWorker.register(new URL('airing-worker.js',scope),{scope});
      registration = reg.active ? reg : await navigator.serviceWorker.ready;
      return registration;
    })().catch(error => { preparing = undefined; throw error; });
    return preparing;
  }
  function subscribe(reg, {publicKey}) {
    const base64 = publicKey.replaceAll('-','+').replaceAll('_','/');
    const applicationServerKey = Uint8Array.from(atob(base64), c=>c.charCodeAt(0));
    return reg.pushManager.subscribe({userVisibleOnly:true,applicationServerKey});
  }
  async function send(conf, action, data={}, rollback=false) {
    const url = conf.origin+'/v1/'+action;
    // The browser lock covers all tabs. Keep updates ordered across reloads too.
    const lastTime = Math.max(Date.now(),(conf.updated || 0)+1);
    if (!rollback && (action==='schedule' || action==='cancel')) {
      await save({...conf,updated:lastTime});
    }
    const body = JSON.stringify({device:conf.device,time:lastTime,nonce:randomId(),...data});
    const hmac = await crypto.subtle.importKey('raw',utf8(conf.key),
      {name:'HMAC',hash:'SHA-256'},false,['sign','verify']);
    const signature = hex(await crypto.subtle.sign('HMAC',hmac,utf8('POST\n'+url+'\n'+body)));
    const controller = new AbortController();
    const timer = setTimeout(()=>controller.abort(),12000);
    try {
      const result = await fetch(url,{
        method:'POST', credentials:'omit', referrerPolicy:'no-referrer', redirect:'error',
        headers:{'Content-Type':'application/json','X-Push-Signature':signature},
        signal:controller.signal,body,
      });
      if (!result.ok) {
        if (result.status===401) throw new Error('key');
        if (result.status===429) throw new Error('limited');
        if (result.status===422) throw new Error('inbox');
        throw new Error('worker');
      }
      if (action!=='pair') return;
      const {publicKey,proof} = await result.json();
      if (!validKey(proof) || !/^[a-zA-Z0-9_-]{87}$/.test(publicKey) ||
          !await crypto.subtle.verify('HMAC',hmac,Uint8Array.from(proof.match(/../g),b=>parseInt(b,16)),
            utf8('paired\n'+signature+'\n'+publicKey))) throw new Error('key');
      return publicKey;
    } finally { clearTimeout(timer); }
  }

  async function connect(input, active) {
    if (active && !active()) return 'failed';
    const old = current();
    let origin;
    try { origin = address(input.address); } catch { return 'address'; }
    const same = old?.origin===origin;
    const secret = input.key || (!active && same && old.key);
    if (!validKey(secret)) return 'key';
    const conf = {origin,key:secret,device:same ? old.device : randomId(),updated:same ? old.updated : 0};
    try { conf.publicKey = await send(conf,'pair'); }
    catch (error) {
      if (error.message==='key' || error.message==='limited') return error.message;
      return 'network';
    }
    // Verify before replacing any connection. Check consent again after each
    // asynchronous step, as the account or sync enrollment may have changed.
    if (active && !active()) return 'failed';
    const replacing = !same || old.publicKey!==conf.publicKey;
    const legacy = !!legacyViewer;
    if (replacing && (old || legacy)) {
      try { await clearLocal(); } catch { return 'subscription'; }
    }
    if (active && !active()) return 'failed';
    conf.viewer = replacing ? '' : old.viewer;
    if (!replacing && old.events) conf.events = old.events;
    try {
      if (!await save(conf,active)) return 'failed';
    } catch { return 'storage'; }
    if (legacy) localStorage.removeItem(key);
    // Do not disconnect a recreated Worker at the same address.
    if (old && !same) await send(old,'disconnect').catch(()=>{});
    return active ? 'restored' : status();
  }

  async function clear(disconnect=false) {
    const conf = current() && {...current(),viewer:''};
    if (conf) delete conf.events;
    if (legacyViewer) localStorage.removeItem(key);
    await save(disconnect ? null : conf);
    // The device ID lets us cancel even if the browser has already discarded
    // its subscription. Revoke locally even when the Worker is unreachable.
    const remote = conf && send(conf,disconnect ? 'disconnect' : 'cancel').catch(()=>{});
    await Promise.all([remote,clearLocal()]);
  }

  async function clearLocal() {
    await airingStore(()=>null).catch(()=>{});
    const reg = await navigator.serviceWorker.getRegistration(scope);
    if (!reg || reg.scope !== scope) return;
    const sub = await reg.pushManager.getSubscription();
    if (sub) await sub.unsubscribe();
    // Listing displayed notifications can be denied even after revocation.
    // It is cosmetic and must not invalidate a verified pairing.
    try {
      for (const notice of await reg.getNotifications?.() || []) notice.close();
    } catch { /* The browser controls access to notification history. */ }
  }

  async function enable(viewer) {
    const conf = current();
    if (!conf) return status();
    // Subscribe in the click handler. On first load start the permission
    // request immediately if the service worker is still activating.
    const request = registration ? subscribe(registration,conf) : Notification.requestPermission();
    const answer = await request;
    if (typeof answer === 'string' && answer !== 'granted') return status();
    const sub = typeof answer === 'string' ? await subscribe(await prepare(),conf) : answer;
    return locked(async () => {
      try {
        const active = current();
        if (active?.device!==conf.device || active.publicKey!==conf.publicKey) throw new Error('changed');
        await send(active,'schedule',{endpoint:sub.endpoint,times:[]});
        await airingStore(()=>null);
        const next = {...current(),viewer};
        delete next.events;
        await save(next);
        return status();
      } catch (error) {
        await sub.unsubscribe().catch(()=>{});
        throw error;
      }
    });
  }

  async function schedule(viewer, data, changeEvents=false) {
    if (viewerId()!==viewer || status()!=='on') return status();
    const conf = current();
    const reg = await prepare();
    const sub = await reg.pushManager.getSubscription() || await subscribe(reg,conf);
    const now = Date.now();
    const events = changeEvents ? (data.types.length ? data : null) : conf.events;
    const inbox = events ? {viewer:Number(viewer),types:events.types} : null;
    if (changeEvents) {
      const previous = await airingStore(old=>old);
      const times = [...new Set((previous?.items || []).map(item=>item.at).filter(at=>at>now))];
      await send(conf,'schedule',{endpoint:sub.endpoint,times,...(inbox ? {inbox} : {})});
      const next = {...current(),events};
      if (!events) delete next.events;
      try {
        await airingStore(old=>({...old,items:old?.items || [],lang:data.lang,inbox:events?.label}));
        await save(next);
      } catch (error) {
        // If IndexedDB failed after registration, undo the change without
        // requiring another local write. The next sync also restores it.
        const prior = conf.events ? {inbox:{viewer:Number(viewer),types:conf.events.types}} : {};
        await send(current(),'schedule',{endpoint:sub.endpoint,times,...prior},true).catch(()=>{});
        await airingStore(old=>old && {...old,lang:previous?.lang,inbox:previous?.inbox}).catch(()=>{});
        throw error;
      }
      return 'on';
    }
    // Coalesce simultaneous premieres. Keep the short period around a due
    // push locally, even if the refreshed library already has the next episode.
    const next = await airingStore(old => {
      const due = data.off ? [] : (old?.items || []).filter(item=>item.at<=now && item.at>now-6*3600000);
      const items = data.items.filter(item=>item.at>now && item.at<=now+31*86400000);
      // Reminders are rounded up to a minute, so the library can move on to the
      // next episode first. Do not drop one which is about to be delivered.
      const soon = data.off ? [] : (old?.items || []).filter(item=>item.at>now && item.at<=now+60000 &&
        !items.some(next=>next.media===item.media && next.episode===item.episode));
      return {items:[...due,...soon,...items],lang:data.lang,...(events ? {inbox:events.label} : {})};
    });
    const times = [...new Set(next.items.map(item=>item.at).filter(at=>at>now))].sort((a,b)=>a-b).slice(0,64);
    try {
      await send(conf,'schedule',{endpoint:sub.endpoint,times,...(inbox ? {inbox} : {})});
    } catch (error) {
      // The Worker rejects the whole schedule when it cannot start the AniList
      // check. Save the episodes without it, then report the failure so the
      // app retries the check.
      if (inbox && error.message==='inbox') await send(current(),'schedule',{endpoint:sub.endpoint,times});
      throw error;
    }
    return 'on';
  }

  window.miruAiring = Object.freeze({
    status,
    address() { return current()?.origin || ''; },
    viewer:viewerId,
    events() { return JSON.stringify(current()?.events?.types || []); },
    async call(action, viewer, payload, active) {
      try {
        if (action==='prepare') { await prepare(); return status(); }
        if (action==='enable') return await enable(viewer);
        return await locked(async () => {
          if (action==='export') {
            const conf = current();
            return conf ? JSON.stringify({origin:conf.origin,key:conf.key}) : '';
          }
          if (action==='restore') {
            if (typeof active!=='function') return 'failed';
            return connect(JSON.parse(payload),active);
          }
          if (action==='connect') return connect(JSON.parse(payload));
          if (action==='disconnect') await clear(true);
          if (action==='sync') return schedule(viewer, JSON.parse(payload));
          if (action==='events') {
            if (!viewer || viewerId()!==viewer || status()!=='on') return 'failed';
            return schedule(viewer, JSON.parse(payload),true);
          }
          if (action==='disable' && viewerId()===viewer) await clear();
          return status();
        });
      } catch {
        if (action==='connect') return 'storage';
        return action==='enable' && status()==='denied' ? 'denied' : 'failed';
      }
    },
  });
})();
