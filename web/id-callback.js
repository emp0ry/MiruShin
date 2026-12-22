(() => {
  const copy = {
    en: ['Return to MiruShin', 'Open the original tab to continue signing in.',
      'Access approved', 'You can close this tab and return to MiruShin.',
      'Sign-in could not finish', 'Return to MiruShin and connect again.'],
    ru: ['Вернитесь в MiruShin', 'Откройте исходную вкладку, чтобы продолжить вход.',
      'Доступ разрешён', 'Закройте эту вкладку и вернитесь в MiruShin.',
      'Не удалось завершить вход', 'Вернитесь в MiruShin и подключитесь снова.'],
    ja: ['MiruShinに戻ってください', '元のタブを開いてログインを続けてください。',
      'アクセスが許可されました', 'このタブを閉じてMiruShinに戻ってください。',
      'ログインを完了できませんでした', 'MiruShinに戻って、もう一度接続してください。'],
  };
  const tag = window.navigator?.language?.split('-')[0];
  const language = Object.hasOwn(copy, tag) ? tag : 'en';
  function show(index) {
    if (!window.document) return;
    window.document.documentElement?.setAttribute('lang', language);
    window.document.getElementById('status').textContent = copy[language][index];
    window.document.getElementById('message').textContent = copy[language][index + 1];
  }
  show(0);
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
    show(valid ? 2 : 4);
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
