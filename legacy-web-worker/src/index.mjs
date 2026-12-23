import {browserOptions, readRendered, renderPlan} from './rendered-catalog.mjs';
import {catalogPost} from './catalog-post.mjs';

// Stateless, owner-authenticated bridge for public Legacy JS documents. No user
// script, playback credentials or MiruShin account data belong on this server.
const origin = 'https://mirushin.emp0ry.com';
const path = '/v1/sora';
const utf8 = new TextEncoder();
const maxBytes = 2 * 1024 * 1024;
// A plain document is passed on in chunks and never held here as a whole, so
// the episode list of a very long series fits as well.
const maxDocument = 8 * 1024 * 1024;
const headers = {
  'Access-Control-Allow-Origin': origin,
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'Content-Type, X-Sora-Signature',
  'Access-Control-Max-Age': '600',
  'Cache-Control': 'no-store',
  'Content-Security-Policy': "default-src 'none'; frame-ancestors 'none'",
  'X-Content-Type-Options': 'nosniff',
  'Referrer-Policy': 'no-referrer',
  Vary: 'Origin',
};
const reply = (data, status = 200) => Response.json(data, {status, headers});
const fail = (error, status) => reply({error}, status);
const hex = bytes => Array.from(new Uint8Array(bytes), b => b.toString(16).padStart(2, '0')).join('');

function permitted(host, allowed) {
  return host.length <= 253 && /^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/.test(host)
    && !/(^|\.)(?:localhost|local|internal|home|arpa|test|invalid|onion|example|workers\.dev|emp0ry\.com|mirushin\.com|cloudflare\.com|supabase\.co|nip\.io|sslip\.io)$/.test(host)
    && allowed.has(host);
}

async function limited(message, size) {
  if (Number(message.headers.get('content-length')) > size) {
    await message.body?.cancel();
    throw new Error('limit');
  }
  if (!message.body) return '';
  const reader = message.body.getReader();
  const decoder = new TextDecoder();
  let result = '';
  try {
    for (;;) {
      const {value, done} = await reader.read();
      if (done) return result + decoder.decode();
      size -= value.length;
      if (size < 0) throw new Error('limit');
      result += decoder.decode(value, {stream:true});
    }
  } finally { await reader.cancel().catch(() => {}); }
}

// The client reads at most maxDocument bytes. One more tells it that the
// document was longer, because the status has already been sent.
function documentResponse(upstream, done) {
  let left = maxDocument + 1;
  const body = (upstream.body ?? new Blob([]).stream()).pipeThrough(new TransformStream({
    transform(chunk, controller) {
      controller.enqueue(chunk.length > left ? chunk.subarray(0, left) : chunk);
      left -= chunk.length;
      if (left <= 0) {done();controller.terminate();}
    },
    flush: done,
    cancel: done,
  }));
  return new Response(body, {headers:{...headers, 'Content-Type':'application/octet-stream'}});
}
// The limit lets the client tell a long document from an outdated Worker.
const tooLarge = (max = maxDocument) => reply({error:'limit',max},413);

async function renderedResponse(env, plan) {
  const options = browserOptions(plan);
  let result = await env.BROWSER.quickAction('content', options);
  // A fast jump from search to the title may hit the free plan's short
  // interval. Never loop or wait out a daily quota.
  if (result.status === 429) {
    const seconds = Number(result.headers.get('retry-after'));
    if (seconds > 0 && seconds <= 10) {
      await result.body?.cancel();
      await new Promise(resolve => setTimeout(resolve, seconds * 1000));
      result = await env.BROWSER.quickAction('content', options);
    }
  }
  if (!result.ok) {
    await result.body?.cancel();
    return fail(result.status === 429 ? 'browserLimit' : 'upstream', 502);
  }
  const data = JSON.parse(await limited(result, maxBytes * 2));
  const body = data.success && readRendered(plan, data.result);
  if (!body) return fail('upstream', 502);
  if (utf8.encode(body).length > maxBytes) return tooLarge(maxBytes);
  return reply({status:200, body, rendered:plan.kind});
}

// Exact owner-approved hosts and paths. Modules never supply request headers.
function readerHeaders(raw, url, image) {
  if (!raw) return;
  let rules;
  try { rules=JSON.parse(raw); } catch { return; }
  const group=image ? rules?.images : rules?.documents;
  if (!group || !Object.hasOwn(group,url.hostname)) return;
  const rule=group[url.hostname];
  if (!rule || typeof rule.path!=='string' || !rule.path.startsWith('/') ||
      !(url.pathname===rule.path || url.pathname.startsWith(rule.path.replace(/\/?$/, '/')))) return;
  const result={Referer:origin+'/'};
  if (image) return result;
  if (Array.isArray(rule.sites)) {
    const ids=url.searchParams.getAll('site_id[]');
    if (ids.length!==1 || !/^\d{1,3}$/.test(ids[0]) || !rule.sites.includes(ids[0])) return;
    result['Site-Id']=ids[0];
  }
  return result;
}

async function readerImage(upstream) {
  const mime=(upstream.headers.get('content-type')||'').split(';')[0].trim().toLowerCase();
  const limit=12*1024*1024;
  if (!upstream.body || !/^image\/(?:jpeg|png|gif|webp|avif)$/.test(mime)) {
    await upstream.body?.cancel();
    return fail('type',415);
  }
  const reader=upstream.body.getReader(), chunks=[];
  let size=0;
  try {
    if(Number(upstream.headers.get('content-length'))>limit) return fail('limit',413);
    for (;;) {
      const {value,done}=await reader.read();
      if(done) break;
      size+=value.byteLength;
      if(size>limit) return fail('limit',413);
      chunks.push(value);
    }
    if(!size) return fail('type',415);
    return new Response(new Blob(chunks), {headers:{...headers,'Content-Type':mime}});
  } finally {await reader.cancel().catch(()=>{});}
}

async function handle(request, env) {
  const here = new URL(request.url);
  if (here.pathname !== path || here.search) return fail('route', 404);
  if (request.headers.get('Origin') !== origin) return fail('origin', 403);
  if (request.method === 'OPTIONS') return new Response(null, {status:204, headers});
  if (request.method !== 'POST') return fail('method', 405);
  if (request.headers.get('content-type') !== 'application/json') return fail('format', 415);
  if (!/^[a-f0-9]{64}$/.test(env.PAIRING_KEY ?? '') || new Set(env.PAIRING_KEY).size < 8) {
    return fail('setup', 503);
  }
  const signature = request.headers.get('X-Sora-Signature') ?? '';
  if (!/^[a-f0-9]{64}$/.test(signature)) return fail('pairing',401);
  let raw;
  try { raw = await limited(request, 8192); } catch { return fail('limit',413); }
  const key = await crypto.subtle.importKey('raw', utf8.encode(env.PAIRING_KEY),
    {name:'HMAC', hash:'SHA-256'}, false, ['sign','verify']);
  const bytes = Uint8Array.from(signature.match(/../g), s => parseInt(s,16));
  if (!await crypto.subtle.verify('HMAC',key,bytes,utf8.encode(here.origin + path + '\n' + raw))) {
    return fail('pairing',401);
  }
  let data;
  try { data=JSON.parse(raw); } catch { return fail('format',400); }
  if (!Number.isSafeInteger(data?.time) || Math.abs(Date.now() - data.time) > 90000 ||
      !/^[a-f0-9]{32}$/.test(data.nonce)) return fail('clock',401);
  const hosts = new Set(String(env.ALLOWED_HOSTS || '').toLowerCase().split(',').map(x=>x.trim()));
  if (data.action === 'ping') {
    const proof = hex(await crypto.subtle.sign('HMAC',key,utf8.encode('paired\n' + signature)));
    return reply({version:1,proof,hosts:[...hosts].filter(h=>permitted(h,hosts))});
  }
  if (!['get','post','image'].includes(data.action) || typeof data.url !== 'string' || data.url.length > 4096) return fail('format',400);
  let url;
  try { url = new URL(data.url); } catch { return fail('url',400); }
  if (url.protocol !== 'https:' || url.port || url.username || url.password || url.hash ||
      !permitted(url.hostname,hosts)) return fail('host',403);
  const image=data.action==='image';
  const reader=data.action==='post'?undefined:readerHeaders(env.READER_RULES,url,image);
  if (image && !reader) return fail('host',403);
  const post = data.action==='post' ? await catalogPost(env.POST_RULES,url.href,data.body) : null;
  if (data.action==='post' && !post) return fail('post',403);
  // Never forward client headers, credentials or redirects. Restrict responses
  // to bounded UTF-8 documents. Requests for video or byte ranges are unsupported.
  const controller = new AbortController();
  const timer = setTimeout(()=>controller.abort(),15000);
  // A document still arrives after this function returns its response.
  let streaming = false;
  try {
    const upstream = await fetch(url.href,{
      method:post?'POST':'GET', redirect:'manual', signal:controller.signal,
      ...(post ? {body:post.body} : {}),
      headers:{...reader,...(post ? {'Content-Type':post.type} : {}),
        Accept:image?'image/jpeg,image/png,image/webp,image/gif,image/avif':'application/json, text/html, text/plain, application/javascript, application/xml'},
    });
    if (upstream.status >= 300 && upstream.status < 400) return fail('redirect',422);
    if (!image && upstream.status === 520) {
      const plan = renderPlan(env, url, post, data.title);
      if (plan) {
        await upstream.body?.cancel();
        return await renderedResponse(env, plan);
      }
    }
    if (!upstream.ok) return reply({error:'upstream',status:upstream.status},502);
    if (image) return await readerImage(upstream);
    const type = (upstream.headers.get('content-type') || '').split(';')[0].trim().toLowerCase();
    if (!/^(?:text\/(?:plain|html|javascript|xml|json)|application\/(?:json|javascript|xml|[a-z0-9.-]+\+json))$/.test(type)) {
      return fail('type',415);
    }
    if (data.raw===true && !post && upstream.status===200) {
      if (Number(upstream.headers.get('content-length')) > maxDocument) return tooLarge();
      streaming=true;
      return documentResponse(upstream,()=>clearTimeout(timer));
    }
    return reply({body:await limited(upstream,maxBytes),status:upstream.status,
      ...(post?.player ? {player:true} : {})});
  } catch (error) {
    // A slow or broken source is not a long document.
    return error.message==='limit' ? tooLarge(maxBytes) : fail('upstream',502);
  } finally {
    if (!streaming) {clearTimeout(timer);controller.abort();}
  }
}
export default {fetch:handle};
