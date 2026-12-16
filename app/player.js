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
  // Chromium can advertise native HLS yet fail while parsing the first
  // transport segments. Prefer MSE there. Keep native HLS on Apple devices.
  let library;
  async function prepareHls() {
    const native=doc.createElement('video').canPlayType('application/vnd.apple.mpegurl');
    if ((native && navigator.vendor.startsWith('Apple')) || !window.MediaSource) return false;
    if (!library) {
      library=new Promise(resolve=>{
        const script=doc.createElement('script');
        const timer=setTimeout(()=>resolve(false),5000);
        const finish=ok=>{clearTimeout(timer);resolve(ok);};
        script.onload=()=>finish(!!window.Hls?.isSupported());
        script.onerror=()=>finish(false);
        // The pinned media_kit package ships this asset in the app bundle.
        script.src=new URL('assets/packages/media_kit/assets/web/hls1.4.10.js',doc.baseURI).href;
        doc.head.appendChild(script);
      });
    }
    const supported=await library;
    if (!supported) library=null;
    return supported;
  }
  function attachHls(element,src,failed) {
    const hls=new window.Hls({enableWorker:false,maxBufferLength:20,maxMaxBufferLength:45});
    let ready=false;
    hls.on(window.Hls.Events.MANIFEST_PARSED,()=>{ready=true;});
    hls.on(window.Hls.Events.ERROR,(_,error)=>{
      if (!error.fatal) return;
      // A native video element can sometimes load a non-CORS playlist.
      if (!ready && error.details==='manifestLoadError' &&
          !error.response?.code && element.canPlayType('application/vnd.apple.mpegurl')) {
        hls.destroy();
        element.src=src;
        return;
      }
      failed();
    });
    hls.attachMedia(element);
    hls.loadSource(src);
    return hls;
  }
  window.miruPlayer = Object.freeze({
    prepareHls, attachHls,
    active, setFullscreen, supportsPip, togglePip,
    subscribe(listener) { listeners.add(listener); },
    unsubscribe(listener) { listeners.delete(listener); },
  });
})();
