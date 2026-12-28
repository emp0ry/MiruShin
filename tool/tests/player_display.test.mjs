import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const script = fs.readFileSync(new URL('../../web/player.js', import.meta.url), 'utf8');

function fixture(userAgent = '') {
  class HTMLVideoElement extends EventTarget {
    readyState = 4;
  }
  const video = new HTMLVideoElement();
  const root = {};
  const document = Object.assign(new EventTarget(), {
    documentElement: root,
    querySelector: () => video,
  });
  const context = {document, window: {}, navigator: {userAgent}, HTMLVideoElement, setTimeout, clearTimeout};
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

test('iPhone synchronously opens the current video instead of the page and follows PiP', async () => {
  const {video, root, player} = fixture('iPhone AppleWebKit Mobile Safari');
  const calls = [];
  root.requestFullscreen = () => calls.push('page');
  video.currentTime = 85;
  video.webkitEnterFullscreen = () => calls.push('video');
  const opened = player.setFullscreen(true);
  assert.deepEqual(calls, ['video']);
  assert.equal(await opened, true);
  assert.equal(video.currentTime, 85);
  video.webkitPresentationMode = 'picture-in-picture';
  video.dispatchEvent(new Event('webkitpresentationmodechanged'));
  assert.equal(player.active(), false);
  assert.equal(await player.setFullscreen(true), true);
  video.dispatchEvent(new Event('enterpictureinpicture'));
  assert.equal(player.active(), false);
});

test('unavailable or rejected iPhone fullscreen falls back to the page, iPad keeps the page first', async () => {
  for (const [agent, allowed] of [['iPhone', false], ['iPhone', true], ['iPad', true]]) {
    const {document, video, root, player} = fixture(agent);
    let attempts = 0;
    video.webkitSupportsFullscreen = allowed;
    video.webkitEnterFullscreen = () => { attempts++; throw new Error('denied'); };
    root.requestFullscreen = () => { document.fullscreenElement = root; };
    assert.equal(await player.setFullscreen(true), true);
    assert.equal(attempts, agent === 'iPhone' && allowed ? 1 : 0);
    assert.equal(document.fullscreenElement, root);
  }
});

test('WebKit-only presentation API handles fullscreen, inline and allowed PiP', async () => {
  const {video, player} = fixture('iPhone');
  video.webkitSupportsPresentationMode = mode => ['fullscreen', 'picture-in-picture'].includes(mode);
  video.webkitSetPresentationMode = mode => {
    video.webkitPresentationMode = mode;
    video.dispatchEvent(new Event('webkitpresentationmodechanged'));
  };
  assert.equal(await player.setFullscreen(true), true);
  assert.equal(video.webkitPresentationMode, 'fullscreen');
  assert.equal(await player.setFullscreen(false), false);
  assert.equal(video.webkitPresentationMode, 'inline');
  assert.equal(player.supportsPip(), true);
  assert.equal(await player.togglePip(), true);
  assert.equal(video.webkitPresentationMode, 'picture-in-picture');
  assert.equal(await player.togglePip(), true);
  assert.equal(video.webkitPresentationMode, 'inline');
  video.disablePictureInPicture = true;
  assert.equal(player.supportsPip(), false);
  assert.equal(await player.togglePip(), false);
  video.disablePictureInPicture = false;
  video.webkitSupportsPresentationMode = () => false;
  assert.equal(await player.togglePip(), false);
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

function hlsFixture(vendor,{mse=true,managed=false}={}) {
  const scripts=[];
  const document=Object.assign(new EventTarget(),{
    baseURI:'https://mirushin.emp0ry.com/app/',
    head:{appendChild:s=>scripts.push(s)},
    createElement:kind=>kind==='video'?{canPlayType:()=>'maybe'}:{},
  });
  class Hls {
    static DefaultConfig = {loader: class {}};
    static isSupported(){return true;}
    static Events={MANIFEST_PARSED:'parsed',ERROR:'error',FRAG_LOADED:'loaded',DESTROYING:'destroying'};
    listeners={};
    on(type,listener){this.listeners[type]=listener;}
    attachMedia(video){this.video=video;}
    loadSource(url){this.url=url;}
    stopLoad(){this.stopped=true;}
    destroy(){this.destroyed=true;this.listeners.destroying?.();}
  }
  const window={MediaSource:mse?class {}:undefined,Hls,
    ManagedMediaSource:managed?class {}:undefined,
    MiruMp4:{attach(video,url,fallback){return {video,url,fallback};}},
  };
  const navigator={vendor};
  vm.runInNewContext(script,{window,document,navigator,URL,AbortController,setTimeout,clearTimeout});
  return {scripts,player:window.miruPlayer,document,navigator};
}

function tapFixture(vendor) {
  const f=hlsFixture(vendor);
  const made=[];
  f.document.createElement=()=>{
    const video=Object.assign(new EventTarget(),{
      currentTime:0,paused:true,playbackRate:1,unlocked:false,plays:0,
      gesture:()=>f.navigator.userActivation.isActive,
      load(){this.unlocked||=this.gesture();this.paused=true;},
      // Like Safari: a tap has to start or load this very element first.
      play(){
        this.unlocked||=this.gesture();
        if(!this.unlocked) return Promise.reject(Object.assign(new Error('no'),{name:'NotAllowedError'}));
        this.plays++;
        this.paused=false;
        return Promise.resolve();
      },
      pause(){this.paused=true;},
      removeAttribute(name){delete this[name];},
      replaceChildren(){},
      remove(){this.removed=true;},
    });
    made.push(video);
    return video;
  };
  f.navigator.userActivation={isActive:false};
  const tap=(name='touchend')=>{
    f.navigator.userActivation.isActive=true;
    f.document.dispatchEvent(new Event(name));
    f.navigator.userActivation.isActive=false;
  };
  return {...f,made,tap};
}

test('Safari plays the next episode in the element that an earlier tap unlocked',async()=>{
  const {player,made,tap}=tapFixture('Apple Computer, Inc.');
  tap();
  assert.equal(made.length,1);
  tap('click');
  const first=player.acquireVideo();
  assert.equal(first,made[0]);
  assert.equal(await player.play(first),true);
  Object.assign(first,{src:'blob:1',disableRemotePlayback:true,playbackRate:2.5});
  player.releaseVideo(first);
  assert.deepEqual([first.src,first.paused,first.removed],[undefined,true,true]);

  const next=player.acquireVideo();
  assert.equal(next,first);
  assert.deepEqual([next.disableRemotePlayback,next.playbackRate],[false,1]);
  assert.equal(await player.play(next),true);
  // Two videos at once never share an element.
  const other=player.acquireVideo();
  assert.notEqual(other,next);
  player.releaseVideo(other);
  assert.notEqual(player.acquireVideo(),next);
});

test('a refused start asks for a tap, an interrupted one is no failure',async()=>{
  const {player,document}=tapFixture('Apple Computer, Inc.');
  // Something that is not a tap does not count.
  document.dispatchEvent(new Event('keydown'));
  const video=player.acquireVideo();
  assert.equal(await player.play(video),false);
  const fails=name=>({play:()=>Promise.reject(Object.assign(new Error('x'),{name}))});
  assert.equal(await player.play(fails('AbortError')),true);
  await assert.rejects(player.play(fails('NotSupportedError')));
});

test('other browsers keep a new element for every video',()=>{
  const {player,made,tap}=tapFixture('Google Inc.');
  tap();
  assert.equal(made.length,0);
  const first=player.acquireVideo();
  player.releaseVideo(first);
  assert.notEqual(player.acquireVideo(),first);
});

test('a native fallback never seeks or starts the video that follows it',async()=>{
  const {player,tap}=tapFixture('Apple Computer, Inc.');
  tap();
  const video=player.acquireVideo();
  const hls=player.attachHls(video,'https://media.example.org/1.m3u8',()=>assert.fail('gave up'));
  Object.assign(video,{currentTime:61,paused:false});
  hls.listeners.error(null,{fatal:true,details:'bufferAppendError'});
  assert.equal(video.src,'https://media.example.org/1.m3u8');
  player.releaseVideo(video);
  const next=player.acquireVideo();
  assert.equal(next,video);
  next.currentTime=0;
  player.attachNative(next,'https://media.example.org/2.m3u8');
  next.dispatchEvent(new Event('loadedmetadata'));
  assert.deepEqual([next.src,next.currentTime,next.plays],['https://media.example.org/2.m3u8',0,0]);
});

test('browsers without MSE or MMS use native video, others load one local script',async()=>{
  const iphone=hlsFixture('Apple Computer, Inc.',{mse:false});
  assert.equal(await iphone.player.prepareHls(),false);
  assert.equal(await iphone.player.prepareMp4(),false);
  assert.equal(iphone.scripts.length,0);
  const mac=hlsFixture('Apple Computer, Inc.');
  const ready=mac.player.prepareHls();
  assert.equal(mac.scripts[0].src,'https://mirushin.emp0ry.com/app/player-libs/hls.js');
  mac.scripts[0].onload();
  assert.equal(await ready,true);
  const {player,scripts}=hlsFixture('Google Inc.');
  assert.equal(await player.prepareMp4(),false);
  const first=player.prepareHls();
  const second=player.prepareHls();
  assert.equal(scripts.length,1);
  assert.equal(scripts[0].src,'https://mirushin.emp0ry.com/app/assets/packages/media_kit/assets/web/hls1.4.10.js');
  scripts[0].onload();
  assert.equal(await first,true);
  assert.equal(await second,true);
});

test('iPhone with ManagedMediaSource uses both local players, preserving rate on fallback',async()=>{
  const {player,scripts}=hlsFixture('Apple Computer, Inc.',{mse:false,managed:true});
  const hls=player.prepareHls();
  const mp4=player.prepareMp4();
  assert.deepEqual(scripts.map(s=>new URL(s.src).pathname),
    ['/app/player-libs/hls.js','/app/player-libs/mp4.js']);
  scripts.forEach(s=>s.onload());
  assert.equal(await hls,true);
  assert.equal(await mp4,true);
  const url='https://media.example.org/file.mp4';
  const video=Object.assign(new EventTarget(),{
    currentTime:17,paused:true,playbackRate:3,disableRemotePlayback:true,
  });
  const session=player.attachMp4(video,url);
  let destroyed=false;
  session.fallback({destroy(){destroyed=true;}});
  assert.equal(destroyed,true);
  assert.equal(video.src,url);
  assert.equal(video.disableRemotePlayback,false);
  video.playbackRate=1;
  video.dispatchEvent(new Event('loadedmetadata'));
  assert.equal(video.playbackRate,3);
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

test('explicit HLS refusals refresh once without a native replay or a decoder error',()=>{
  for(const vendor of ['Google Inc.','Apple Computer, Inc.']){
    const {player}=hlsFixture(vendor);
    for (const details of ['fragLoadError','manifestLoadError','levelLoadError','audioTrackLoadError']) {
      const video=new EventTarget();
      let denied=0;
      const hls=player.attachHls(video,'https://media.example.org/list.m3u8',assert.fail,18,()=>denied++);
      const failure={details,fatal:true,frag:{type:'audio'},response:{code:403}};
      hls.listeners.error(null,failure);
      hls.listeners.error(null,failure);
      hls.listeners.error(null,{fatal:true,details:'bufferAppendError'});
      assert.equal(denied,1);
      assert.equal(hls.stopped,true);
      assert.equal(video.src,undefined);
    }
  }
});

test('only consecutive main or audio failures at one origin accumulate',()=>{
  const {player}=hlsFixture('Google Inc.');
  let denied=0;
  const hls=player.attachHls(new EventTarget(),'https://media.example.org/list.m3u8',assert.fail,-1,()=>denied++);
  const fail=(host,code=401,type='main')=>hls.listeners.error(null,{
    fatal:false,details:'fragLoadError',frag:{type},response:{code},
    networkDetails:{responseURL:'https://'+host+'.example.org/1.ts'},
  });
  for(let i=0;i<3;i++){
    hls.listeners.error(null,{fatal:false,details:'fragLoadError',frag:{type:'main'},response:{code:403}});
  }
  assert.equal(denied,0);
  fail('a'); fail('a'); fail('b'); fail('b');
  hls.listeners.loaded(null,{frag:{type:'main'}});
  fail('b'); fail('b'); fail('b',0); fail('b',403,'subtitle');
  fail('b'); fail('b',403,'audio');
  assert.equal(denied,0);
  fail('b');
  assert.equal(denied,1);
  const fresh=player.attachHls(new EventTarget(),'https://media.example.org/list.m3u8',assert.fail,-1,()=>denied++);
  fresh.destroy();
  fresh.listeners.error(null,{details:'manifestLoadError',fatal:true,response:{code:403}});
  assert.equal(denied,1);
});

test('WebKit continues a stream that MSE cannot play in its native player',()=>{
  const {player}=hlsFixture('Apple Computer, Inc.');
  const url='https://media.example.org/playlist.m3u8';
  const blocked={fatal:false,details:'fragLoadError',response:{code:0}};
  const start=()=>{
    const video=Object.assign(new EventTarget(),{
      currentTime:0,paused:true,playbackRate:1,plays:0,
      play(){this.plays++;return Promise.resolve();},
    });
    return {video,hls:player.attachHls(video,url,()=>assert.fail('gave up'))};
  };

  const cors=start();
  cors.hls.listeners.error(null,{...blocked,response:{code:503}});
  assert.equal(cors.video.src,undefined);
  cors.hls.listeners.error(null,blocked);
  assert.equal(cors.hls.destroyed,true);
  assert.equal(cors.video.src,url);
  cors.video.dispatchEvent(new Event('loadedmetadata'));

  const {video,hls}=start();
  video.dispatchEvent(new Event('canplay'));
  Object.assign(video,{currentTime:61,paused:false,playbackRate:2.5});
  hls.listeners.error(null,blocked);
  assert.equal(video.src,undefined);
  hls.listeners.error(null,{fatal:true,details:'bufferAppendError'});
  assert.equal(video.src,url);
  Object.assign(video,{currentTime:0,playbackRate:1});
  video.dispatchEvent(new Event('loadedmetadata'));
  assert.deepEqual([video.currentTime,video.playbackRate,video.plays],[61,2.5,1]);

  const release=start();
  release.video.playbackRate=2.5;
  release.hls.listeners.error(null,blocked);
  // Key-up arrived between changing source and decoding its metadata.
  release.video.defaultPlaybackRate=release.video.playbackRate=1.5;
  release.video.dispatchEvent(new Event('loadedmetadata'));
  assert.equal(release.video.playbackRate,1.5);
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

function rateFixture() {
  let time = 0, media, view, revoked = 0;
  class Video extends EventTarget {
    style = {};
    readyState = 4;
    playbackRate = 1.5;
    currentTime = 10;
    duration = 60;
    audioTracks = [{}];
    parentElement = {};
    webkitPresentationMode = 'inline';
    src = 'blob:primary';
    after(node) { view = node; }
    setAttribute() {}
    removeAttribute() {}
    remove() { this.removed = true; }
    pause() { this.paused = true; }
    play() { return Promise.resolve(); }
    load() {}
    requestVideoFrameCallback(fn) { this.frame = fn; return 1; }
    cancelVideoFrameCallback() { this.frame = null; }
    present(seconds) { this.frame(time, {mediaTime:seconds}); }
  }
  class MediaSource extends EventTarget {
    constructor() { super(); media = this; }
    addSourceBuffer() {
      return Object.assign(new EventTarget(), {
        appendBuffer() { this.dispatchEvent(new Event('updateend')); },
      });
    }
    endOfStream() {}
  }
  const document = Object.assign(new EventTarget(), {createElement:() => new Video()});
  const window = {MediaSource, MiruMp4:{attach:(_, url, fallback, track) => ({fallback,track})}};
  vm.runInNewContext(script, {
    document, window, MediaSource, AbortController, setTimeout, clearTimeout,
    performance:{now:() => time},
    URL:{createObjectURL:() => 'blob:temporary', revokeObjectURL:() => revoked++},
    navigator:{vendor:'Apple Computer, Inc.', userAgent:'Macintosh'},
  });
  const video = new Video();
  const player = window.miruPlayer;
  const {track, fallback} = player.attachMp4(video, 'https://media.example/video.mp4');
  track.start('video/mp4', new Uint8Array(4));
  track.append(new Uint8Array(16), 8, 14);
  return {
    video, player, fallback, track,
    get view() { return view; },
    get revoked() { return revoked; },
    open() { media.dispatchEvent(new Event('sourceopen')); },
    tick(ms) { time += ms; },
  };
}

test('holding Space bridges WebKit frames without seeking or pausing the original video', () => {
  const f = rateFixture();
  const {video, player} = f;
  player.setRate(video, 2.5, true);
  assert.equal(video.defaultPlaybackRate, 2.5);
  f.open();
  assert.equal(f.view.muted, true);
  f.view.present(9.97);
  assert.equal(video.playbackRate, 1.5);
  f.view.present(10);
  assert.equal(video.playbackRate, 2.5);
  assert.equal(f.view.style.opacity, '1');
  f.tick(105);
  video.present(10.1);
  f.view.present(10.2);
  assert.equal(f.revoked, 0);
  video.present(10.3);
  f.view.present(10.3);
  assert.equal(f.revoked, 1);
  assert.equal(f.view.removed, true);
  assert.equal(video.currentTime, 10);
  assert.equal(video.paused, undefined);
  assert.equal(video.src, 'blob:primary');
});

test('a quick release cancels preparation or reuses the visible transition', () => {
  for (const visible of [false, true]) {
    const f = rateFixture();
    f.player.setRate(f.video, 2.5, true);
    const first = f.view;
    if (visible) {
      f.open();
      first.present(9.97);
      first.present(10);
    }
    f.player.setRate(f.video, 1.5, true);
    if (!visible) f.open();
    assert.equal(f.view, first);
    assert.equal(f.video.playbackRate, 1.5);
    assert.equal(f.video.defaultPlaybackRate, 1.5);
    assert.equal(f.revoked, visible ? 0 : 1);
    Object.assign(f.video, {pause() {}, load() {}, remove() {}, removeAttribute() {}, replaceChildren() {}});
    f.player.releaseVideo(f.video);
    assert.equal(f.revoked, 1);
  }
});

test('rate changes stay direct outside temporary, buffered inline playback', () => {
  for (const patch of [{paused:true}, {seeking:true}, {audioTracks:[]},
    {currentTime:33}, {webkitPresentationMode:'picture-in-picture'}]) {
    const f = rateFixture();
    Object.assign(f.video, patch);
    f.player.setRate(f.video, 3, true);
    assert.equal(f.video.playbackRate, 3);
    assert.equal(f.view, undefined);
  }
  const f = rateFixture();
  f.player.setRate(f.video, 2, false);
  assert.equal(f.view, undefined);
  f.player.setRate(f.video, 3, true);
  f.view.dispatchEvent(new Event('error'));
  assert.equal(f.video.playbackRate, 3);
  assert.equal(f.revoked, 1);
  f.player.setRate(f.video, 2, true);
  f.fallback({destroy() {}});
  assert.equal(f.revoked, 2);
  f.video.dispatchEvent(new Event('loadedmetadata'));
  assert.equal(f.video.playbackRate, 2);
});

test('the primary video takes over if the temporary decoder stops advancing', () => {
  const f = rateFixture();
  f.player.setRate(f.video, 2.5, true);
  f.open();
  f.view.present(9.97);
  f.view.present(10);
  f.tick(200);
  f.video.present(10.25);
  assert.equal(f.view.removed, true);
  assert.equal(f.revoked, 1);
  assert.equal(f.video.playbackRate, 2.5);
});

test('discarded fragments cannot start a transition after a seek or eviction', () => {
  for (const [bytes, start] of [[32, 2], [25 * 1024 * 1024, 14]]) {
    const f = rateFixture();
    f.track.append({byteLength:bytes}, start, start + 2);
    f.player.setRate(f.video, 2.5, true);
    assert.equal(f.view, undefined);
    assert.equal(f.video.playbackRate, 2.5);
  }
});

test('native fallback bounds both metadata and play and ignores a late callback',async t=>{
  t.mock.timers.enable({apis:['setTimeout']});
  const {player,tap}=tapFixture('Apple Computer, Inc.');
  tap();
  let failures=0;
  for (const mode of ['metadata','play','reject','release','pause']) {
    const video=player.acquireVideo();
    Object.assign(video,{currentTime:61,paused:false,plays:0,play(){
      this.plays++;
      if(mode==='reject')return Promise.reject(new Error('decoder unavailable'));
      return new Promise(()=>{});
    }});
    const hls=player.attachHls(video,'https://media.example.org/1.m3u8',()=>failures++);
    video.dispatchEvent(new Event('canplay'));
    hls.listeners.error(null,{fatal:true});
    const before=failures;
    if(mode==='release') player.releaseVideo(video);
    if(mode==='pause') {
      player.seek(video,74);
      player.pause(video);
    }
    if(mode!=='metadata') video.dispatchEvent(new Event('loadedmetadata'));
    await new Promise(resolve=>setImmediate(resolve));
    if(mode==='reject') assert.equal(failures,before+1);
    t.mock.timers.tick(16000);
    video.dispatchEvent(new Event('loadedmetadata'));
    assert.equal(failures,before+Number(!['release','pause'].includes(mode)));
    assert.equal(video.plays,Number(['play','reject'].includes(mode)));
    if(mode==='pause') assert.equal(video.currentTime,74);
    if(mode!=='release') player.releaseVideo(video);
  }
});
