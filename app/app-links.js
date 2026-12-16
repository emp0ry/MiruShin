// The opener hands off one destination in the fragment. Consume it before
// Flutter reads its initial route, including on a reused standalone window.
(() => {
  let receive;
  let pending;
  function take(event) {
    const hash = window.location.hash;
    if (!hash.startsWith('#open=')) return;
    event?.stopImmediatePropagation();
    history.replaceState(history.state, '', location.pathname + location.search);
    pending = undefined;
    if (hash.length > 3 * 4096 + 6) return;
    let target;
    try {
      target = decodeURIComponent(hash.slice(6));
    } catch {
      return;
    }
    if (!target.startsWith('mirushin://') || target.length > 4096) return;
    if (receive) receive(target);
    else pending = target;
  }
  window.miruReceiveLinks = callback => {
    receive = callback;
    const target = pending;
    pending = undefined;
    if (target) receive(target);
  };
  take();
  window.addEventListener('popstate', take, true);
  window.addEventListener('hashchange', take, true);
})();
