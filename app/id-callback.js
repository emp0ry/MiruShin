(() => {
  const origin = location.origin;
  const fields = new URLSearchParams(location.search);
  const code = fields.get('code');
  const attempt = fields.get('attempt');
  const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/;
  const valid = !location.hash && fields.size === 2 && code && /^[A-Za-z0-9_-]{8,256}$/.test(code);
  history.replaceState(null, '', location.pathname);
  if (!['https://mirushin.emp0ry.com', 'http://127.0.0.1:7357'].includes(origin) ||
      location.pathname !== '/app/id-callback.html' ||
      fields.getAll('attempt').length !== 1 ||
      !uuid.test(attempt)) return;
  function showResult() {
    if (!window.document) return;
    window.document.getElementById('status').textContent = valid ? 'Access approved' : 'Sign-in could not finish';
    window.document.getElementById('message').textContent = valid
      ? 'You can close this tab and return to MiruShin.'
      : 'Return to MiruShin and connect again.';
  }
  const key = 'mirushin-id-google:' + attempt;
  const message = key + ':' + (valid ? code : 'cancel');
  try {
    const binding = window.sessionStorage.getItem(key);
    if (uuid.test(binding)) {
      window.sessionStorage.removeItem(key);
      const channel = new window.BroadcastChannel('mirushin-id-google:' + binding);
      channel.postMessage(message);
      channel.close();
      if (window.opener) window.opener.postMessage(message, origin);
      showResult();
      window.close();
      return;
    }
  } catch (_) {
    // Storage can be unavailable. Only the original opener can accept this.
  }
  if (window.opener) {
    window.opener.postMessage(message, origin);
    showResult();
  }
})();
