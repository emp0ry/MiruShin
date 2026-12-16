// This is a public VAPID application key. The signing key lives only in the push Worker.
(() => {
  'use strict';
  const publicKey = 'BDa7OOgw3A9-xo0AwDadh6dblJwV8ySekI-MFJ5VL3T5pb9BQlfKrTO_jSo1E-7puqk7kMOPV6XVxmj-gnszAr4';
  const service = 'https://mirushin-airing-push.emp0ry.workers.dev/v1/schedule';
  const key = 'mirushin.airing.viewer.v1';
  const scope = new URL('./',document.baseURI).href;
  const locked = fn => navigator.locks.request('mirushin-airing',fn);
  let registration, preparing;

  function status() {
    try {
      const ios = /iPhone|iPad|iPod/.test(navigator.userAgent) ||
        (navigator.platform === 'MacIntel' && navigator.maxTouchPoints>1);
      if (ios && !navigator.standalone && !matchMedia('(display-mode: standalone)').matches)
        return 'install';
      if (!isSecureContext || !navigator.serviceWorker || !navigator.locks || !window.indexedDB ||
          !window.Notification || !window.PushManager || !window.airingStore) return 'unavailable';
      if (Notification.permission === 'denied') return 'denied';
      return localStorage.getItem(key) && Notification.permission === 'granted' ? 'on' : 'off';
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
  function subscribe(reg) {
    const base64 = publicKey.replaceAll('-','+').replaceAll('_','/');
    const applicationServerKey = Uint8Array.from(atob(base64), c=>c.charCodeAt(0));
    return reg.pushManager.subscribe({userVisibleOnly:true,applicationServerKey});
  }
  async function send(endpoint, times) {
    const controller = new AbortController();
    const timer = setTimeout(()=>controller.abort(),12000);
    try {
      const result = await fetch(service,{
        method:'POST', credentials:'omit', referrerPolicy:'no-referrer', redirect:'error',
        headers:{'Content-Type':'application/json'}, signal:controller.signal,
        body:JSON.stringify({endpoint,times}),
      });
      if (!result.ok) throw new Error('schedule');
    } finally { clearTimeout(timer); }
  }

  async function clear() {
    localStorage.removeItem(key);
    const reg = await navigator.serviceWorker.getRegistration(scope);
    await airingStore(()=>null).catch(()=>{});
    if (!reg || reg.scope !== scope) return;
    const sub = await reg.pushManager.getSubscription();
    if (sub) {
      // Revocation must work even offline. A stale remote queue expires on
      // a rejected push or at its last scheduled time.
      await Promise.all([sub.unsubscribe(),send(sub.endpoint,[]).catch(()=>{})]);
    }
    for (const notice of await reg.getNotifications()) notice.close();
  }

  async function enable(viewer) {
    // Subscribe in the click handler. On first load start the permission
    // request immediately if the service worker is still activating.
    const request = registration ? subscribe(registration) : Notification.requestPermission();
    const answer = await request;
    if (typeof answer === 'string' && answer !== 'granted') return status();
    const sub = typeof answer === 'string' ? await subscribe(await prepare()) : answer;
    return locked(async () => {
      try {
        await send(sub.endpoint,[]);
        await airingStore(()=>null);
        localStorage.setItem(key,viewer);
        return status();
      } catch (error) {
        await sub.unsubscribe().catch(()=>{});
        throw error;
      }
    });
  }

  async function schedule(viewer, data) {
    if (localStorage.getItem(key)!==viewer || status()!=='on') return status();
    const reg = await prepare();
    const sub = await reg.pushManager.getSubscription() || await subscribe(reg);
    const now = Date.now();
    // Coalesce simultaneous premieres. Keep the short period around a due
    // push locally, even if the refreshed library already has the next episode.
    const next = await airingStore(old => {
      const due = (old?.items || []).filter(item=>item.at<=now && item.at>now-6*3600000);
      const items = data.items.filter(item=>item.at>now && item.at<=now+31*86400000);
      return {items:[...due,...items],lang:data.lang};
    });
    const times = [...new Set(next.items.map(item=>item.at).filter(at=>at>now))];
    await send(sub.endpoint,times);
    return 'on';
  }

  window.miruAiring = Object.freeze({
    status,
    viewer() { try { return localStorage.getItem(key) || ''; } catch { return ''; } },
    async call(action, viewer, payload) {
      try {
        if (action==='prepare') { await prepare(); return status(); }
        if (action==='enable') return await enable(viewer);
        return await locked(async () => {
          if (action==='sync') return schedule(viewer, JSON.parse(payload));
          if (action==='disable' && localStorage.getItem(key)===viewer) await clear();
          return status();
        });
      } catch { return status()==='denied' ? 'denied' : 'failed'; }
    },
  });
})();
