import assert from 'node:assert/strict';
import {test} from 'node:test';
import {setImmediate} from 'node:timers/promises';
import {attach} from './mp4.mjs';

function fixture(t, fetch) {
  let source;
  class ManagedMediaSource extends EventTarget {
    readyState = 'open';
    constructor() { super(); source = this; }
  }
  const previous = globalThis.window;
  globalThis.window = {ManagedMediaSource};
  t.after(() => {
    if (previous === undefined) delete globalThis.window;
    else globalThis.window = previous;
  });
  const revoke = t.mock.method(URL, 'revokeObjectURL', () => {});
  t.mock.method(URL, 'createObjectURL', () => 'blob:movie');
  const network = t.mock.method(globalThis, 'fetch', fetch);
  const video = Object.assign(new EventTarget(), {buffered:{length:0}, currentTime:0});
  const fallback = t.mock.fn(session => session.destroy());
  const session = attach(video, 'https://media.example/movie.mp4', fallback);
  t.after(session.destroy);
  assert.equal(video.disableRemotePlayback, true);
  assert.equal(video.src, 'blob:movie');
  source.dispatchEvent(new Event('sourceopen'));
  return {video, session, network, fallback, revoke};
}

test('a server that ignores Range falls back without downloading the whole file', async t => {
  const cancel = t.mock.fn();
  const f = fixture(t, async () => ({
    status:200, headers:new Headers({'Content-Length':'1000000000'}), body:{cancel},
  }));
  await setImmediate();
  assert.equal(f.network.mock.calls[0].arguments[1].headers.Range, 'bytes=0-524287');
  assert.equal(cancel.mock.callCount(), 1);
  assert.equal(f.fallback.mock.callCount(), 1);
  f.video.dispatchEvent(new Event('timeupdate'));
  f.session.destroy();
  assert.equal(f.network.mock.callCount(), 1);
  assert.equal(f.revoke.mock.callCount(), 1);
});

test('closing the player cancels the only outstanding range and prevents late fallback', async t => {
  const f = fixture(t, (_, {signal}) => new Promise((_, reject) => {
    signal.addEventListener('abort', () => reject(signal.reason));
  }));
  f.video.dispatchEvent(new Event('timeupdate'));
  assert.equal(f.network.mock.callCount(), 1);
  f.session.destroy();
  await setImmediate();
  assert.equal(f.network.mock.calls[0].arguments[1].signal.aborted, true);
  assert.equal(f.fallback.mock.callCount(), 0);
  assert.equal(f.revoke.mock.callCount(), 1);
});
