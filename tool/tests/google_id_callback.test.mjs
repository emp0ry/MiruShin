import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';

const source = readFileSync(new URL('../../web/id-callback.js', import.meta.url),'utf8');
const attempt = '003abee3-dc0b-4ae9-9401-1eeb24be2ff8';
const code = 'test-code-123';
const path = '/app/id-callback.html';
function deliver(origin, query, route = path, opener = true) {
  let sent = [];
  const location = new URL(origin + route + '?' + query);
  const history = {replaceState(_s, _t, target) {location.href = new URL(target, location).href;}};
  const window = {opener: opener && {postMessage: (...args) => sent.push(args)}};
  runInNewContext(source,{URLSearchParams,location,window,history});
  assert.equal(location.href, origin + route);
  runInNewContext(source,{URLSearchParams,location,window,history});
  return sent;
}
const live = 'https://mirushin.emp0ry.com';
const local = 'http://127.0.0.1:7357';
const good = 'attempt=' + attempt + '&code=' + code;
for (const origin of [live,local]) {
  test('returns one attempt-bound code and scrubs history on ' + origin,()=>{
    assert.deepEqual(deliver(origin,good),[['mirushin-id-google:'+attempt+':'+code,origin]]);
    for (const bad of [good+'&code=duplicate',good+'&extra=1',good+'#fragment','attempt='+attempt+'&error=access_denied']) {
      assert.deepEqual(deliver(origin,bad),[['mirushin-id-google:'+attempt+':cancel',origin]]);
    }
    for (const bad of [good+'&attempt='+attempt,'code='+code,'attempt=bogus&code='+code]) {
      assert.deepEqual(deliver(origin,bad),[]);
    }
  });
}
test('fails closed on other routes, ports, origins and missing opener',()=>{
  for (const origin of ['http://127.0.0.1:7358', 'https://example.org',live+'.example.org','http://localhost:7357']) {
    assert.deepEqual(deliver(origin,good),[]);
  }
  assert.deepEqual(deliver(live,good,'/id-callback.html'),[]);
  assert.deepEqual(deliver(local,good,path,false),[]);
});

test('a disconnected popup can use only its one-time same-origin channel', () => {
  const binding = '8b016688-af97-45ed-81b5-21960737da2f';
  const key = 'mirushin-id-google:' + attempt;
  const storage = new Map([[key, binding]]);
  const sent = [];
  const window = {
    opener: null,
    sessionStorage: {
      getItem: name => storage.get(name),
      removeItem: name => storage.delete(name),
    },
    BroadcastChannel: class {
      constructor(name) { this.name = name; }
      postMessage(data) { sent.push([this.name, data]); }
      close() { this.closed = true; }
    },
    close() { this.closed = true; }
  };
  function callback(query, origin = local) {
    const location = new URL(origin + path + '?' + query);
    const history = {replaceState(_s, _t, target) {location.href = new URL(target, location).href;}};
    runInNewContext(source, {URLSearchParams, location, window, history});
    assert.equal(location.href, origin + path);
  }
  callback(good, 'https://example.org');
  callback(good + '&attempt=' + attempt);
  callback(good.replace(attempt, binding));
  assert.deepEqual(sent, []);
  callback(good);
  callback(good);
  assert.equal(window.closed, true);
  assert.equal(storage.size, 0);
  assert.deepEqual(sent, [['mirushin-id-google:' + binding, key + ':' + code]]);
  storage.set(key, binding);
  callback(good + '#fragment');
  assert.equal(sent[1][1], key + ':cancel');
  storage.set(key, 'invalid');
  callback(good);
  assert.equal(sent.length, 2);
});

test('the page follows the browser language', () => {
  for (const [language, expected] of [['ru-RU', 'Доступ разрешён'], ['ja', 'アクセスが許可されました'], ['de', 'Access approved'], [undefined, 'Access approved']]) {
    const elements = {status: {}, message: {}};
    const window = {
      navigator: {language},
      opener: {postMessage() {}},
      document: {getElementById: id => elements[id], documentElement: {setAttribute(name, value) { elements[name] = value; }}},
    };
    runInNewContext(source, {URLSearchParams, window, history: {replaceState() {}}, location: new URL(local + path + '?' + good)});
    assert.equal(elements.status.textContent, expected);
    assert.equal(elements.lang, language?.slice(0, 2) === 'de' || !language ? 'en' : language.slice(0, 2));
  }
});
