import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'oauth_provider_label.dart';

enum CallbackPage {
  waiting('Finishing sign-in…', 'Keep this tab open for a moment.'),
  success('Access approved', 'You can close this tab and return to MiruShin.'),
  denied('Sign-in was declined', 'Return to MiruShin to try again.'),
  error('Sign-in could not finish', 'Return to MiruShin and connect again.');

  const CallbackPage(this.title, this.message);
  final String title;
  final String message;
}

/// The desktop localhost callback uses the same card as tracker-login-page.ts.
void writeCallbackPage(
  HttpResponse response,
  OAuthProviderLabel provider,
  CallbackPage page,
) {
  final random = Random.secure();
  final nonce = base64Url.encode(List.generate(18, (_) => random.nextInt(256)));
  final waiting = page == CallbackPage.waiting;
  response.headers
    ..contentType = ContentType.html
    ..set('Cache-Control', 'no-store')
    ..set('Referrer-Policy', 'no-referrer')
    ..set('X-Content-Type-Options', 'nosniff')
    ..set(
      'Content-Security-Policy',
      "default-src 'none'; frame-ancestors 'none'; base-uri 'none'; "
          "style-src 'nonce-$nonce'; script-src 'nonce-$nonce'; "
          "form-action 'self'",
    );
  response.write('''<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${provider.label} · MiruShin</title>
<style nonce="$nonce">
:root { color-scheme: dark light; --bg:#121314; --panel:#1a1b1d; --border:#333438; --text:#f2f1f5; --muted:#bcb9c4; --accent:#ba9cff; --tile:#302440; }
@media (prefers-color-scheme: light) {
:root { --bg:#f7f6fa; --panel:#fff; --border:#e1dce9; --text:#211b28; --muted:#605969; --accent:#6334bc; --tile:#efe5ff; }
}
* { box-sizing:border-box; }
body { margin:0; padding:24px; min-height:100vh; min-height:100dvh; display:grid; place-items:center; background:var(--bg); color:var(--text); font:16px/1.55 system-ui,sans-serif; }
main { width:min(100%, 460px); padding:clamp(24px,6vw,40px); border:1px solid var(--border); border-radius:28px; background:var(--panel); }
header { display:flex; align-items:center; gap:12px; font-weight:650; }
.mark { display:grid; place-items:center; inline-size:44px; block-size:44px; background:var(--tile); color:var(--accent); border-radius:13px; font-size:24px; font-weight:750; }
.provider { color:var(--accent); margin:25px 0 4px; font-size:.875rem; font-weight:650; }
h1 { font-size:clamp(1.65rem,5vw,2.2rem); letter-spacing:-.035em; line-height:1.15; margin:0 0 12px; }
#message { margin:0; color:var(--muted); }
main { min-width:0; overflow-wrap:anywhere }
</style></head>
<body><main>
<header><span class="mark" aria-hidden="true">新</span>MiruShin</header>
<p class="provider">${provider.label}</p>
<section aria-live="polite"><h1 id="status">${page.title}</h1><p id="message">${page.message}</p></section>
</main><script nonce="$nonce">
${waiting ? _forwardFragment : 'history.replaceState(null, "", location.pathname);'}
</script></body></html>''');
}

// Forward the AniList fragment in a form body. Keep credentials out of URLs.
const _forwardFragment = r'''
(() => {
  const params = new URLSearchParams(location.hash.slice(1));
  history.replaceState(null, '', location.pathname);
  const token = params.get('access_token');
  const error = params.get('error');
  if ((!token && !error) || (token && error)) {
    document.getElementById('status').textContent = 'Sign-in could not finish';
    document.getElementById('message').textContent = 'Return to MiruShin and connect again.';
    return;
  }
  const form = document.createElement('form');
  form.method = 'post';
  form.action = '/token';
  for (const name of ['access_token', 'expires_in', 'error']) {
    const value = params.get(name);
    if (!value) continue;
    const field = document.createElement('input');
    field.type = 'hidden';
    field.name = name;
    field.value = value;
    form.appendChild(field);
  }
  document.body.appendChild(form);
  form.submit();
})();
''';
