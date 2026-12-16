import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const script = readFileSync(new URL('../../web/app-links.js', import.meta.url), 'utf8');
function launch(hash) {
  const location = { hash, pathname: '/app/', search: '?lang=en' };
  const handlers = {};
  const window = { location, addEventListener(name, fn) { handlers[name] = fn; } };
  const history = { replaceState(_state, _title, url) {
    assert.equal(url, '/app/?lang=en');
    location.hash = '';
  }};
  runInNewContext(script, { window, location, history });
  const links = [];
  const register = () => window.miruReceiveLinks(uri => links.push(uri));
  const change = value => {
    location.hash = value;
    const event = { stopImmediatePropagation() {} };
    handlers.popstate(event);
    handlers.hashchange(event);
  };
  return { location, links, register, change };
}
test('removes the invite before routing and delivers cold and warm activations once', () => {
  const invite = 'mirushin://watch-party/join?code=ABC123';
  const page = launch('#open=' + encodeURIComponent(invite));
  assert.equal(page.location.hash, '');
  page.register();
  page.register();
  const title = 'mirushin://anilist/anime/21';
  page.change('#open=' + encodeURIComponent(title));
  assert.deepEqual(page.links, [invite, title]);
  assert.equal(page.location.hash, '');
});
test('preserves normal navigation and discards malformed handoffs', () => {
  const page = launch('#/discovery');
  assert.equal(page.location.hash, '#/discovery');
  page.register();
  for (const value of ['%gg', 'https://example.org', 'mirushin://' + 'x'.repeat(4096)]) {
    page.change('#open=' + value);
    assert.equal(page.location.hash, '');
  }
  page.change('#/library');
  assert.equal(page.location.hash, '#/library');
  assert.deepEqual(page.links, []);
});
