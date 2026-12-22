// One expiring queue per paired browser. The push contains no payload.
// Episode metadata stays in the browser. Inbox polling is opt-in and requires
// a personal Worker secret. No AniList credential is accepted from a client.
import {receiverPage} from './receiver.mjs';

const origin = 'https://mirushin.emp0ry.com';
const minute = 60000;
const ttl = 6 * 60 * 60;
const headers = {
  'Access-Control-Allow-Origin': origin,
  'Access-Control-Allow-Headers': 'content-type, x-push-signature',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Max-Age': '3600',
  'Cache-Control': 'no-store',
};
const response = status => new Response(null, {status, headers});

function validEndpoint(endpoint) {
  if (typeof endpoint !== 'string' || endpoint.length > 2048) return false;
  // Match the entire push-service endpoint. Never follow redirects or accept arbitrary URLs.
  return /^https:\/\/(?:[a-z0-9-]+\.)*push\.apple\.com\/[A-Za-z0-9_-]{24,}={0,2}$/.test(endpoint) ||
    /^https:\/\/fcm\.googleapis\.com\/(?:wp|fcm\/send)\/[A-Za-z0-9_:-]{24,}={0,2}$/.test(endpoint) ||
    /^https:\/\/updates\.push\.services\.mozilla\.com\/wpush\/v[12]\/[A-Za-z0-9_-]{24,}={0,2}$/.test(endpoint) ||
    /^https:\/\/[a-z0-9-]+\.notify\.windows\.com\/(?:w\/)?\?token=[a-zA-Z0-9_%+=.-]{24,}$/.test(endpoint);
}

const inboxKinds = {
  RELATED_MEDIA_ADDITION:'RelatedMediaAddition', MEDIA_DATA_CHANGE:'MediaDataChange',
  MEDIA_MERGE:'MediaMerge', MEDIA_DELETION:'MediaDeletion', FOLLOWING:'Following',
  FOLLOW_REQUEST:'FollowRequest', FOLLOW_REQUEST_ACCEPTED:'FollowRequestAccepted',
  ACTIVITY_MESSAGE:'ActivityMessage', ACTIVITY_MENTION:'ActivityMention', ACTIVITY_REPLY:'ActivityReply',
  ACTIVITY_REPLY_SUBSCRIBED:'ActivityReplySubscribed', ACTIVITY_LIKE:'ActivityLike',
  ACTIVITY_REPLY_LIKE:'ActivityReplyLike', THREAD_SUBSCRIBED:'ThreadCommentSubscribed',
  THREAD_COMMENT_REPLY:'ThreadCommentReply', THREAD_COMMENT_MENTION:'ThreadCommentMention',
  THREAD_COMMENT_LIKE:'ThreadCommentLike', THREAD_LIKE:'ThreadLike',
  MEDIA_SUBMISSION_UPDATE:'MediaSubmissionUpdate', STAFF_SUBMISSION_UPDATE:'StaffSubmissionUpdate',
  CHARACTER_SUBMISSION_UPDATE:'CharacterSubmissionUpdate',
};
const interval = 10 * minute;
const lifetime = 31 * 86400000;

function validInbox({viewer,types}) {
  return Number.isSafeInteger(viewer) && viewer > 0 && Array.isArray(types) &&
    types.length > 0 && types.length <= Object.keys(inboxKinds).length &&
    new Set(types).size === types.length &&
    types.every(type => typeof type==='string' && Object.hasOwn(inboxKinds,type));
}

export function validSchedule(data, now) {
  if (!data || !validEndpoint(data.endpoint)) return false;
  if (data.inbox) {
    if (Object.keys(data).length!==3 || Object.keys(data.inbox).length!==2 ||
        !validInbox(data.inbox)) return false;
  } else if (Object.keys(data).length !== 2) return false;
  const times = data.times;
  return Array.isArray(times) && times.length <= 64 &&
    times.every((at, i) => Number.isSafeInteger(at) && at % minute === 0 &&
      at > now && at <= now + 31 * 24 * 60 * minute && (!i || times[i - 1] < at));
}

// Only the event timestamp and ID are needed. Never request the notification
// body, title, avatar, or author, and never mark anything as read.
async function inboxCursor(token, {viewer,types}) {
  if (!token) throw new Error('Not configured');
  const fields = types.map(type =>
    '... on '+inboxKinds[type]+'Notification { id createdAt }').join(' ');
  const query = 'query Alerts($types:[NotificationType]) { Viewer { id } ' +
    'Page(page:1,perPage:1) { notifications(type_in:$types,resetNotificationCount:false) { '+
    fields+' } } }';
  const result = await fetch('https://graphql.anilist.co', {
    // Workers at our compatibility date require manual mode. Reject 3xx via result.ok.
    method:'POST', redirect:'manual', signal:AbortSignal.timeout(7000),
    headers:{
      Authorization:'Bearer '+token,'Content-Type':'application/json',Accept:'application/json',
      'User-Agent':'MiruShin-Web-Push/1.0 (+https://github.com/emp0ry/MiruShin)',
    },
    body:JSON.stringify({query,variables:{types}}),
  });
  if (!result.ok) throw new Error('Unavailable');
  const {data,errors} = await result.json();
  const entries = data?.Page?.notifications;
  if (errors?.length || data?.Viewer?.id!==viewer || !Array.isArray(entries))
    throw new Error('Unavailable');
  if (!entries.length) return [0,0];
  const {id,createdAt} = entries[0];
  if (!Number.isSafeInteger(id) || !Number.isSafeInteger(createdAt)) throw new Error('Incomplete');
  return [createdAt,id];
}

const hex = bytes => Array.from(new Uint8Array(bytes), b=>b.toString(16).padStart(2,'0')).join('');
const isId = value => typeof value==='string' && /^[0-9a-f]{32}$/.test(value);

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const path = url.pathname;
    if (path.startsWith('/push/')) {
      if (request.method==='GET') return receiverPage(path);
      if (!['/push/prepare','/push/bind'].includes(path) || url.search ||
          request.method!=='POST' || request.headers.get('Origin')!==url.origin ||
          request.headers.get('Content-Type')!=='application/json') return response(403);
      const length=Number(request.headers.get('Content-Length'));
      if (!length || length>4096) return response(413);
      if (!(await env.LIMIT.limit({key:request.headers.get('CF-Connecting-IP') || 'unknown'})).success)
        return response(429);
      const body=await request.json().catch(()=>null);
      if (!isId(body?.code) || (path==='/push/bind'
          ? Object.keys(body).length!==2 || !validEndpoint(body.endpoint)
          : Object.keys(body).length!==1)) return response(400);
      const instance=env.SCHEDULE.get(env.SCHEDULE.idFromName(body.code));
      const result=await instance.fetch('https://internal'+path,{
        method:'POST',body:JSON.stringify({endpoint:body.endpoint}),
      });
      return new Response(result.body,{status:result.status,headers:{'Cache-Control':'no-store'}});
    }
    if (!['/v1/pair','/v1/schedule','/v1/cancel','/v1/disconnect',
          '/v1/begin','/v1/check','/v1/watch','/v1/test'].includes(path) ||
        url.search || request.headers.get('Origin') !== origin) return response(403);
    if (request.method === 'OPTIONS') return response(204);
    if (request.method !== 'POST' || request.headers.get('Content-Type') !== 'application/json')
      return response(400);
    if (!/^[0-9a-f]{64}$/.test(env.PAIRING_KEY)) return response(503);
    const size = Number(request.headers.get('Content-Length'));
    if (!size || size > 4096) return response(413);
    if (!(await env.LIMIT.limit({key:request.headers.get('CF-Connecting-IP') || 'unknown'})).success)
      return response(429);
    const signature = request.headers.get('X-Push-Signature');
    if (!/^[0-9a-f]{64}$/.test(signature)) return response(401);
    const key = await crypto.subtle.importKey('raw',utf8(env.PAIRING_KEY),
      {name:'HMAC',hash:'SHA-256'},false,['verify','sign']);
    const raw = await request.text();
    const mac = Uint8Array.from(signature.match(/../g),b=>parseInt(b,16));
    if (!await crypto.subtle.verify('HMAC',key,mac,utf8('POST\n'+request.url+'\n'+raw)))
      return response(401);
    let body;
    try { body = JSON.parse(raw); } catch { return response(400); }
    if (!isId(body?.device) || !isId(body.nonce) || !Number.isSafeInteger(body.time) ||
        Math.abs(Date.now()-body.time)>90000) return response(400);
    const {device,nonce,time,...data} = body;
    if (path==='/v1/schedule' ? !validSchedule(data, Date.now()) :
        path==='/v1/watch' ? (Object.keys(data).length!==1 || !data.inbox ||
          Object.keys(data.inbox).length!==2 || !validInbox(data.inbox)) : Object.keys(data).length)
      return response(400);
    const id = env.SCHEDULE.idFromName(device);
    const result = await env.SCHEDULE.get(id).fetch('https://internal'+path, {
      method:'POST', body:JSON.stringify({time,...data}),
    });
    if (path!=='/v1/pair' || !result.ok) return response(result.status);
    // Prove possession of the secret before the client discloses its endpoint.
    const publicKey = await result.text();
    const proof = hex(await crypto.subtle.sign('HMAC',key,utf8('paired\n'+signature+'\n'+publicKey)));
    return Response.json({publicKey,proof},{headers});
  },
};

const encode = bytes => btoa(String.fromCharCode(...bytes))
  .replaceAll('+','-').replaceAll('/','_').replace(/=+$/,'');
const utf8 = value => new TextEncoder().encode(value);
const jwtPart = value => encode(utf8(JSON.stringify(value)));
const coord = v => Array.from(atob(v.replaceAll('-','+').replaceAll('_','/')),c=>c.charCodeAt(0));
const publicPart = jwk => encode([4,...coord(jwk.x),...coord(jwk.y)]);

export async function authorization(secret, audience) {
  const now = Math.floor(Date.now()/1000);
  const jwk = JSON.parse(secret);
  const key = await crypto.subtle.importKey('jwk', jwk, {name:'ECDSA',namedCurve:'P-256'}, false, ['sign']);
  const data = jwtPart({typ:'JWT',alg:'ES256'}) + '.' +
    jwtPart({aud:audience,exp:now+12*3600,sub:origin});
  const signature = await crypto.subtle.sign({name:'ECDSA',hash:'SHA-256'},key,utf8(data));
  return 'vapid t='+data+'.'+encode(new Uint8Array(signature))+', k='+publicPart(jwk);
}

export class AiringSchedule {
  constructor(state, env = {}) {
    this.env = env;
    this.state = state;
    this.store = state.storage;
  }

  async fetch(request) {
    const {time,endpoint,times,inbox} = await request.json();
    const path = new URL(request.url).pathname;
    return this.state.blockConcurrencyWhile(async () => {
      let secret = await this.store.get('vapid');
      if (path==='/v1/pair') {
        if (!secret) {
          const pair = await crypto.subtle.generateKey(
            {name:'ECDSA',namedCurve:'P-256'},true,['sign','verify']);
          secret = JSON.stringify(await crypto.subtle.exportKey('jwk',pair.privateKey));
          await this.store.put('vapid',secret);
        }
        return new Response(publicPart(JSON.parse(secret)));
      }
      // A fresh, random 128-bit device ID doubles as a ten-minute, one-use
      // pairing code. Only signed native requests can start or renew a link.
      const receiver = await this.store.get('receiver');
      if (path.startsWith('/push/')) {
        if (!secret || !receiver || receiver.endpoint || receiver.expires<=Date.now())
          return new Response(null,{status:410});
        if (path==='/push/prepare') return new Response(publicPart(JSON.parse(secret)));
        const expires=Date.now()+lifetime;
        await Promise.all([this.store.put('receiver',{endpoint,expires}),this.store.setAlarm(expires)]);
        return new Response(null,{status:204});
      }
      if (path==='/v1/check') {
        return new Response(null,{status:!receiver || receiver.expires<=Date.now() ? 410 :
          receiver.endpoint ? 204 : 425});
      }
      if (!secret || time <= (await this.store.get('updated') || 0))
        return new Response(null,{status:409});
      if (path==='/v1/begin') {
        if (receiver || await this.store.get('queue')) return new Response(null,{status:409});
        const expires=Date.now()+10*minute;
        await Promise.all([this.store.put('updated',time),this.store.put('receiver',{expires}),
          this.store.setAlarm(expires)]);
        return new Response(null,{status:204});
      }
      if (path==='/v1/watch' || path==='/v1/test') {
        if (!receiver?.endpoint || receiver.expires<=Date.now()) return new Response(null,{status:410});
        if (path==='/v1/test') {
          await this.store.put('updated',time);
          const status=await this.signal(receiver.endpoint);
          return new Response(null,{status:status>=200 && status<300 ? 204 : 502});
        }
      }
      if (path==='/v1/disconnect') {
        await Promise.all([this.store.deleteAlarm(),this.store.deleteAll()]);
      } else {
        const next = path==='/v1/schedule' ? times : [];
        let watch;
        if (inbox) {
          const previous = (await this.store.get('queue'))?.watch;
          const now = Date.now();
          if (previous && previous.expires > now && previous.viewer === inbox.viewer &&
              JSON.stringify(previous.types) === JSON.stringify(inbox.types)) {
            watch = {...previous,expires:now+lifetime};
          } else {
            // Baseline before accepting a new selection. Never replay history.
            try {
              const cursor = await inboxCursor(this.env.ANILIST_TOKEN,inbox);
              watch = {...inbox,cursor,at:now+interval,expires:now+lifetime};
            } catch { return new Response(null,{status:422}); }
          }
        }
        if (path==='/v1/watch') {
          await this.store.put('receiver',{...receiver,expires:watch.expires});
        }
        await Promise.all([this.store.put('updated',time),
          this.replace(endpoint || receiver?.endpoint,next,0,watch)]);
      }
      return new Response(null,{status:204});
    });
  }

  async replace(endpoint, times, retries=0, watch) {
    // Batch writes without yielding between them so storage and alarm change together.
    if (!times.length && !watch) {
      const receiver=await this.store.get('receiver');
      if (receiver && receiver.expires<=Date.now()) {
        await Promise.all([this.store.deleteAlarm(),this.store.deleteAll()]);
        return;
      }
      await Promise.all([receiver ? this.store.setAlarm(receiver.expires) : this.store.deleteAlarm(),
        this.store.delete('queue')]);
      return;
    }
    const next = retries ? Date.now()+minute * 2**(retries-1)
      : Math.min(times[0] ?? Infinity, watch?.at ?? Infinity);
    await Promise.all([
      this.store.put('queue',{endpoint,times,retries,...(watch ? {watch} : {})}),
      this.store.setAlarm(next),
    ]);
  }

  async signal(endpoint) {
    let status = 0;
    try {
      const auth = await authorization(await this.store.get('vapid'), new URL(endpoint).origin);
      const res = await fetch(endpoint, {
        method:'POST', headers:{Authorization:auth, TTL:String(ttl), Urgency:'normal'},
        redirect:'manual', signal:AbortSignal.timeout(10000),
      });
      status = res.status;
      await res.body?.cancel();
    } catch { /* Never log push-service endpoints, credentials or response text. */ }
    return status;
  }

  async alarm() {
    const queue = await this.store.get('queue');
    if (!queue) return this.replace(null,[]);
    const {endpoint,times,retries} = queue;
    const now = Date.now();
    const future = times.filter(at=>at>now);
    let watch = queue.watch?.expires > now ? queue.watch : undefined;
    const current = async () => JSON.stringify(await this.store.get('queue'))===JSON.stringify(queue);
    let changed = false;
    if (watch && watch.at<=now && times.some(at=>at<=now+30000 && now-at<ttl*1000)) {
      // Empty push signals are interpreted against the browser's due times.
      // Give the episode its own signal and leave the inbox cursor untouched.
      watch = {...watch,at:now+minute};
    } else if (watch && watch.at<=now) {
      try {
        const cursor = await inboxCursor(this.env.ANILIST_TOKEN,watch);
        changed = cursor[0]>watch.cursor[0] ||
          (cursor[0]===watch.cursor[0] && cursor[1]>watch.cursor[1]);
        watch = {...watch,at:now+interval,...(changed ? {cursor} : {})};
      } catch {
        // A failed account check must not block scheduled episode alerts.
        watch = {...watch,at:now+3*interval};
      }
      if (!await current()) return;
    }
    if (!changed && !times.some(at=>at<=now && now-at<ttl*1000))
      return this.replace(endpoint,future,0,watch);
    const status = await this.signal(endpoint);
    // A new schedule or cancellation during network I/O takes precedence.
    if (!await current()) return;
    if (status === 404 || status === 410) {
      if (queue.watch) await this.store.delete('receiver');
      return this.replace(endpoint,[]);
    }
    if ((!status || status===429 || status>=500) && retries < 4)
      return this.replace(endpoint,times,retries+1,changed ? queue.watch : watch);
    return this.replace(endpoint,future,0,watch);
  }
}
