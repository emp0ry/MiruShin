// On iPhone, let WebKit present the playing video with iOS controls.
// Other devices keep the Flutter controls when page fullscreen is available.
(() => {
  const doc = document;
  const root = doc.documentElement;
  const video = () => doc.querySelector('flutter-view video') || doc.querySelector('video');
  const iphone = /iPhone|iPod/i.test(globalThis.navigator?.userAgent || '');
  const pip = 'picture-in-picture';
  let presented = null;
  const element = () => doc.fullscreenElement || doc.webkitFullscreenElement;
  const active = () => element() === root || !!presented;
  const listeners = new Set();
  const notify = () => listeners.forEach(listener => listener(active()));
  for (const name of ['fullscreenchange', 'webkitfullscreenchange']) {
    doc.addEventListener(name, notify);
  }

  function supportsMode(v, mode) {
    try {
      return typeof v?.webkitSetPresentationMode === 'function' &&
        v.webkitSupportsPresentationMode?.(mode) === true;
    } catch { return false; }
  }

  function forgetVideo() {
    if (!presented) return;
    presented.removeEventListener('webkitendfullscreen', ended);
    presented.removeEventListener('webkitpresentationmodechanged', modeChanged);
    presented.removeEventListener('enterpictureinpicture', ended);
    presented.removeEventListener('emptied', ended);
    presented = null;
  }
  function modeChanged() {
    if (presented?.webkitPresentationMode !== 'fullscreen') ended();
  }
  function ended() {
    forgetVideo();
    notify();
  }

  function enterVideo(v) {
    if (!v?.readyState) return false;
    const enter = v.webkitEnterFullscreen || v.webkitEnterFullScreen;
    const canEnter = typeof enter === 'function' && v.webkitSupportsFullscreen !== false;
    if (!canEnter && !supportsMode(v, 'fullscreen')) return false;
    presented = v;
    v.addEventListener('webkitendfullscreen', ended);
    v.addEventListener('webkitpresentationmodechanged', modeChanged);
    v.addEventListener('enterpictureinpicture', ended);
    v.addEventListener('emptied', ended);
    try {
      // Keep the original user gesture and the current playback session.
      if (canEnter) enter.call(v);
      else v.webkitSetPresentationMode('fullscreen');
      return true;
    } catch {
      forgetVideo();
      return false;
    }
  }

  async function setFullscreen(enabled) {
    if (enabled === active()) return active();
    try {
      if (!enabled) {
        if (presented) {
          const exit = presented.webkitExitFullscreen || presented.webkitExitFullScreen;
          if (exit) exit.call(presented);
          else presented.webkitSetPresentationMode('inline');
        } else if (element() === root) {
          await (doc.exitFullscreen || doc.webkitExitFullscreen).call(doc);
        }
      } else if (iphone && enterVideo(video())) {
        return active();
      } else if (root.requestFullscreen && doc.fullscreenEnabled !== false) {
        await root.requestFullscreen();
      } else if (root.webkitRequestFullscreen && doc.webkitFullscreenEnabled !== false) {
        await root.webkitRequestFullscreen();
      } else if (!iphone) {
        enterVideo(video());
      }
    } catch (_) {
      // A policy rejection or a lost user gesture must not flip the icon.
    }
    return active();
  }

  const standardPip = () => !!doc.pictureInPictureEnabled &&
    typeof HTMLVideoElement.prototype.requestPictureInPicture === 'function';
  function supportsPip() {
    const v = video();
    return !v?.disablePictureInPicture && (standardPip() || supportsMode(v, pip));
  }
  async function togglePip() {
    const v = presented || video();
    if (!v?.readyState || v.disablePictureInPicture) return false;
    try {
      if (doc.pictureInPictureElement === v && doc.exitPictureInPicture) {
        await doc.exitPictureInPicture();
      } else if (v.webkitPresentationMode === pip && v.webkitSetPresentationMode) {
        v.webkitSetPresentationMode('inline');
      } else if (standardPip()) {
        await v.requestPictureInPicture();
      } else if (supportsMode(v, pip)) {
        v.webkitSetPresentationMode(pip);
      } else {
        return false;
      }
      return true;
    } catch (_) { return false; }
  }
  // Chromium can advertise native HLS yet fail while parsing the first
  // transport segments. WebKit plays native HLS, but above 2x it only shows
  // about one frame a second. MSE has neither problem. iPhone has no
  // MediaSource and stays on native HLS.
  const apple = !!globalThis.navigator?.vendor?.startsWith('Apple');
  let library;
  async function prepareHls() {
    if (!window.MediaSource) return false;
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
  // The native player of WebKit also takes streams without CORS and codecs
  // that MSE lacks. Continue there from the same moment, at a speed it can show.
  function continueNatively(hls,element,src) {
    const {currentTime,paused,playbackRate}=element;
    hls.destroy();
    element.addEventListener('loadedmetadata',()=>{
      element.playbackRate=Math.min(playbackRate,2);
      if (currentTime>0) element.currentTime=currentTime;
      if (!paused) element.play()?.catch(()=>{});
    },{once:true});
    element.src=src;
  }
  function attachHls(element,src,failed) {
    const hls=new window.Hls({enableWorker:false,maxBufferLength:20,maxMaxBufferLength:45});
    let ready=false, played=false;
    if (apple) element.addEventListener('canplay',()=>{played=true;},{once:true});
    hls.on(window.Hls.Events.MANIFEST_PARSED,()=>{ready=true;});
    hls.on(window.Hls.Events.ERROR,(_,error)=>{
      if (apple) {
        // A blocked segment is retried for half a minute before it is fatal.
        const blocked=!played && error.response?.code===0 &&
          /LoadError$/.test(error.details);
        if (error.fatal || blocked) continueNatively(hls,element,src);
        return;
      }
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
  // Keep scrubbing separate from playback. Reuse one muted, detached video
  // for adjacent seeks. Never read a canvas without CORS approval.
  function createPreview() {
    let preview, hls, current, cancelPending, idle;
    const cancel = () => cancelPending?.();
    function dispose() {
      cancel();
      clearTimeout(idle);
      hls?.destroy();
      hls = current = undefined;
      if (preview) {
        preview.removeAttribute('src');
        preview.load();
        preview = undefined;
      }
    }
    async function frame(url, playlist, seconds) {
      cancel();
      clearTimeout(idle);
      if (current !== url || preview?.error) dispose();
      if (!preview) {
        preview = doc.createElement('video');
        preview.muted = true;
        preview.playsInline = true;
        preview.preload = 'auto';
        preview.crossOrigin = 'anonymous';
        preview.disablePictureInPicture = true;
        preview.disableRemotePlayback = true;
        current = url;
      }
      const v = preview;
      return new Promise(resolve => {
        let finished = false, seeking = false, encoding = false;
        function finish(result) {
          if (finished) return;
          finished = true;
          clearTimeout(timeout);
          cancelPending = null;
          v.onloadedmetadata = v.onseeked = v.onloadeddata = v.onerror = null;
          idle = setTimeout(dispose,15000);
          resolve(result);
        }
        const fail = () => finish(null);
        const timeout = setTimeout(fail,4500);
        cancelPending = fail;
        v.onerror = fail;
        const capture = () => {
          if (finished || !seeking || encoding || v.seeking || v.readyState<2 || !v.videoWidth || !v.videoHeight) return;
          encoding = true;
          try {
            const canvas = doc.createElement('canvas');
            const scale = Math.min(320/v.videoWidth,180/v.videoHeight,1);
            const width = canvas.width = Math.max(1,Math.round(v.videoWidth*scale));
            const height = canvas.height = Math.max(1,Math.round(v.videoHeight*scale));
            canvas.getContext('2d').drawImage(v,0,0,width,height);
            canvas.toBlob(async blob => {
              try {
                const bytes = new Uint8Array(await blob.arrayBuffer());
                finish({bytes,width,height});
              } catch { fail(); }
            },'image/jpeg',0.76);
          } catch { fail(); }
        };
        const seek = () => {
          if (seeking || finished || v.readyState<1) return;
          const target = Math.max(0,Math.min(seconds,v.duration-0.1));
          seeking = true;
          try {
            if (Math.abs(v.currentTime-target)>0.01) v.currentTime = target;
            capture();
          } catch { fail(); }
        };
        v.onloadedmetadata = seek;
        v.onloadeddata = v.onseeked = capture;
        if (v.readyState>=1) return seek();
        if (v.src || hls) return;
        if (!playlist) { v.src=url; return; }
        prepareHls().then(useMse => {
          if (finished || preview!==v) return;
          if (!useMse) { v.src=url; return; }
          hls = new window.Hls({enableWorker:false,startPosition:seconds,
            startLevel:0,maxBufferLength:2,maxMaxBufferLength:8,backBufferLength:0});
          hls.on(window.Hls.Events.ERROR,(_,err)=>{
            if (err.fatal && preview===v) {
              v.onerror?.();
              dispose();
            }
          });
          hls.attachMedia(v);
          hls.loadSource(url);
        }).catch(fail);
      });
    }
    return {frame,cancel,dispose};
  }
  window.miruPlayer = Object.freeze({
    createPreview,
    prepareHls, attachHls,
    active, setFullscreen, supportsPip, togglePip,
    subscribe(listener) { listeners.add(listener); },
    unsubscribe(listener) { listeners.delete(listener); },
  });
})();
