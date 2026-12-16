// One expiring queue per browser endpoint. The push contains no payload.
// Titles, episode numbers, account details and notification text stay in IndexedDB.
const origin = 'https://mirushin.emp0ry.com';
const minute = 60000;
const ttl = 6 * 60 * 60;
const headers = {
  'Access-Control-Allow-Origin': origin,
  'Access-Control-Allow-Headers': 'content-type',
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
    /^https:\/\/[a-z0-9-]+\.notify\.windows\.com\/\?token=[a-zA-Z0-9_%+=.-]{24,}$/.test(endpoint);
}

export function validSchedule(data, now) {
  if (!data || Object.keys(data).length !== 2 || !validEndpoint(data.endpoint)) return false;
  const times = data.times;
  return Array.isArray(times) && times.length <= 64 &&
    times.every((at, i) => Number.isSafeInteger(at) && at % minute === 0 &&
      at > now && at <= now + 31 * 24 * 60 * minute && (!i || times[i - 1] < at));
}

export default {
  async fetch(request, env) {
    if (new URL(request.url).pathname !== '/v1/schedule' || request.headers.get('Origin') !== origin)
      return response(403);
    if (request.method === 'OPTIONS') return response(204);
    if (request.method !== 'POST' || request.headers.get('Content-Type') !== 'application/json')
      return response(400);
    if (!env.VAPID_KEY) return response(503);
    const size = Number(request.headers.get('Content-Length'));
    if (!size || size > 4096) return response(413);
    if (!(await env.LIMIT.limit({key:request.headers.get('CF-Connecting-IP') || 'unknown'})).success)
      return response(429);
    const body = await request.json().catch(() => null);
    if (!validSchedule(body, Date.now())) return response(400);
    // Possession of the opaque endpoint is necessary to replace or cancel a queue.
    const id = env.SCHEDULE.idFromName(body.endpoint);
    const result = await env.SCHEDULE.get(id).fetch('https://internal/replace', {
      method:'POST', body:JSON.stringify(body),
    });
    return response(result.status);
  },
};

const encode = bytes => btoa(String.fromCharCode(...bytes))
  .replaceAll('+','-').replaceAll('/','_').replace(/=+$/,'');
const utf8 = value => new TextEncoder().encode(value);
const jwtPart = value => encode(utf8(JSON.stringify(value)));
const tokens = new Map();

export async function authorization(secret, audience) {
  const now = Math.floor(Date.now()/1000);
  const old = tokens.get(audience);
  if (old && old.refresh > now) return old.value;
  const jwk = JSON.parse(secret);
  const key = await crypto.subtle.importKey('jwk', jwk, {name:'ECDSA',namedCurve:'P-256'}, false, ['sign']);
  const data = jwtPart({typ:'JWT',alg:'ES256'}) + '.' +
    jwtPart({aud:audience,exp:now+12*3600,sub:origin});
  const signature = await crypto.subtle.sign({name:'ECDSA',hash:'SHA-256'},key,utf8(data));
  const coord = v => Array.from(atob(v.replaceAll('-','+').replaceAll('_','/')),c=>c.charCodeAt(0));
  const publicKey = encode([4,...coord(jwk.x),...coord(jwk.y)]);
  const value = 'vapid t='+data+'.'+encode(new Uint8Array(signature))+', k='+publicKey;
  if (tokens.size >= 32) tokens.clear();
  tokens.set(audience,{value,refresh:now+10*3600});
  return value;
}

export class AiringSchedule {
  constructor(state, env) {
    this.store = state.storage;
    this.env = env;
  }

  async fetch(request) {
    const {endpoint,times} = await request.json();
    await this.replace(endpoint, times);
    return new Response(null,{status:204});
  }

  async replace(endpoint, times, retries=0) {
    // Batch writes without yielding between them so storage and alarm change together.
    if (times.length === 0) {
      await Promise.all([this.store.deleteAlarm(),this.store.deleteAll()]);
      return;
    }
    const next = retries ? Date.now()+minute * 2**(retries-1) : times[0];
    await Promise.all([
      this.store.put('queue',{endpoint,times,retries}),
      this.store.setAlarm(next),
    ]);
  }

  async alarm() {
    const queue = await this.store.get('queue');
    if (!queue) return;
    const {endpoint,times,retries} = queue;
    const now = Date.now();
    const future = times.filter(at=>at>now);
    if (future.length === times.length || !times.some(at=>at<=now && now-at<ttl*1000))
      return this.replace(endpoint,future);
    let status = 0;
    try {
      const auth = await authorization(this.env.VAPID_KEY, new URL(endpoint).origin);
      const res = await fetch(endpoint, {
        method:'POST', headers:{Authorization:auth, TTL:String(ttl), Urgency:'normal'},
        redirect:'manual', signal:AbortSignal.timeout(10000),
      });
      status = res.status;
      await res.body?.cancel();
    } catch { /* Never log push-service endpoints, credentials or response text. */ }
    // A new schedule or cancellation during network I/O takes precedence.
    const latest = await this.store.get('queue');
    if (!latest || JSON.stringify(latest)!==JSON.stringify(queue)) return;
    if (status === 404 || status === 410) return this.replace(endpoint,[]);
    if ((!status || status===429 || status>=500) && retries < 4)
      return this.replace(endpoint,times,retries+1);
    return this.replace(endpoint,future);
  }
}
