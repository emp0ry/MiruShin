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
  const context = {document, window: {}, HTMLVideoElement};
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
