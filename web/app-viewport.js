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
  function paint(color, dark) {
    root.style.backgroundColor = document.body.style.backgroundColor = color;
    root.style.colorScheme = dark ? 'dark' : 'light';
    document.querySelectorAll('meta[name=theme-color]').forEach(meta => {
      meta.content = color;
    });
  }
  window.miruViewport = {observe, paint};
})();
