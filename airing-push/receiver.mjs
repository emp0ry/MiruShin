// This installation has a dedicated scope on the personal Worker origin.
// No account session or Worker secret is needed by the browser.
const icon='https://mirushin.emp0ry.com/app/icons/Icon-192.png';
const manifest=JSON.stringify({
  name:'MiruShin Alerts',short_name:'MiruShin',id:'/push/',start_url:'/push/',scope:'/push/',
  display:'standalone',background_color:'#111214',theme_color:'#111214',
  icons:[{src:icon,type:'image/png',sizes:'192x192'},
    {src:icon.replace('192','512'),type:'image/png',sizes:'512x512'}],
});

const page=`<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="theme-color" content="#111214"><title>MiruShin Alerts</title>
<link rel="manifest" href="/push/manifest.webmanifest">
<link rel="apple-touch-icon" href="${icon}">
<style>
:root{color-scheme:dark;font:16px/1.5 system-ui,sans-serif;background:#111214;color:#f5f5f6}
*{box-sizing:border-box}body{display:grid;min-height:100svh;place-items:center;margin:0;padding:20px}
main{width:min(100%,408px);min-width:0}header{display:flex;align-items:center;gap:12px;font-size:20px;font-weight:700}
img{border-radius:12px}h1{font-size:28px;line-height:1.15;margin:32px 0 16px}
p{color:#c1c2ca;margin:12px 0 24px}button,input,a{width:100%;padding:14px;border-radius:12px;
font:inherit;display:block}button,a{background:#a481ff;border:none;color:#100d18;text-align:center;
font-weight:700;text-decoration:none;cursor:pointer;margin-top:12px}button:disabled{opacity:.55}
input{border:1px solid #575762;background:#202125;margin-top:8px}a.web{background:none;color:#bb9fff}
[hidden]{display:none}#status{color:#d4c3ff;font-size:14px}
</style></head><body><main>
<header><img width="42" height="42" src="${icon}" alt="">MiruShin</header>
<h1 id="title">Notifications</h1><p id="help"></p>
<section id="setup" hidden><label><span id="label"></span><input autocomplete="off" id="code" maxlength="32" spellcheck="false" autocapitalize="none"></label>
<button disabled id="enable"></button></section>
<p role="status" id="status"></p>
<section id="open" hidden><a href="mirushin://notifications" id="app"></a>
<a class="web" href="https://mirushin.emp0ry.com/app/#/profile/notifications" id="web"></a></section>
</main><script src="/push/receiver.js"></script></body></html>`;

const setup=String.raw`(function setup() {
  const lang=navigator.language.split('-')[0];
  const tr=(en,ru,ja)=>lang==='ru'?ru:lang==='ja'?ja:en;
  const el=id=>document.getElementById(id);
  document.documentElement.lang=['ru','ja'].includes(lang)?lang:'en';
  el('title').textContent=tr('Notifications','Уведомления','通知');
  el('app').textContent=tr('Open MiruShin','Открыть MiruShin','MiruShin を開く');
  el('web').textContent=tr('Open on the web','Открыть веб-версию','ウェブで開く');
  if (location.pathname==='/push/inbox') {
    el('help').textContent=tr('Check your AniList inbox.','Проверьте уведомления AniList.','AniList の通知を確認してください。');
    el('open').hidden=false;
    return;
  }
  const ios=/iPhone|iPad|iPod/.test(navigator.userAgent) ||
    (navigator.platform==='MacIntel' && navigator.maxTouchPoints>1);
  const code=el('code'), button=el('enable'), status=el('status');
  const initial=location.hash.slice(1);
  history.replaceState(null,'','/push/');
  if (ios && !navigator.standalone && !matchMedia('(display-mode: standalone)').matches) {
    el('help').textContent=tr(
      'In Safari choose Share → Add to Home Screen. Open the new icon, then paste the temporary code from MiruShin.',
      'В Safari выберите «Поделиться» → «На экран Домой». Откройте новый значок и вставьте временный код из MiruShin.',
      'Safari の「共有」→「ホーム画面に追加」を選び、追加したアイコンから開いて MiruShin の一時コードを貼り付けてください。');
    return;
  }
  if (!navigator.serviceWorker || !window.PushManager || !window.Notification) {
    el('help').textContent=tr('Use a browser that supports Web Push.','Откройте в браузере с поддержкой Web Push.','Web Push 対応ブラウザで開いてください。');
    return;
  }
  el('setup').hidden=false;
  el('help').textContent=tr('Allow notifications here, then return to MiruShin to choose events. Keep this site’s data to receive alerts.',
    'Разрешите уведомления и вернитесь в MiruShin, чтобы выбрать события. Для доставки сохраните данные этого сайта.',
    '通知を許可し、MiruShin に戻ってイベントを選んでください。受信するにはサイトデータを保持してください。');
  el('label').textContent=tr('Temporary code from MiruShin','Временный код из MiruShin','MiruShin の一時コード');
  button.textContent=tr('Allow notifications','Разрешить уведомления','通知を許可');
  const error=tr('Check browser permissions or get a new code in MiruShin.','Проверьте разрешения браузера или получите новый код в MiruShin.','ブラウザの権限を確認するかコードを再発行してください。');
  async function send(action,body) {
    const result=await fetch('/push/'+action,{method:'POST',headers:{'Content-Type':'application/json'},
      body:JSON.stringify(body),redirect:'error',credentials:'omit',referrerPolicy:'no-referrer'});
    if (!result.ok) throw Error();
    return result.text();
  }
  let ready;
  async function prepare() {
    const value=code.value.trim();
    ready=null;
    button.disabled=true;
    status.textContent='';
    if (!/^[a-f0-9]{32}$/.test(value)) return;
    try {
      const key=await send('prepare',{code:value});
      await navigator.serviceWorker.register('/push/sw.js',{scope:'/push/'});
      const reg=await navigator.serviceWorker.ready;
      const previous=await reg.pushManager.getSubscription();
      if (value!==code.value.trim()) return;
      const bytes=Uint8Array.from(atob(key.replaceAll('-','+').replaceAll('_','/')+'='),c=>c.charCodeAt(0));
      if (previous) {
        const old=new Uint8Array(previous.options.applicationServerKey);
        if (bytes.length!==old.length || !bytes.every((v,i)=>v===old[i])) {
          status.textContent=tr('Replace the previous MiruShin Alerts connection in this browser?',
            'Заменить прежнее подключение MiruShin Alerts в этом браузере?','以前の通知接続を置き換えますか？');
          ready={previous};
          button.textContent=tr('Replace connection','Заменить подключение','接続を置き換える');
          button.disabled=false;
          return;
        }
      }
      ready={reg,value,bytes};
      button.disabled=false;
    } catch { status.textContent=error; }
  }
  button.onclick=async()=>{
    if (!ready) return;
    button.disabled=true;
    code.disabled=true;
    try {
      if (ready.previous) {
        await ready.previous.unsubscribe();
        button.textContent=tr('Allow notifications','Разрешить уведомления','通知を許可');
        await prepare();
        return;
      }
      const {reg,value,bytes}=ready;
      // Subscribe directly inside the tap, as required by Safari.
      const sub=await reg.pushManager.subscribe({userVisibleOnly:true,applicationServerKey:bytes});
      await send('bind',{code:value,endpoint:sub.endpoint});
      code.value='';
      el('setup').hidden=true;
      status.textContent='';
      el('help').textContent=tr('Connected. Return to MiruShin and select your events.',
        'Подключено. Вернитесь в MiruShin и выберите события.','接続しました。MiruShin に戻り、イベントを選択してください。');
    } catch { status.textContent=error; button.disabled=false; }
    finally {code.disabled=false;}
  };
  code.oninput=prepare;
  if (/^[a-f0-9]{32}$/.test(initial)) {code.value=initial;prepare();}
})();`;

const receiverWorker=String.raw`(function receiverWorker() {
  self.addEventListener('push',event=>{
    const lang=self.navigator.language.split('-')[0];
    const body=lang==='ru'?'Новые уведомления AniList':lang==='ja'?'AniList の新着通知':'New AniList notifications';
    event.waitUntil(self.registration.showNotification('MiruShin',{body,tag:'mirushin-inbox',
      icon:'https://mirushin.emp0ry.com/app/icons/Icon-192.png'}));
  });
  self.addEventListener('notificationclick',event=>{
    event.notification.close();
    event.waitUntil(self.clients.openWindow('/push/inbox'));
  });
})();`;

export function receiverPage(path) {
  const entries={
    '/push/':['text/html',page],'/push/inbox':['text/html',page],
    '/push/manifest.webmanifest':['application/manifest+json',manifest],
    '/push/receiver.js':['text/javascript',setup],
    '/push/sw.js':['text/javascript',receiverWorker],
  };
  if (!Object.hasOwn(entries,path)) return new Response(null,{status:404});
  const [type,body]=entries[path];
  return new Response(body,{headers:{
    'Content-Type':type+'; charset=utf-8','Cache-Control':'no-store','Referrer-Policy':'no-referrer',
    'Content-Security-Policy':"default-src 'self'; img-src https://mirushin.emp0ry.com; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; object-src 'none'",
    'X-Content-Type-Options':'nosniff',
  }});
}
