// Optional, owner-configured recovery for HTTP 520. A module never provides
// browser code, selectors, cookies, headers or an arbitrary navigation target.
export function renderPlan(env, url, post, title) {
  if (!env.BROWSER || !env.BROWSER_RULES) return;
  let rule;
  try {
    const rules = JSON.parse(env.BROWSER_RULES);
    if (!Object.hasOwn(rules, url.hostname)) return;
    rule = rules[url.hostname];
  } catch { return; }
  if (!rule || url.protocol !== 'https:' || url.port || url.username || url.password || url.hash) return;
  if (!post && url.pathname === rule.searchPath && url.search) {
    return {url: url.href, kind: 'search'};
  }
  let page = url;
  if (post) {
    if (!post.series || url.search || url.pathname !== rule.formPath ||
        typeof title !== 'string' || title.length > 2048) return;
    try { page = new URL(title); } catch { return; }
    if (page.href !== title || page.origin !== url.origin || page.username || page.password) return;
  }
  const selector = rule.readySelector;
  if (page.search || page.hash || !/^\/[a-z0-9_./-]+$/i.test(page.pathname) ||
      !Array.isArray(rule.titlePrefixes) || !rule.titlePrefixes.some(prefix =>
        typeof prefix === 'string' && /^\/[a-z0-9_-]+\/$/i.test(prefix) &&
        page.pathname.startsWith(prefix) && page.pathname.length > prefix.length) ||
      typeof selector !== 'string' || selector.length > 160 ||
      !selector.split(',').every(s => /^[.#][a-z0-9_-]+$/i.test(s))) return;
  if (!post) return {url: page.href, kind: 'title', selector};
  return {url: page.href, kind: 'form', selector, action: url.href, body: post.body};
}

// Only a validated, read-only series form can run in the public page's own
// origin. The temporary browser and its site cookies are never handed out.
function readSeries(page, selector, action, body) {
  if (location.origin + location.pathname !== page || !document.querySelector(selector)) return;
  fetch(action, {
    method:'POST', mode:'same-origin', redirect:'error',
    headers:{'Content-Type':'application/x-www-form-urlencoded; charset=UTF-8',
      'X-Requested-With':'XMLHttpRequest', Accept:'application/json'},
    body,
  }).then(async response => {
    if (!response.ok) return;
    const text = await response.text();
    if (text.length > 524288) return;
    const output = document.createElement('pre');
    output.id = 'miru-series-result';
    output.textContent = encodeURIComponent(text);
    document.body.prepend(output);
  }).catch(() => {});
}

export function browserOptions(plan) {
  const host = new URL(plan.url).hostname.replaceAll('.', '[.]');
  const search = plan.kind === 'search';
  const options = {
    url: plan.url,
    allowRequestPattern: ['^https://' + host + '/'],
    allowResourceTypes: ['document', 'script', 'xhr', 'fetch'],
    gotoOptions: {waitUntil: search ? 'domcontentloaded' : 'networkidle2', timeout: 12000},
  };
  if (!search) options.waitForSelector = {selector: plan.selector, timeout: 8000};
  if (plan.kind === 'form') {
    const args = [plan.url, plan.selector, plan.action, plan.body].map(x => JSON.stringify(x));
    options.addScriptTag = [{content: '(' + readSeries.toString() + ')(' + args.join(',') + ')'}];
    options.waitForTimeout = 1800;
  }
  return options;
}

export function readRendered(plan, html) {
  if (typeof html !== 'string' || !html) return;
  if (plan.kind !== 'form') return html;
  const match = /<pre id="miru-series-result">([^<]+)<\/pre>/.exec(html);
  if (!match) return;
  const result = decodeURIComponent(match[1]);
  if (result.length > 524288) return;
  const data = JSON.parse(result);
  if (data && typeof data === 'object' && Object.hasOwn(data,'success')) return result;
}
