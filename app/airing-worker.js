'use strict';
importScripts('./airing-store.js');

// No fetch handler or offline cache. Each push is an empty wake-up signal.
const app = self.registration.scope;
const episode = (n, lang) => lang === 'ru' ? 'Вышла серия '+n :
  lang === 'ja' ? '第'+n+'話が放送されました' : 'Episode '+n+' has aired';
const updates = (lang) => lang === 'ru' ? 'Новые серии' :
  lang === 'ja' ? '新着エピソード' : 'New episodes';

function artworkFor(poster, logo) {
  // Old IndexedDB entries must pass the same checks as new schedules.
  if (typeof poster !== 'string' ||
      !/^https:\/\/s[34]\.anilist\.co\/file\/anilistcdn\/media\/anime\/cover\/(?:large|medium|small)\/[\w-]+\.(?:jpe?g|png|webp)$/i.test(poster)) return null;
  const fields = self.Notification?.prototype;
  if (!fields) return null;
  if ('image' in fields) return {image:poster};
  // Some browsers expose only a thumbnail. Keep MiruShin as the badge.
  if ('icon' in fields) return {icon:poster, badge:logo};
  return null;
}

async function showReleases() {
  let due = [], lang, inbox;
  const now = Date.now();
  try {
    await airingStore(schedule => {
      if (!schedule) return null;
      lang = schedule.lang;
      inbox = schedule.inbox;
      due = schedule.items.filter(item => item.at <= now+30000 && item.at >= now-6*3600000);
      return {...schedule, items:schedule.items.filter(item=>item.at>now+30000)};
    });
  } catch { /* Storage may have been evicted while the app was closed. */ }
  if (!due.length && inbox) {
    return self.registration.showNotification('MiruShin · AniList', {
      body:inbox, icon:new URL('icons/Icon-192.png',app).href,
      tag:'anilist-inbox', data:{inbox:true},
    });
  }
  // Apple requires every push to display a notification, even if storage
  // was cleared or a cancellation raced with an in-flight push.
  const single = due.length === 1 ? due[0] : null;
  const body = due.length ? due.slice(0,3)
    .map(item => (single ? '' : item.title+' · ')+episode(item.episode, lang)).join('\n')
    : updates(lang);
  const title = single?.title || (due.length ? updates(lang) : 'MiruShin');
  const options = {
    body, icon:new URL('icons/Icon-192.png',app).href,
    tag:'airing-'+(due[0]?.at || 'library'),
    data:{media:single?.media},
  };
  const artwork = artworkFor(single?.poster, options.icon);
  if (artwork) {
    try {
      await self.registration.showNotification(title, {...options, ...artwork});
      return;
    } catch { /* Retry the same notification without optional artwork. */ }
  }
  await self.registration.showNotification(title, options);
}

self.addEventListener('push', event => event.waitUntil(showReleases()));
self.addEventListener('notificationclick', event => {
  event.notification.close();
  const id = event.notification.data?.media;
  const url = app+(event.notification.data?.inbox === true ? '#/profile/notifications' :
    Number.isSafeInteger(id) && id>0 ? '#/media/anilist%3A'+id : '#/library');
  event.waitUntil((async () => {
    const windows = await self.clients.matchAll({type:'window', includeUncontrolled:true});
    const tab = windows.find(client => client.url.split('#')[0] === app);
    if (tab) {
      try {
        const focused = await tab.focus();
        if (await focused.navigate(url)) return;
      } catch { /* The tab may have been closed. */ }
    }
    await self.clients.openWindow(url);
  })());
});
