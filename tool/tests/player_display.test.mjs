import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const script = fs.readFileSync(new URL('../../web/player.js', import.meta.url), 'utf8');

function fixture() {
  class HTMLVideoElement extends EventTarget {
    readyState = 4;
  }
  const video = new HTMLVideoElement();
  const root = {};
  const document = Object.assign(new EventTarget(), {
    documentElement: root,
    querySelector: () => video,
  });
  const context = {document, window: {}, HTMLVideoElement, setTimeout, clearTimeout};
  vm.runInNewContext(script, context);
  return {document, root, video, player: context.window.miruPlayer};
}

test('fullscreen starts during user input and external exits update the controls', async () => {
  const {document, root, player} = fixture();
  const states = [];
  const listener = state => states.push(state);
  player.subscribe(listener);
  root.requestFullscreen = async () => {
    document.fullscreenElement = root;
    document.dispatchEvent(new Event('fullscreenchange'));
  };
  const result = player.setFullscreen(true);
  assert.equal(player.active(), true);
  assert.equal(await result, true);
  document.fullscreenElement = null;
  document.dispatchEvent(new Event('fullscreenchange'));
  player.unsubscribe(listener);
  document.dispatchEvent(new Event('fullscreenchange'));
  assert.deepEqual(states, [true, false]);
});

test('denied fullscreen and another element never become player fullscreen', async () => {
  const {document, root, player} = fixture();
  root.requestFullscreen = async () => { throw new Error('denied'); };
  assert.equal(await player.setFullscreen(true), false);
  document.fullscreenElement = {};
  let exits = 0;
  document.exitFullscreen = () => exits++;
  assert.equal(await player.setFullscreen(false), false);
  assert.equal(exits, 0);
});

test('prefixed WebKit prefers the page and preserves app controls', async () => {
  const {document, root, player} = fixture();
  root.webkitRequestFullscreen = () => { document.webkitFullscreenElement = root; };
  document.webkitExitFullscreen = () => { document.webkitFullscreenElement = null; };
  assert.equal(await player.setFullscreen(true), true);
  assert.equal(await player.setFullscreen(false), false);
});

test('native video fullscreen ends on dismissal or source teardown', async () => {
  const {video, player} = fixture();
  let enters = 0;
  video.webkitEnterFullscreen = () => enters++;
  video.webkitExitFullscreen = () => video.dispatchEvent(new Event('webkitendfullscreen'));
  const changes = [];
  player.subscribe(state => changes.push(state));
  assert.equal(await player.setFullscreen(true), true);
  assert.equal(await player.setFullscreen(true), true);
  assert.equal(enters, 1);
  assert.equal(await player.setFullscreen(false), false);
  assert.equal(await player.setFullscreen(true), true);
  video.dispatchEvent(new Event('emptied'));
  assert.equal(player.active(), false);
  assert.deepEqual(changes, [false, false]);
  video.webkitEnterFullscreen = () => { throw new Error('blocked'); };
  assert.equal(await player.setFullscreen(true), false);
  assert.equal(player.active(), false);
});

test('picture in picture can only toggle a ready and eligible video', async () => {
  const {document, video, player} = fixture();
  assert.equal(player.supportsPip(), false);
  document.pictureInPictureEnabled = true;
  Object.getPrototypeOf(video).requestPictureInPicture = async () => {
    document.pictureInPictureElement = video;
  };
  document.exitPictureInPicture = async () => { document.pictureInPictureElement = null; };
  video.disablePictureInPicture = true;
  assert.equal(await player.togglePip(), false);
  video.disablePictureInPicture = false;
  assert.equal(await player.togglePip(), true);
  assert.equal(document.pictureInPictureElement, video);
  assert.equal(await player.togglePip(), true);
  assert.equal(document.pictureInPictureElement, null);
});

function hlsFixture(vendor) {
  const scripts=[];
  const document=Object.assign(new EventTarget(),{
    baseURI:'https://mirushin.emp0ry.com/app/',
    head:{appendChild:s=>scripts.push(s)},
    createElement:kind=>kind==='video'?{canPlayType:()=>'maybe'}:{},
  });
  class Hls {
    static isSupported(){return true;}
    static Events={MANIFEST_PARSED:'parsed',ERROR:'error'};
    listeners={};
    on(type,listener){this.listeners[type]=listener;}
    attachMedia(video){this.video=video;}
    loadSource(url){this.url=url;}
    destroy(){this.destroyed=true;}
  }
  const window={MediaSource:class {},Hls};
  vm.runInNewContext(script,{window,document,navigator:{vendor},URL,setTimeout,clearTimeout});
  return {scripts,player:window.miruPlayer};
}

test('WebKit keeps native HLS, other MSE browsers lazy-load one local script',async()=>{
  const apple=hlsFixture('Apple Computer, Inc.');
  assert.equal(await apple.player.prepareHls(),false);
  assert.equal(apple.scripts.length,0);
  const {player,scripts}=hlsFixture('Google Inc.');
  const first=player.prepareHls();
  const second=player.prepareHls();
  assert.equal(scripts.length,1);
  assert.equal(scripts[0].src,'https://mirushin.emp0ry.com/app/assets/packages/media_kit/assets/web/hls1.4.10.js');
  scripts[0].onload();
  assert.equal(await first,true);
  assert.equal(await second,true);
});

test('only a failed manifest network read can fall back to native HLS',()=>{
  const {player}=hlsFixture('Google Inc.');
  const url='https://media.example.org/playlist.m3u8';
  let failures=0;
  for(const parsed of [false,true]){
    const video={canPlayType:()=>'maybe'};
    const hls=player.attachHls(video,url,()=>failures++);
    assert.equal(hls.video,video);
    assert.equal(hls.url,url);
    if(parsed) hls.listeners.parsed();
    hls.listeners.error(null,{fatal:false});
    assert.equal(video.src,undefined);
    hls.listeners.error(null,{fatal:true,details:'manifestLoadError',response:{code:0}});
    assert.equal(video.src,parsed?undefined:url);
    assert.equal(!!hls.destroyed,!parsed);
  }
  assert.equal(failures,1);
});

test('seek preview cancels stale work, scales a detached frame and releases the decoder', async () => {
  const {document, video, player} = fixture();
  const decoder = {
    readyState: 0, currentTime: 0, duration: 30, videoWidth: 1920, videoHeight: 1080,
    removeAttribute(name) { delete this[name]; },
    load() { this.released = true; },
  };
  const canvas = {
    getContext: () => ({drawImage(source) { assert.equal(source, decoder); }}),
    toBlob: cb => cb(new Blob([new Uint8Array([1,2,3])])),
  };
  document.createElement = name => name === 'video' ? decoder : canvas;
  const preview = player.createPreview();
  const first = preview.frame('https://example.org/a.mp4', false, 1);
  const second = preview.frame('https://example.org/a.mp4', false, 12);
  assert.equal(await first, null);
  assert.equal(decoder.crossOrigin, 'anonymous');
  assert.equal(decoder.muted, true);
  decoder.readyState = 2;
  decoder.onloadedmetadata();
  const frame = await second;
  assert.equal(decoder.currentTime, 12);
  assert.equal(video.currentTime, undefined);
  assert.deepEqual([frame.width, frame.height], [320,180]);
  assert.deepEqual(Array.from(frame.bytes), [1,2,3]);
  canvas.getContext = () => { throw new Error('protected video'); };
  assert.equal(await preview.frame('https://example.org/a.mp4', false, 18), null);
  preview.dispose();
  assert.equal(decoder.released, true);
  assert.equal(decoder.src, undefined);
});
