export type OAuthProvider = 'AniList' | 'Shikimori' | 'MyAnimeList' | 'Google Drive';
type LoginStatus = 'waiting' | 'success' | 'denied' | 'error' | 'expired' | 'connected' | 'returning';

const messages = {
	expired: ['Login expired', 'Return to MiruShin and start again.'],
	connected: ['Google Drive connected', 'You can close this tab and return to MiruShin.'],
	returning: ['Returning to MiruShin…', 'If the app does not open, copy this authorization code into MiruShin.'],
	waiting: ['Finishing sign-in…', 'Keep this tab open for a moment.'],
	success: ['Access approved', 'You can close this tab and return to MiruShin.'],
	denied: ['Sign-in was declined', 'Return to MiruShin to try again.'],
	error: ['Sign-in could not finish', 'Return to MiruShin and connect again.'],
} as const satisfies Record<LoginStatus, readonly [string, string]>;

const styles = `
	:root { color-scheme: dark light; --bg:#121314; --panel:#1a1b1d; --border:#333438; --text:#f2f1f5; --muted:#bcb9c4; --accent:#ba9cff; --tile:#302440; }
	@media (prefers-color-scheme: light) {
		:root { --bg:#f7f6fa; --panel:#fff; --border:#e1dce9; --text:#211b28; --muted:#605969; --accent:#6334bc; --tile:#efe5ff; }
	}
	* { box-sizing:border-box; }
	body { margin:0; padding:24px; min-height:100vh; min-height:100dvh; display:grid; place-items:center; background:var(--bg); color:var(--text); font:16px/1.55 system-ui,sans-serif; }
	main { min-width:0; overflow-wrap:anywhere; width:min(100%, 460px); padding:clamp(24px,6vw,40px); border:1px solid var(--border); border-radius:28px; background:var(--panel); }
	header { display:flex; align-items:center; gap:12px; font-weight:650; }
	.mark { display:grid; place-items:center; inline-size:44px; block-size:44px; background:var(--tile); color:var(--accent); border-radius:13px; font-size:24px; font-weight:750; }
	.provider { color:var(--accent); margin:25px 0 4px; font-size:.875rem; font-weight:650; }
	h1 { font-size:clamp(1.65rem,5vw,2.2rem); letter-spacing:-.035em; line-height:1.15; margin:0 0 12px; }
	input { display:block; width:100%; margin-top:18px; padding:12px; font:inherit; border:1px solid var(--border); border-radius:12px; color:var(--text); background:var(--bg); }
	#message { margin:0; color:var(--muted); }
`;

function escapeHtml(value: string): string {
	return value.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');
}

export function trackerLoginPage(
	provider: OAuthProvider,
	status: LoginStatus,
	options: { code?: number; script?: string; manualCode?: string } = {},
): Response {
	const nonce = crypto.randomUUID();
	const [title, message] = messages[status];
	const fallback = options.manualCode
		? '<input aria-label="Authorization code" readonly value="' + escapeHtml(options.manualCode) + '">'
		: '';
	const script = options.script ? '<script nonce="' + nonce + '">' + options.script + '</script>' : '';
	return new Response(`<!doctype html>
<html lang="en">
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>${provider} · MiruShin</title><style nonce="${nonce}">${styles}</style></head>
<body><main>
<header><span class="mark" aria-hidden="true">新</span>MiruShin</header>
<p class="provider">${provider}</p>
<section aria-live="polite"><h1 id="status">${title}</h1><p id="message">${message}</p></section>${fallback}
</main>${script}</body>
</html>`, {
		status: options.code ?? 200,
		headers: {
			'Cache-Control': 'no-store',
			'Referrer-Policy': 'no-referrer',
			'Content-Type': 'text/html; charset=utf-8',
			'Content-Security-Policy': `default-src 'none'; base-uri 'none'; frame-ancestors 'none'; style-src 'nonce-${nonce}'` +
				(options.script ? `; connect-src 'self'; script-src 'nonce-${nonce}'` : ''),
		},
	});
}

export function trackerLoginComplete(provider: OAuthProvider, denied: boolean, clearCookie?: string): Response {
	const url = new URL('https://auth.emp0ry.com/anilist/complete');
	url.searchParams.set('tracker', provider);
	if (denied) url.searchParams.set('status', 'denied');
	const headers = new Headers({
		Location: url.pathname + url.search,
		'Cache-Control': 'no-store',
		'Referrer-Policy': 'no-referrer',
	});
	if (clearCookie) headers.set('Set-Cookie', clearCookie);
	return new Response(null, { status: 303, headers });
}
