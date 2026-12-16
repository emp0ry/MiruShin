// Keep the Flutter controls with the video. On iPhones without document
// fullscreen, WebKit can present just the active video with system controls.
(() => {
  const doc = document;
  const root = doc.documentElement;
  const video = () => doc.querySelector('flutter-view video') || doc.querySelector('video');
  let presented = null;
  const element = () => doc.fullscreenElement || doc.webkitFullscreenElement;
  const active = () => element() === root || !!presented;
  const listeners = new Set();
  const notify = () => listeners.forEach(listener => listener(active()));
  for (const name of ['fullscreenchange', 'webkitfullscreenchange']) {
    doc.addEventListener(name, notify);
  }

  function forgetVideo() {
    if (!presented) return;
    presented.removeEventListener('webkitendfullscreen', ended);
    presented.removeEventListener('emptied', ended);
    presented = null;
  }
  function ended() {
    forgetVideo();
    notify();
  }
  async function setFullscreen(enabled) {
    if (enabled === active()) return active();
    try {
      if (!enabled) {
        if (presented) {
          presented.webkitExitFullscreen();
        } else if (element() === root) {
          await (doc.exitFullscreen || doc.webkitExitFullscreen).call(doc);
        }
      } else if (root.requestFullscreen && doc.fullscreenEnabled !== false) {
        await root.requestFullscreen();
      } else if (root.webkitRequestFullscreen && doc.webkitFullscreenEnabled !== false) {
        await root.webkitRequestFullscreen();
      } else {
        const v = video();
        if (!v?.webkitEnterFullscreen || !v.readyState || v.webkitSupportsFullscreen === false) return false;
        presented = v;
        v.addEventListener('webkitendfullscreen', ended);
        v.addEventListener('emptied', ended);
        try { v.webkitEnterFullscreen(); }
        catch (_) { forgetVideo(); }
      }
    } catch (_) {
      // A policy rejection or a lost user gesture must not flip the icon.
    }
    return active();
  }
  const supportsPip = () => !!doc.pictureInPictureEnabled &&
    typeof HTMLVideoElement.prototype.requestPictureInPicture === 'function';
  async function togglePip() {
    const v = video();
    if (!v || !supportsPip() || !v.readyState || v.disablePictureInPicture) return false;
    try {
      if (doc.pictureInPictureElement === v) await doc.exitPictureInPicture();
      else await v.requestPictureInPicture();
      return true;
    } catch (_) { return false; }
  }
  window.miruPlayer = Object.freeze({
    active, setFullscreen, supportsPip, togglePip,
    subscribe(listener) { listeners.add(listener); },
    unsubscribe(listener) { listeners.delete(listener); },
  });
})();
