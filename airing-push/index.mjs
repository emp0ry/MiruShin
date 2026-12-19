// One expiring queue per paired browser. The push contains no payload.
// Titles, episode numbers, account details and notification text stay in IndexedDB.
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

export function validSchedule(data, now) {
  if (!data || Object.keys(data).length !== 2 || !validEndpoint(data.endpoint)) return false;
  const times = data.times;
  return Array.isArray(times) && times.length <= 64 &&
    times.every((at, i) => Number.isSafeInteger(at) && at % minute === 0 &&
      at > now && at <= now + 31 * 24 * 60 * minute && (!i || times[i - 1] < at));
}

const hex = bytes => Array.from(new Uint8Array(bytes), b=>b.toString(16).padStart(2,'0')).join('');
const isId = value => typeof value==='string' && /^[0-9a-f]{32}$/.test(value);

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const path = url.pathname;
    if (!['/v1/pair','/v1/schedule','/v1/cancel','/v1/disconnect'].includes(path) ||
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
    if (path==='/v1/schedule' ? !validSchedule(data, Date.now()) : Object.keys(data).length)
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
  constructor(state) {
    this.state = state;
    this.store = state.storage;
  }

  async fetch(request) {
    const {time,endpoint,times} = await request.json();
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
      if (!secret || time <= (await this.store.get('updated') || 0))
        return new Response(null,{status:409});
      if (path==='/v1/disconnect') {
        await Promise.all([this.store.deleteAlarm(),this.store.deleteAll()]);
      } else {
        const next = path==='/v1/cancel' ? [] : times;
        await Promise.all([this.store.put('updated',time),this.replace(endpoint,next)]);
      }
      return new Response(null,{status:204});
    });
  }

  async replace(endpoint, times, retries=0) {
    // Batch writes without yielding between them so storage and alarm change together.
    if (times.length === 0) {
      await Promise.all([this.store.deleteAlarm(),this.store.delete('queue')]);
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
      const auth = await authorization(await this.store.get('vapid'), new URL(endpoint).origin);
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
