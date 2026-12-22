import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { test } from 'node:test';

const folder = new URL('../old-address/', import.meta.url);
const targets = {
  'index.html': 'https://mirushin.emp0ry.com/',
  'privacy.html': 'https://mirushin.emp0ry.com/privacy.html',
  'legal.html': 'https://mirushin.emp0ry.com/legal.html',
  '404.html': 'https://mirushin.emp0ry.com/',
};

test('every page of the old address leads to the matching new one', () => {
  assert.deepEqual(readdirSync(folder).sort(), Object.keys(targets).sort());
  for (const [file, url] of Object.entries(targets)) {
    const html = readFileSync(new URL(file, folder), 'utf8');
    assert.ok(html.includes(`<link rel="canonical" href="${url}">`), file);
    assert.ok(html.includes(`<meta http-equiv="refresh" content="0; url=${url}">`), file);
    assert.ok(html.includes(`<a href="${url}">`), file);
    assert.doesNotMatch(html, /noindex/);
  }
});
