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
  // On WebKit, native high-speed playback can show only keyframes. Feed
  // compressed audio and video to MSE (or ManagedMediaSource on iPhone).
  const apple = !!globalThis.navigator?.vendor?.startsWith('Apple');
  // Safari starts sound only in a video element that a tap has started or
  // loaded before. The next episode opens by itself, so a new element would be
  // refused. Unlock one element with the first tap and keep it for every video.
  let player, taken = false;
  function newVideo() {
    const video = doc.createElement('video');
    video.playsInline = true;
    return video;
  }
  function acquireVideo() {
    if (!apple || taken) return newVideo();
    taken = true;
    player ??= newVideo();
    // Left over from the previous video.
    player.disableRemotePlayback = false;
    player.defaultPlaybackRate = player.playbackRate = 1;
    return player;
  }
  function releaseVideo(video) {
    if (presented === video) ended();
    if (video.webkitPresentationMode === pip) video.webkitSetPresentationMode('inline');
    forgetTransition(video);
    stopWaiting(video);
    video.pause();
    video.removeAttribute('src');
    video.replaceChildren();
    video.load();
    video.remove();
    if (video === player) taken = false;
  }
  if (apple) {
    const taps = ['touchend','click','keydown'];
    const unlock = () => {
      if (taken || navigator.userActivation?.isActive === false) return;
      for (const tap of taps) doc.removeEventListener(tap, unlock, true);
      player ??= newVideo();
      player.load();
    };
    for (const tap of taps) doc.addEventListener(tap, unlock, true);
  }
  // Resolves to false when the browser wants a tap before it plays.
  async function play(video) {
    const pending=waiting.get(video);
    if (pending && !pending.metadata) {
      pending.autoplay=true;
      return true;
    }
    try {
      await video.play();
    } catch (error) {
      if (error?.name === 'NotAllowedError') return false;
      // A pause or a move to the native player came first.
      if (error?.name !== 'AbortError') throw error;
    }
    return true;
  }
  const libraries = new Map();
  function loadLibrary(path,supported) {
    if (!libraries.has(path)) {
      const pending=new Promise(resolve=>{
        const script=doc.createElement('script');
        const timer=setTimeout(()=>resolve(false),5000);
        const finish=ok=>{clearTimeout(timer);resolve(ok);};
        script.onload=()=>finish(supported());
        script.onerror=()=>finish(false);
        script.src=new URL(path,doc.baseURI).href;
        doc.head.appendChild(script);
      });
      libraries.set(path,pending);
      pending.then(ok=>{if (!ok) libraries.delete(path);});
    }
    return libraries.get(path);
  }
  async function prepareHls() {
    if (!window.MediaSource && !window.ManagedMediaSource) return false;
    const supported=()=>!!window.Hls?.isSupported();
    // Keep the existing media_kit backend on other browsers. On Apple
    // platforms use a version of hls.js with ManagedMediaSource support.
    if (apple && await loadLibrary('player-libs/hls.js',supported)) return true;
    if (!window.MediaSource) return false;
    return loadLibrary('assets/packages/media_kit/assets/web/hls1.4.10.js',supported);
  }
  async function prepareMp4() {
    if (!apple || !(window.MediaSource || window.ManagedMediaSource)) return false;
    return loadLibrary('player-libs/mp4.js',()=>!!window.MiruMp4?.attach);
  }
  // On macOS, changing the rate of MSE video with audio can freeze the
  // picture or skip several frames. Keep the original player in charge of
  // sound, progress and controls. Briefly show the same buffered video
  // without an audio track until both pictures agree again.
  const transitions = new WeakMap();
  function trackVideo(video) {
    if (!apple || !window.MediaSource || !video.requestVideoFrameCallback ||
        !/Macintosh/.test(navigator.userAgent) || navigator.maxTouchPoints > 1) return;
    let mime, init, size = 0;
    const chunks = [];
    const track = {
      start(type, bytes) {
        mime = type;
        init = bytes;
        chunks.length = size = 0;
      },
      append(bytes, start, end) {
        if (!init || !bytes?.byteLength || bytes === init || !Number.isFinite(start + end)) return;
        // Retain references to compressed video only, including enough
        // history to decode from the preceding keyframe. No extra requests.
        if (chunks.length && start < chunks[chunks.length - 1].start) {
          chunks.length = size = 0;
        }
        chunks.push({bytes, start, end});
        size += bytes.byteLength;
        while (chunks.length && (size > 24 * 1024 * 1024 ||
            chunks[0].end < video.currentTime - 10)) {
          size -= chunks.shift().bytes.byteLength;
        }
      },
      change(target) {
        const time = video.currentTime;
        if (!init || !video.audioTracks?.length || !video.parentElement ||
            video.paused || video.seeking || video.readyState < 3 || doc.hidden ||
            video.webkitPresentationMode !== 'inline' || video.duration - time < 3 ||
            !Number.isFinite(video.duration) || !video.src.startsWith('blob:')) return false;
        const nearby = chunks.filter(c => c.end >= time - 10 && c.start <= time + 3);
        if (!nearby.some(c => c.start <= time + .05 && c.end >= time)) return false;
        showTransition(video, track, target, mime, [init, ...nearby.map(c => c.bytes)]);
        return true;
      },
    };
    transitions.set(video, track);
    return track;
  }
  function forgetTransition(video) {
    transitions.get(video)?.cancel?.();
    transitions.delete(video);
  }
  function setRate(video, target, temporary) {
    const track = transitions.get(video);
    video.defaultPlaybackRate = target;
    if (temporary && track?.retarget) return track.retarget(target);
    track?.cancel?.();
    if (video.playbackRate === target) return;
    if (temporary && track) {
      try {
        if (track.change(target)) return;
      } catch { track.cancel?.(); }
    }
    video.playbackRate = target;
  }
  function showTransition(video, track, target, mime, queue) {
    const from = video.playbackRate;
    const view = doc.createElement('video');
    const media = new MediaSource();
    const url = URL.createObjectURL(media);
    const events = new AbortController();
    const on = (obj, name, fn) => obj.addEventListener(name, fn, {signal:events.signal});
    let frameId, viewId, last, timeout, changed, first, previous, displayed;
    function finish(apply = true) {
      if (events.signal.aborted) return;
      events.abort();
      track.cancel = track.retarget = null;
      clearTimeout(timeout);
      if (frameId != null) video.cancelVideoFrameCallback(frameId);
      if (viewId != null) view.cancelVideoFrameCallback(viewId);
      view.remove();
      view.pause();
      view.removeAttribute('src');
      view.load();
      URL.revokeObjectURL(url);
      if (apply && changed == null) video.playbackRate = target;
    }
    // A release during preparation must never apply the pending boost.
    track.cancel = () => finish(false);
    function watch(_, frame) {
      if (events.signal.aborted) return;
      // Do not leave a stalled or throttled secondary decoder on screen.
      if (changed != null && performance.now() - displayed > 145) return finish();
      last = frame.mediaTime;
      frameId = video.requestVideoFrameCallback(watch);
    }
    function switchRate(rate) {
      // Releasing Space while the first transition is still visible should
      // keep that picture in place, even when the main decoder is behind.
      const reversing = changed != null;
      target = rate;
      first = last ?? video.currentTime;
      changed = performance.now();
      // Returning to 1x rebuilds the audio pipeline. Leave room for
      // the normal-speed picture to catch up without seeking either way.
      view.playbackRate = target === 1 ? .62 : from;
      video.playbackRate = target;
      clearTimeout(timeout);
      // Two rate changes can both be queued in WebKit after a short hold.
      timeout = setTimeout(finish, reversing ? 1800 : 950);
    }
    function show(_, frame) {
      if (events.signal.aborted) return;
      displayed = performance.now();
      if (changed == null) {
        // A single decoded frame may be a poster left over from seeking.
        if (!view.seeking && !view.paused && view.readyState >= 3) {
          const gap = frame.mediaTime - video.currentTime;
          // At high rates the decoder clock may already be a frame ahead.
          const aligned = Math.abs(gap) < .045 ||
            (Math.abs(gap) < .09 && Math.abs(frame.mediaTime - last) < .022);
          if (frame.mediaTime > previous && aligned) {
            track.retarget = switchRate;
            view.style.opacity = '1';
            switchRate(target);
          } else if (!aligned) {
            view.playbackRate = Math.max(.5, Math.min(5, from - gap * 24));
          }
        }
        previous = frame.mediaTime;
      } else if (displayed - changed > 90 && last > first + .08) {
        // currentTime may be ahead of the displayed frame during a rate
        // change. Hand back only when the presented timestamps line up.
        const gap = frame.mediaTime - last;
        if (gap < .012 && gap > -.05) return finish();
        if (gap < 0 && view.playbackRate <= target) view.playbackRate = target + .8;
        if (gap > 0 && view.playbackRate >= target) view.playbackRate = target * .62;
      }
      viewId = view.requestVideoFrameCallback(show);
    }
    for (const event of ['pause','seeking','ended','emptied','error','waiting','webkitpresentationmodechanged']) {
      on(video, event, finish);
    }
    on(doc, 'visibilitychange', finish);
    on(view, 'error', finish);
    on(view, 'ended', finish);
    on(media, 'sourceopen', () => {
      try {
        media.duration = video.duration;
        const buffer = media.addSourceBuffer(mime);
        on(buffer, 'error', finish);
        function append() {
          try {
            if (queue.length) return buffer.appendBuffer(queue.shift());
            media.endOfStream();
            // Allow for decoder start-up when seeking from a keyframe.
            const lead = video.videoHeight >= 720 ? .055 : .018;
            view.currentTime = video.currentTime + lead * from;
            view.playbackRate = from;
            view.play().catch(() => finish());
            frameId = video.requestVideoFrameCallback(watch);
            viewId = view.requestVideoFrameCallback(show);
          } catch { finish(); }
        }
        on(buffer, 'updateend', append);
        append();
      } catch { finish(); }
    });
    timeout = setTimeout(finish, 180);
    view.style.cssText = 'position:absolute;inset:0;width:100%;height:100%;pointer-events:none;opacity:0';
    view.muted = true;
    view.playsInline = true;
    view.disablePictureInPicture = true;
    view.setAttribute('aria-hidden','true');
    video.after(view);
    view.src = url;
  }
  function attachMp4(element,src,failed) {
    return window.MiruMp4.attach(element,src,session=>continueNatively(session,element,src,failed),trackVideo(element));
  }
  function attachNative(element,src) {
    element.src=src;
    return {destroy() {}};
  }
  const waiting = new WeakMap();
  function stopWaiting(video) {
    waiting.get(video)?.controller.abort();
    waiting.delete(video);
  }
  function pause(video) {
    const pending=waiting.get(video);
    if (pending?.metadata) stopWaiting(video);
    else if (pending) pending.autoplay=false;
    video.pause();
  }
  function seek(video,position) {
    const pending=waiting.get(video);
    if (pending && !pending.metadata) pending.position=position;
    else video.currentTime=position;
  }
  function continueNatively(session,element,src,failed) {
    const {currentTime,paused}=element;
    const playbackRate=transitions.get(element)?.cancel ? element.defaultPlaybackRate : element.playbackRate;
    forgetTransition(element);
    session.destroy();
    // Source changes reset playbackRate. The user may release Space while
    // metadata is loading, so restore the latest requested rate.
    element.defaultPlaybackRate=playbackRate;
    element.disableRemotePlayback=false;
    // The element outlives this source. Never seek or start its next one.
    stopWaiting(element);
    const controller=new AbortController();
    const {signal}=controller;
    const pending={controller,position:currentTime,autoplay:!paused,metadata:false};
    waiting.set(element,pending);
    const finish=()=>{
      if (!signal.aborted) stopWaiting(element);
    };
    const fail=()=>{
      if (signal.aborted) return;
      finish();
      failed?.();
    };
    // After canplay the initial open deadline no longer covers a switch.
    // A native reload pauses the element, so the playing watchdog stops too.
    const timer=setTimeout(fail,15000);
    signal.addEventListener('abort',()=>clearTimeout(timer),{once:true});
    element.addEventListener('loadedmetadata',()=>{
      pending.metadata=true;
      try {
        element.playbackRate=element.defaultPlaybackRate;
        if (pending.position>0) element.currentTime=pending.position;
        if (!pending.autoplay) return finish();
        element.addEventListener('playing',finish,{once:true,signal});
        Promise.resolve(element.play()).then(finish,fail);
      } catch { fail(); }
    },{once:true,signal,capture:true});
    element.src=src;
  }
  // Once the response starts, hls.js allows up to two minutes per fragment.
  // Keep that budget for slow downloads, but retry a silent connection early.
  function bufferRunningLow(video) {
    if (video.paused !== false || !video.buffered) return false;
    const {currentTime, buffered} = video;
    for (let i = 0; i < buffered.length; ++i) {
      if (buffered.start(i) <= currentTime && currentTime < buffered.end(i)) {
        return buffered.end(i) - currentTime < 4 * Math.max(1, video.playbackRate);
      }
    }
    return true;
  }
  function fragmentLoader(Loader, video) {
    const stalled = new WeakSet();
    return class extends Loader {
      load(context, config, callbacks) {
        const segment = context.part || context.frag;
        // Give a bursty connection more time on a retry of the same segment.
        const retry = stalled.has(segment);
        let lastBytes, idleSeconds = 0, timedOut = false;
        // The fragment controller owns retries, quality switches and cleanup.
        // A seek or teardown must still be a cancellation, never a retry.
        super.load(context, config, {
          ...callbacks,
          onAbort: (...args) => timedOut
            ? callbacks.onTimeout(...args)
            : callbacks.onAbort?.(...args),
        });
        this.idleCheck = setInterval(() => {
          const {loading, loaded} = this.stats;
          // Count ticks, not wall time: a suspended tab can miss minutes.
          // Expedite only the first silent request when playback is at risk.
          // With headroom leave the first-byte deadline to hls.js.
          const urgent = !retry && bufferRunningLow(video);
          if (!loading.first && !urgent) return;
          if (loading.first && loaded !== lastBytes) {
            lastBytes = loaded;
            idleSeconds = 0;
            return;
          }
          const idleLimit = retry ? 16 : urgent ? 3 : 8;
          if (++idleSeconds < idleLimit) return;
          stalled.add(segment);
          timedOut = true;
          this.abort();
        }, 1000);
      }

      abort() {
        clearInterval(this.idleCheck);
        super.abort();
      }

      destroy() {
        clearInterval(this.idleCheck);
        super.destroy();
      }
    };
  }

  function attachHls(element,src,failed,startPosition=-1,accessDenied) {
    const hls=new window.Hls({
      enableWorker:false,preferManagedMediaSource:false,
      // Fetch the resume fragment first, even when the beginning has expired.
      startPosition,
      // Keep headroom at higher speeds without retaining the whole episode.
      maxBufferLength:40,maxMaxBufferLength:60,backBufferLength:30,
      fLoader:fragmentLoader(window.Hls.DefaultConfig.loader,element),
    });
    const track = trackVideo(element);
    if (track) {
      hls.on(window.Hls.Events.BUFFER_CODECS, (_, {video}) => {
        if (video?.initSegment) track.start(video.container + '; codecs="' + video.codec + '"', video.initSegment);
      });
      hls.on(window.Hls.Events.BUFFER_APPENDING, (_, {type, data, frag}) => {
        if (type === 'video' && frag) {
          track.append(data, frag.start, frag.start + frag.duration);
        }
      });
    }
    let ready=false, played=false, stopped=false;
    let deniedOrigin, denials=0;
    const mediaFragment=frag=>frag?.type==='main' || frag?.type==='audio';
    if (accessDenied) {
      hls.on(window.Hls.Events.FRAG_LOADED,(_,data)=>{
        if (mediaFragment(data.frag)) denials=0;
      });
      hls.on(window.Hls.Events.DESTROYING,()=>{stopped=true;});
    }
    if (apple) element.addEventListener('canplay',()=>{played=true;},{once:true});
    hls.on(window.Hls.Events.MANIFEST_PARSED,()=>{ready=true;});
    hls.on(window.Hls.Events.ERROR,(_,error)=>{
      if (stopped) return;
      // Only trust explicit HTTP status codes. CORS, native media errors,
      // text tracks and decoding failures are not evidence of an expired URL.
      if (accessDenied) {
        const code=error.response?.code;
        const fragment=error.details==='fragLoadError' && mediaFragment(error.frag);
        const playlist=['manifestLoadError','levelLoadError','audioTrackLoadError'].includes(error.details);
        const denied=code===401 || code===403;
        if (fragment && !denied) denials=0;
        if (denied && (fragment || playlist)) {
          if (fragment) {
            let origin;
            try {
              const url=error.networkDetails?.responseURL || error.response.url || error.frag.url;
              if (typeof url==='string' && url.trim()) origin=new URL(url,src).origin;
            } catch { /* No reliable origin to group failures by. */ }
            denials=origin && origin===deniedOrigin ? denials+1 : 1;
            deniedOrigin=origin;
          }
          // hls.js may make the first 4xx fatal. Do not send extra requests
          // just to reach the threshold used for a stream of nonfatal errors.
          if (error.fatal || (fragment && denials>=3)) {
            stopped=true;
            hls.stopLoad();
            accessDenied();
            return;
          }
        }
      }
      if (apple) {
        // A blocked segment is retried for half a minute before it is fatal.
        const blocked=!played && error.response?.code===0 &&
          /LoadError$/.test(error.details);
        if (error.fatal || blocked) continueNatively(hls,element,src,failed);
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
          hls = new window.Hls({enableWorker:false,preferManagedMediaSource:false,startPosition:seconds,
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
    acquireVideo, releaseVideo, play, pause, seek,
    prepareHls, attachHls, prepareMp4, attachMp4, attachNative, setRate,
    active, setFullscreen, supportsPip, togglePip,
    subscribe(listener) { listeners.add(listener); },
    unsubscribe(listener) { listeners.delete(listener); },
  });
})();
