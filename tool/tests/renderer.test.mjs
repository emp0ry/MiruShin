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
          assert.equal(config.fontFallbackBaseUrl, 'data:,');
        }}},
      };
      vm.runInNewContext(script, context);
      assert.equal(loads, 1);
      assert.equal(context.mirushinSoftwareCanvas, expected);
      assert.equal(context.mirushinPhone, userAgent.includes('iPhone'));
      assert.equal(redirect, hash ? undefined : '/app/#/discovery?focus=search');
    }
  });
}

for (const [name, touch, green, cpu] of [
  ['accelerated desktop WebKit', 0, 255, false],
  ['broken desktop WebGL readback', 0, 0, true],
  ['iPad desktop UA', 5, 255, false],
  ['iPad fallback', 5, 0, true],
]) {
  test(name, () => {
    let probes = 0, released = 0;
    const context = {
      URL,
      navigator: {vendor: 'Apple', userAgent: 'Macintosh AppleWebKit Safari', platform: 'MacIntel', maxTouchPoints: touch},
      document: {baseURI: 'https://example.org/app/', createElement: () => ({
        getContext(type) {
          probes++;
          assert.equal(type, 'webgl2');
          return {isContextLost: () => false, clearColor() {}, clear() {}, NO_ERROR: 0,
            readPixels(...args) { args.at(-1)[1] = green; }, getError: () => 0,
            getExtension: () => ({loseContext() { released++; }})};
        },
      })},
      location: {pathname: '/app/'},
      _flutter: {loader: {load({config}) { assert.equal(config.canvasKitForceCpuOnly, cpu); }}},
    };
    vm.runInNewContext(script, context);
    assert.equal(probes, 1);
    assert.equal(context.mirushinTouch, touch > 0);
    assert.equal(context.mirushinPhone, false);
    assert.equal(released, probes);
  });
}
