// An allowed GET host alone never enables POST. The owner selects an exact
// endpoint (including query) and a read-only catalog payload for each rule.
const formType = 'application/x-www-form-urlencoded; charset=UTF-8';
const plain = value => value && typeof value === 'object' && !Array.isArray(value);
const text = value => typeof value === 'string' && value.length<=256 &&
  value.trim().length>0 && !/[\u0000-\u001f\u007f]/.test(value);
const id = value => typeof value === 'string' && /^[0-9]{1,12}$/.test(value);
const exact = (obj,keys) => plain(obj) && Object.keys(obj).length===keys.length &&
  keys.every(k=>Object.hasOwn(obj,k));

function form(rule,raw) {
  const params = new URLSearchParams(raw);
  const fields = Object.fromEntries(params);
  if ([...params].length!==Object.keys(fields).length) return false;
  switch (rule) {
    case 'search':
      return exact(fields,['story','do','subaction']) && fields.do==='search' &&
        fields.subaction==='search' && text(fields.story);
    case 'name':
      return exact(fields,['name']) && text(fields.name);
    case 'playlist':
      return exact(fields,['id']) && id(fields.id);
    case 'series': {
      const keys = ['id','translator_id','action'];
      if (!id(fields.id) || !id(fields.translator_id)) return false;
      if (fields.action==='get_stream') {
        return exact(fields,[...keys,'season','episode']) && id(fields.season) && id(fields.episode);
      }
      return exact(fields,keys) && ['get_episodes','get_movie'].includes(fields.action);
    }
    default: return false;
  }
}

async function catalogQuery(rule,raw) {
  const data=JSON.parse(raw);
  if (!exact(data,['operationName','variables','query'])) return;
  const {operationName:name,variables:vars,query}=data;
  if (typeof name!=='string' || !Object.hasOwn(rule,name) || typeof query!=='string' ||
      !/^\s*query\s+/.test(query) || /\b(?:mutation|subscription)\b/i.test(query)) return;
  if (name==='search') {
    if (!exact(vars,['query','type']) || !text(vars.query) || vars.type!=='RELEASE') return;
  } else if (name==='releaseAllSafe') {
    if (!exact(vars,['slug']) || !text(vars.slug)) return;
  } else return;
  // Only a query document pinned by the owner can be sent with new variables.
  const bytes = new TextEncoder().encode(query.replace(/\r\n?/g,'\n').trim());
  const digest = await crypto.subtle.digest('SHA-256',bytes);
  const hash = Array.from(new Uint8Array(digest), b=>b.toString(16).padStart(2,'0')).join('');
  if (hash===rule[name]) return {type:'application/json',body:JSON.stringify(data)};
}

export async function catalogPost(rules,url,raw) {
  if (typeof raw!=='string' || !raw || raw.length>4096) return;
  try {
    const routes=typeof rules==='string' ? JSON.parse(rules) : rules;
    if (!plain(routes) || !Object.hasOwn(routes,url)) return;
    const rule=routes[url];
    if (plain(rule)) return await catalogQuery(rule,raw);
    if (form(rule,raw)) return {type:formType,body:new URLSearchParams(raw).toString()};
  } catch {
    // Invalid payload or configuration. No network request is made.
  }
}
