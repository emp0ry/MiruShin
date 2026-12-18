import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

test('only the logo appears at startup and leaves on the first frame', () => {
  const html = readFileSync(new URL('../../web/index.html', import.meta.url), 'utf8');
  const body = html.split('<body>')[1].split('</body>')[0];
  assert.match(body, /<picture id="splash">/);
  assert.doesNotMatch(body, /splash-branding|A New Way to Watch\./i);
  const remove = readFileSync(new URL('../../web/splash/remove.js', import.meta.url), 'utf8');
  const window = new EventTarget();
  const removed = [];
  const document = {getElementById: id => ({remove: () => removed.push(id)})};
  runInNewContext(remove, {window,document});
  assert.deepEqual(removed, []);
  window.dispatchEvent(new Event('flutter-first-frame'));
  assert.deepEqual(removed, ['splash']);
});
