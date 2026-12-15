{{flutter_js}}
{{flutter_build_config}}

// Preserve existing hash links. Static hosting also serves known application
// routes directly, which must be normalized before Flutter reads the location.
const appBase = new URL(document.baseURI);
if (appBase.pathname === '/app/' && location.pathname.startsWith('/app/')) {
  const path = location.pathname.slice('/app'.length);
  if (path !== '/' && path !== '/index.html' && !location.hash) {
    history.replaceState(history.state, '', '/app/#' + path + location.search);
  }
}

// No application service worker. Revalidate entry points on each visit and
// resolve Flutter engine resources against the base, including on deep links.
// Flutter 3.41.6 reads this option once, before creating any surfaces.
// Keep the tested CPU fallback on iOS and when desktop WebKit cannot use WebGL 2.
// Do not use a query parameter or change renderers during an account flow.
const appleWebKit = /AppleWebKit/i.test(navigator.userAgent) &&
    (/Apple/i.test(navigator.vendor || '') || /iPhone|iPad|iPod/.test(navigator.userAgent));
function hasUsableWebGL2() {
  let gl;
  try {
    gl = document.createElement('canvas').getContext('webgl2', {
      failIfMajorPerformanceCaveat: true, antialias: false
    });
    if (!gl || gl.isContextLost()) return false;
    gl.clearColor(0, 1, 0, 1);
    gl.clear(gl.COLOR_BUFFER_BIT);
    const pixel = new Uint8Array(4);
    gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixel);
    return gl.getError() === gl.NO_ERROR && pixel[1] === 255;
  } catch (_) {
    return false;
  } finally {
    gl?.getExtension?.('WEBGL_lose_context')?.loseContext();
  }
}
const mobileApple = /iPhone|iPad|iPod/.test(navigator.userAgent) ||
    (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
const cpuOnly = appleWebKit && (mobileApple || !hasUsableWebGL2());
globalThis.mirushinSoftwareCanvas = cpuOnly;
_flutter.loader.load({
  config: {
    canvasKitForceCpuOnly: cpuOnly,
    canvasKitBaseUrl: new URL('canvaskit/', appBase).href,
    fontFallbackBaseUrl: new URL('assets/fonts/', appBase).href,
  },
});
