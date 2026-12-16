// Flutter replaces the viewport tag during full-page embedding. Keep the
// engine's zoom settings and opt the replacement into the same safe area.
(() => {
  const root = document.documentElement;
  function fit() {
    const viewport = document.querySelector('meta[name=viewport]');
    if (viewport && !viewport.content.includes('viewport-fit=')) {
      viewport.content += ', viewport-fit=cover';
    }
  }
  fit();
  new MutationObserver(fit).observe(document.head, {childList: true});
  // In a full-page Flutter view only the canvas scrolls. WebKit can leave
  // the document scrolled after an input, rotation or native video fullscreen.
  // Keep IME, browser zoom and native text editing under the browser's control.
  const ios = /iPhone|iPad|iPod/.test(navigator.userAgent) ||
    (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
  if (ios) {
    const viewport = window.visualViewport;
    const zoomed = () => viewport && Math.abs(viewport.scale - 1) > 0.01;
    let frame = 0, settle = 0;
    function align() {
      frame = 0;
      if (zoomed() || !document.querySelector('flutter-view')) return;
      const editor = document.activeElement;
      if (editor?.matches('input,textarea,[contenteditable=true]') &&
          (!viewport || viewport.height < root.clientHeight - 64)) return;
      if (window.scrollY || window.scrollX || viewport?.offsetTop || viewport?.offsetLeft) {
        window.scrollTo(0, 0);
      }
    }
    function queue() {
      if (!frame) frame = requestAnimationFrame(align);
    }
    function afterTransition() {
      queue();
      clearTimeout(settle);
      settle = setTimeout(queue, 350);
    }
    for (const name of ['pageshow', 'orientationchange', 'resize', 'focusout',
                        'fullscreenchange', 'webkitfullscreenchange', 'webkitendfullscreen']) {
      window.addEventListener(name, afterTransition, {capture: true, passive: true});
    }
    viewport?.addEventListener('resize', afterTransition, {passive: true});
    viewport?.addEventListener('scroll', queue, {passive: true});
    window.addEventListener('scroll', queue, {passive: true});

    // Flutter uses offsetX/Y on the view itself. If WebKit reports a stale
    // offset, use the view's current origin. No synthetic or duplicate taps.
    const shifted = new Set();
    function checkOffset(event) {
      if (event.pointerType !== 'touch' || event.target?.localName !== 'flutter-view' ||
          zoomed()) return;
      const rect = event.target.getBoundingClientRect();
      const x = event.clientX - rect.left, y = event.clientY - rect.top;
      if (Math.abs(event.offsetY - y) < 2 && Math.abs(event.offsetX - x) < 2) return;
      if (event.type === 'pointerdown') shifted.add(event.pointerId);
      if (!Object.isExtensible(event) ||
          Object.getOwnPropertyDescriptor(event, 'offsetX')?.configurable === false ||
          Object.getOwnPropertyDescriptor(event, 'offsetY')?.configurable === false) return;
      Object.defineProperties(event, {
        offsetX: {configurable: true, value: x},
        offsetY: {configurable: true, value: y},
      });
    }
    const passive = {capture: true, passive: true};
    window.addEventListener('pointerdown', checkOffset, passive);
    window.addEventListener('pointermove', event => {
      if (shifted.has(event.pointerId)) checkOffset(event);
    }, passive);
    window.addEventListener('pointerup', event => {
      shifted.delete(event.pointerId);
      checkOffset(event);
    }, passive);
    window.addEventListener('pointercancel', event => shifted.delete(event.pointerId), passive);
  }
  // The sensor has zero content size. ResizeObserver sees changes in padding
  // even when rotating or returning from fullscreen without a window resize.
  const sensor = document.createElement('div');
  sensor.ariaHidden = 'true';
  sensor.style.cssText = 'position:fixed;left:0;top:0;box-sizing:content-box;width:0;height:0;visibility:hidden;pointer-events:none;padding:env(safe-area-inset-top,0px) env(safe-area-inset-right,0px) env(safe-area-inset-bottom,0px) env(safe-area-inset-left,0px)';
  document.body.append(sensor);
  const standalone = matchMedia('(display-mode: standalone)');
  function read() {
    const css = getComputedStyle(sensor);
    const [left, top, right, bottom] = ['Left','Top','Right','Bottom']
      .map(side => parseFloat(css['padding'+side]) || 0);
    const phone = navigator.standalone || standalone.matches && matchMedia('(pointer: coarse)').matches;
    return [left,top,right,phone ? Math.max(bottom, 12) : bottom];
  }
  function observe(callback) {
    const send = () => callback(...read());
    const observer = new ResizeObserver(send);
    observer.observe(sensor,{box:'border-box'});
    window.addEventListener('pageshow',send);
    window.addEventListener('resize',send);
    standalone.addEventListener('change',send);
    send();
    return () => {
      observer.disconnect();
      window.removeEventListener('resize',send);
      window.removeEventListener('pageshow',send);
      standalone.removeEventListener('change',send);
    };
  }
  // A single unconditional theme color follows the app even when its theme
  // differs from the OS. Set it before Flutter loads, then follow AppViewport.
  const theme = document.querySelector('meta[name=theme-color]');
  function paint(color, dark) {
    root.style.backgroundColor = document.body.style.backgroundColor = color;
    root.style.colorScheme = dark ? 'dark' : 'light';
    if (theme) theme.content = color;
  }
  let mode;
  try {
    mode = JSON.parse(localStorage.getItem('flutter.settings.themeMode'));
  } catch (_) { /* Storage may be unavailable. Use the system preference. */ }
  const light = mode === 'light' ||
    (mode !== 'dark' && mode !== 'oled' && matchMedia('(prefers-color-scheme: light)').matches);
  paint(light ? '#f6f6f7' : mode === 'oled' ? '#000000' : '#111214', !light);
  window.miruViewport = {observe, paint};
})();
