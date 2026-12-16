import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const source = fs.readFileSync(new URL('../../web/app-viewport.js', import.meta.url), 'utf8');

function fixture(ios = true) {
  const events = new Map();
  const listen = (name, handler) => events.set(name, handler);
  const view = {localName: 'flutter-view', getBoundingClientRect: () => ({left: 5, top: 16})};
  const viewport = {scale: 1, height: 844, addEventListener: listen};
  const document = {
    head: {}, documentElement: {clientHeight: 844}, body: {append() {}},
    querySelector: name => name === 'flutter-view' ? view : null,
    createElement: () => ({style: {}}),
  };
  const window = {
    visualViewport: viewport,
    addEventListener: listen,
    scrollTo(x, y) { this.scrollX = x; this.scrollY = y; },
  };
  let frame;
  vm.runInNewContext(source, {
    navigator: {userAgent: ios ? 'iPhone' : 'Android'},
    window, document, matchMedia: () => ({}),
    MutationObserver: class { observe() {} },
    requestAnimationFrame(fn) { frame = fn; return 1; },
    clearTimeout() {}, setTimeout() {},
  });
  function send(name, event = {}) {
    events.get(name)?.({type: name, ...event});
    const run = frame;
    frame = null;
    run?.();
  }
  function touch(type, overrides) {
    const event = {type, pointerType: 'touch', pointerId: 1, target: view,
      clientX: 80, clientY: 190, offsetX: 75, offsetY: 208, ...overrides};
    events.get(type)?.(event);
    return event.offsetY;
  }
  return {window, document, viewport, send, touch};
}

test('iOS uses current view-relative coordinates for a displaced tap and drag', () => {
  const {touch} = fixture();
  assert.equal(touch('pointerdown'), 174);
  assert.equal(touch('pointermove', {clientY: 220}), 204);
  assert.equal(touch('pointerup'), 174);
  assert.equal(touch('pointermove'), 208);
  assert.equal(touch('pointerdown', {offsetY: 174.4}), 174.4);
});

test('no offset changes for text fields, mouse, zoom or non-Apple browsers', () => {
  const {viewport, touch} = fixture();
  assert.equal(touch('pointerdown', {target: {localName: 'input'}}), 208);
  assert.equal(touch('pointerdown', {pointerType: 'mouse'}), 208);
  viewport.scale = 2;
  assert.equal(touch('pointerdown'), 208);
  assert.equal(fixture(false).touch('pointerdown'), 208);
});

test('restores the fixed page after keyboard close, rotation and fullscreen', () => {
  const {document, window, viewport, send} = fixture();
  window.scrollY = 54;
  document.activeElement = {matches: () => true};
  viewport.height = 466;
  send('resize');
  assert.equal(window.scrollY, 54);
  viewport.height = 844;
  for (const name of ['focusout', 'orientationchange', 'webkitendfullscreen', 'pageshow']) {
    window.scrollY = 54;
    send(name);
    assert.equal(window.scrollY, 0);
  }
});
