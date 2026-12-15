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
// Keep the tested CPU mitigation on Apple WebKit, including iOS web views.
// Do not use a query parameter or change renderers during an account flow.
const appleWebKit = /AppleWebKit/i.test(navigator.userAgent) &&
    (/Apple/i.test(navigator.vendor || '') || /iPhone|iPad|iPod/.test(navigator.userAgent));
globalThis.mirushinSoftwareCanvas = appleWebKit;
_flutter.loader.load({
  config: {
    canvasKitForceCpuOnly: appleWebKit,
    canvasKitBaseUrl: new URL('canvaskit/', appBase).href,
    fontFallbackBaseUrl: new URL('assets/fonts/', appBase).href,
  },
});
