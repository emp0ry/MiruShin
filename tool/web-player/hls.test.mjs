import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {test} from 'node:test';
import vm from 'node:vm';

const player = readFileSync(new URL('../../web/player.js', import.meta.url), 'utf8');
const library = readFileSync(new URL('./node_modules/hls.js/dist/hls.min.js', import.meta.url), 'utf8');

// Run the bundled loader against a controlled XHR. No media decoder or CDN.
function fixture(t, startPosition) {
  t.mock.timers.enable({apis:['setInterval', 'setTimeout']});
  let xhr;
  class Request {
    constructor() { xhr = this; }
    open() { this.readyState = 1; }
    send() {}
    abort() { this.aborted = true; }
    headers() { this.readyState = 2; this.onreadystatechange(); }
    progress(loaded) { this.onprogress({loaded}); }
    finish() {
      this.status = 200;
      this.response = new ArrayBuffer(1024);
      this.readyState = 4;
      this.onreadystatechange();
    }
  }
  const scope = vm.createContext({
    document:new EventTarget(), navigator:{vendor:'Apple Computer, Inc.'},
    XMLHttpRequest:Request, URL, performance, setInterval, clearInterval,
    setTimeout, clearTimeout, AbortController,
  });
  scope.window = scope.self = scope;
  vm.runInContext(library, scope);
  // Keep the actual Hls configuration and loader, skip playlist and MSE setup.
  scope.Hls.prototype.attachMedia = () => {};
  scope.Hls.prototype.loadSource = () => {};
  vm.runInContext(player, scope);
  const video = new EventTarget();
  const hls = scope.miruPlayer.attachHls(video, 'https://media.example/video.m3u8', assert.fail, startPosition);
  t.after(() => hls.destroy());

  function request(frag = {}) {
    const loader = new hls.config.fLoader(hls.config);
    const events = [];
    // hls.js releases each fragment loader from its terminal callback.
    const done = kind => () => { events.push(kind); loader.destroy(); };
    const policy = hls.config.fragLoadPolicy.default;
    loader.load({frag, url:'https://media.example/1.ts', responseType:'arraybuffer'}, {
      loadPolicy:{...policy, timeoutRetry:null, errorRetry:null},
      timeout:policy.maxLoadTimeMs,
    }, {
      onSuccess:done('success'), onError:done('error'),
      onAbort:done('abort'), onTimeout:done('timeout'),
    });
    return {xhr, loader, events};
  }
  return {video, hls, request, tick:seconds => t.mock.timers.tick(seconds * 1000)};
}

test('a partial HLS fragment times out once, with extra grace on its retry', t => {
  const {request, tick} = fixture(t);
  const frag = {};
  const first = request(frag);
  first.xhr.headers();
  first.xhr.progress(256);
  tick(9);
  assert.equal(first.xhr.aborted, true);
  assert.deepEqual(first.events, ['timeout']);

  const retry = request(frag);
  retry.xhr.headers();
  retry.xhr.progress(256);
  const other = request();
  other.xhr.headers();
  tick(12);
  assert.deepEqual(other.events, ['timeout']);
  assert.deepEqual(retry.events, []);
  retry.xhr.finish();
  tick(130);
  assert.deepEqual(retry.events, ['success']);
  assert.deepEqual(first.events, ['timeout']);
});

test('a slow HLS transfer can keep progressing well beyond the idle limit', t => {
  const {request, tick} = fixture(t);
  const slow = request();
  tick(8);
  slow.xhr.headers();
  for (let bytes = 1; bytes <= 10; bytes++) {
    tick(7);
    slow.xhr.progress(bytes);
  }
  slow.xhr.finish();
  tick(130);
  assert.deepEqual(slow.events, ['success']);
});

test('a stall after progress restarts the idle clock, duplicate counts do not', t => {
  const {request, tick} = fixture(t);
  const {xhr, events} = request();
  xhr.headers();
  xhr.progress(10);
  tick(6);
  xhr.progress(20);
  tick(6);
  xhr.progress(20);
  assert.deepEqual(events, []);
  tick(3);
  assert.deepEqual(events, ['timeout']);
});

test('seeking and closing cancel pending HLS checks without a retry', t => {
  const {request, tick} = fixture(t);
  const seek = request(), close = request();
  seek.xhr.headers();
  close.xhr.headers();
  tick(7);
  seek.loader.abort();
  close.loader.destroy();
  tick(130);
  assert.deepEqual(seek.events, ['abort']);
  assert.deepEqual(close.events, []);
  assert.ok(seek.xhr.aborted && close.xhr.aborted);
});

test('the original first-byte timeout still applies before any headers arrive', t => {
  const {request, tick} = fixture(t);
  const {xhr, events} = request();
  tick(9);
  assert.deepEqual(events, []);
  tick(2);
  assert.equal(xhr.aborted, true);
  assert.deepEqual(events, ['timeout']);
  tick(130);
  assert.deepEqual(events, ['timeout']);
});

test('a repeated interruption is bounded even when only headers arrive', t => {
  const {request, tick} = fixture(t);
  const frag = {};
  const first = request(frag);
  first.xhr.headers();
  tick(9);
  assert.deepEqual(first.events, ['timeout']);
  const retry = request(frag);
  retry.xhr.headers();
  tick(16);
  assert.deepEqual(retry.events, []);
  tick(1);
  assert.deepEqual(retry.events, ['timeout']);
});

test('resume loads the saved HLS position with bounded forward and back buffers', t => {
  const {hls} = fixture(t, 72.25);
  assert.equal(hls.config.startPosition, 72.25);
  assert.ok(hls.config.maxBufferLength >= 40);
  assert.ok(hls.config.maxMaxBufferLength <= 60);
  assert.ok(hls.config.backBufferLength <= 30);
});

test('only the current range counts, and a silent retry gets more grace', t => {
  const {video, request, tick} = fixture(t);
  Object.assign(video, {
    paused:false, currentTime:20, playbackRate:2,
    buffered:{length:2, start:i=>[10, 40][i], end:i=>[26, 80][i]},
  });
  const segment = {};
  const first = request(segment);
  first.xhr.headers();
  first.xhr.progress(200);
  tick(3);
  assert.deepEqual(first.events, []);
  tick(1);
  assert.deepEqual(first.events, ['timeout']);
  const retry = request(segment);
  retry.xhr.headers();
  tick(9);
  assert.deepEqual(retry.events, []);
  retry.xhr.finish();
  assert.deepEqual(retry.events, ['success']);
});

test('a dry playing video retries a missing first byte, a paused video waits', t => {
  const {video, request, tick} = fixture(t);
  Object.assign(video, {paused:true, buffered:{length:0}});
  const pending = request();
  tick(6);
  assert.deepEqual(pending.events, []);
  video.paused = false;
  tick(3);
  assert.deepEqual(pending.events, ['timeout']);
});

test('progress and a healthy buffer prevent early abandonment', t => {
  const {video, request, tick} = fixture(t);
  Object.assign(video, {
    paused:false, currentTime:10, playbackRate:1,
    buffered:{length:1, start:()=>0, end:()=>20},
  });
  const ongoing = request();
  ongoing.xhr.headers();
  tick(6);
  assert.deepEqual(ongoing.events, []);
  video.currentTime = 19;
  for (let i = 1; i <= 8; i++) {
    ongoing.xhr.progress(i);
    tick(3);
  }
  ongoing.xhr.finish();
  assert.deepEqual(ongoing.events, ['success']);
});
