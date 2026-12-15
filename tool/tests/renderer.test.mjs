import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const script = fs.readFileSync(new URL('../../web/flutter_bootstrap.js', import.meta.url), 'utf8')
  .replace('{{flutter_js}}', '').replace('{{flutter_build_config}}', '');

for (const [vendor, userAgent, expected] of [
  ['Apple Computer, Inc.', 'Macintosh AppleWebKit Safari', true],
  ['Google Inc.', 'iPhone AppleWebKit CriOS', true],
  ['Google Inc.', 'Macintosh AppleWebKit Chrome Safari', false],
  ['', 'Gecko Firefox', false],
]) {
  test('CanvasKit startup and deep links on ' + userAgent, () => {
    for (const hash of ['', '#/profile']) {
      let loads = 0, redirect;
      const context = {
        URL, navigator: {vendor, userAgent},
        document: {baseURI: 'https://example.org/app/'},
        location: {pathname: '/app/discovery', search: '?focus=search', hash},
        history: {replaceState: (_, __, path) => { redirect = path; }},
        _flutter: {loader: {load({config}) {
          loads++;
          assert.equal(config.canvasKitForceCpuOnly, expected);
          assert.equal(config.canvasKitBaseUrl, 'https://example.org/app/canvaskit/');
        }}},
      };
      vm.runInNewContext(script, context);
      assert.equal(loads, 1);
      assert.equal(context.mirushinSoftwareCanvas, expected);
      assert.equal(redirect, hash ? undefined : '/app/#/discovery?focus=search');
    }
  });
}
