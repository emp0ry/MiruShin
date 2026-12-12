import { readJsonObject } from './json-request';
import { trackerLoginComplete, trackerLoginPage } from './tracker-login-page';
import { handleWatchParty } from './watch-party';
import {
	aniListAuthorizeUrl, aniListConfigured, anilistProofPattern, aniListTokenPattern,
	openAniListToken, sealAniListToken, openLoginResult, sealLoginResult, type AniListEnv,
} from './anilist';
export { AniListLoginSession } from './anilist';

interface Env extends AniListEnv {
	SHIKIMORI_CLIENT_ID: string;
	SHIKIMORI_CLIENT_SECRET: string;
	SHIKIMORI_REDIRECT_URI: string;
	SHIKIMORI_USER_AGENT: string;

	MAL_CLIENT_ID_DESKTOP: string;
	MAL_CLIENT_ID_MOBILE: string;
	MAL_CLIENT_SECRET_DESKTOP?: string;
	MAL_CLIENT_SECRET_MOBILE?: string;
	MAL_CLIENT_ID_WEB?: string;
	MAL_CLIENT_SECRET_WEB?: string;

	GOOGLE_DESKTOP_CLIENT_ID: string;
	GOOGLE_DESKTOP_CLIENT_SECRET: string;
	GOOGLE_WEB_CLIENT_ID: string;
	GOOGLE_WEB_CLIENT_SECRET: string;

	// Watch-party WebRTC signaling (temporary pairing data, TTL-expired).
	WATCH_PARTY: KVNamespace;

	// Optional override for the lightweight app proof. If set, the Flutter app
	// must use the same value or protected routes will return 401.
	APP_PROOF_SECRET?: string;
}

const SHIKIMORI_AUTHORIZE_URL = 'https://shikimori.io/oauth/authorize';
const SHIKIMORI_TOKEN_URL = 'https://shikimori.io/oauth/token';

const MAL_AUTHORIZE_URL = 'https://myanimelist.net/v1/oauth2/authorize';
const MAL_API_URL = 'https://api.myanimelist.net/v2';
const MAL_TOKEN_URL = 'https://myanimelist.net/v1/oauth2/token';
const MAL_DESKTOP_REDIRECT_URI = 'http://localhost:28373/token';
const MAL_MOBILE_REDIRECT_URI = 'app://mirushin/auth';
const MAL_WEB_REDIRECT_URI = 'https://auth.emp0ry.com/callback';
const MAL_WEB_STATE_PREFIX = 'mal_web_';

const GOOGLE_TOKEN_URL = 'https://oauth2.googleapis.com/token';
const GOOGLE_AUTHORIZE_URL = 'https://accounts.google.com/o/oauth2/v2/auth';
const SHIKIMORI_BROWSER_STATE_PREFIX = 'shikimori_web_';
const GOOGLE_DRIVE_APPDATA_SCOPE = 'https://www.googleapis.com/auth/drive.appdata';
const GOOGLE_DESKTOP_REDIRECT_URI = 'http://127.0.0.1:28375/';
const GOOGLE_TV_REDIRECT_URI = 'https://auth.emp0ry.com/callback';
const GOOGLE_DEVICE_GRANT = 'urn:ietf:params:oauth:grant-type:device_code';
const GOOGLE_TV_STATE_PREFIX = 'google_tv_';
const GOOGLE_TV_SESSION_TTL_SECONDS = 10 * 60;

export const corsHeaders = {
	'Access-Control-Allow-Origin': '*',
	'Access-Control-Allow-Headers': 'authorization, content-type, x-mirushin-timestamp, x-mirushin-signature',
	'Access-Control-Allow-Methods': 'GET, POST, DELETE, OPTIONS',
};

export function json(data: unknown, status = 200): Response {
	return Response.json(data, { status, headers: corsHeaders });
}

const APP_PROOF_HEADER_TS = 'x-mirushin-timestamp';
const APP_PROOF_HEADER_SIG = 'x-mirushin-signature';
const APP_PROOF_QUERY_TS = 'ms_ts';
const APP_PROOF_QUERY_SIG = 'ms_sig';
const APP_PROOF_WINDOW_SECONDS = 5 * 60;
// This is an abuse speed-bump for the bundled app, not a true secret: clients
// can be reverse-engineered. Real quota protection should live in Cloudflare
// WAF/rate limiting before the Worker is invoked.
const DEFAULT_APP_PROOF_SECRET = 'mirushin-auth-proof-v1-2e2f2fe7f1194af4a2c0d517d316fd3a';

function unauthorized(): Response {
	return json({ error: 'unauthorized' }, 401);
}

function appProofSecret(env: Env): string {
	return (env.APP_PROOF_SECRET ?? DEFAULT_APP_PROOF_SECRET).trim();
}

function isOpenRoute(request: Request, url: URL): boolean {
	// CORS preflight must stay open, and Shikimori calls /callback directly after
	// OAuth authorization so it cannot carry the app proof.
	return request.method === 'OPTIONS' || url.pathname === '/callback' ||
		(url.pathname === '/anilist/callback' && (request.method === 'GET' || request.method === 'POST')) ||
		(request.method === 'GET' && url.pathname === '/anilist/complete');
}

function appProofParts(request: Request, url: URL): { timestamp: string; signature: string } {
	return {
		timestamp: request.headers.get(APP_PROOF_HEADER_TS) ?? url.searchParams.get(APP_PROOF_QUERY_TS) ?? '',
		signature: request.headers.get(APP_PROOF_HEADER_SIG) ?? url.searchParams.get(APP_PROOF_QUERY_SIG) ?? '',
	};
}

function isFreshTimestamp(value: string): boolean {
	if (!/^\d{10}$/.test(value)) return false;
	const timestamp = Number(value);
	if (!Number.isFinite(timestamp)) return false;
	const now = Math.floor(Date.now() / 1000);
	return Math.abs(now - timestamp) <= APP_PROOF_WINDOW_SECONDS;
}

function hex(buffer: ArrayBuffer): string {
	return [...new Uint8Array(buffer)].map((byte) => byte.toString(16).padStart(2, '0')).join('');
}

function safeEqualHex(a: string, b: string): boolean {
	if (a.length !== b.length) return false;
	let diff = 0;
	for (let i = 0; i < a.length; i++) {
		diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
	}
	return diff === 0;
}

async function signAppProof(timestamp: string, secret: string): Promise<string> {
	const encoder = new TextEncoder();
	const key = await crypto.subtle.importKey('raw', encoder.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
	return hex(await crypto.subtle.sign('HMAC', key, encoder.encode(timestamp)));
}

async function hasValidAppProof(request: Request, url: URL, env: Env): Promise<boolean> {
	if (isOpenRoute(request, url)) return true;
	const { timestamp, signature } = appProofParts(request, url);
	if (!isFreshTimestamp(timestamp) || !/^[a-f0-9]{64}$/i.test(signature)) {
		return false;
	}
	const secret = appProofSecret(env);
	if (!secret) return false;
	const expected = await signAppProof(timestamp, secret);
	return safeEqualHex(signature.toLowerCase(), expected);
}

function html(body: string, status = 200): Response {
	return new Response(body, {
		status,
		headers: { ...corsHeaders, 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer' },
	});
}

function escapeHtml(value: string): string {
	return value.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');
}

// Desktop listener the app runs during the Shikimori login flow. The redirect
// URI registered with Shikimori stays this Worker's /callback, and this page
// forwards the code to localhost so the app captures it automatically (matching
// the MAL/AniList flow). The manual copy box stays as a fallback.
const SHIKIMORI_DESKTOP_CALLBACK = 'http://localhost:28374/';

interface GoogleTvSession {
	codeChallenge: string;
	browser?: boolean;
	code?: string;
	error?: string;
	errorDescription?: string;
}

function googleTvSessionKey(state: string): string {
	return `google-oauth:${state}`;
}

async function callbackPage(request: Request, url: URL, env: Env): Promise<Response> {
	const code = url.searchParams.get('code')?.trim() ?? '';
	const state = url.searchParams.get('state')?.trim() ?? '';
	const error = url.searchParams.get('error')?.trim() ?? '';
	const errorDescription = url.searchParams.get('error_description')?.trim() ?? '';

	if (state.startsWith(MAL_WEB_STATE_PREFIX)) {
		return malBrowserCallback(request, state, code, !!error, env);
	}

	if (state.startsWith(SHIKIMORI_BROWSER_STATE_PREFIX)) {
		return shikimoriBrowserCallback(request, state, code, !!error, env);
	}

	if (state.startsWith(GOOGLE_TV_STATE_PREFIX)) {
		const key = googleTvSessionKey(state);
		const rawSession = await env.WATCH_PARTY.get(key);
		if (!rawSession) return html('<h1>Login expired</h1><p>Return to MiruShin and start again.</p>', 400);
		const session = JSON.parse(rawSession) as GoogleTvSession;
		if (error || !code) {
			await env.WATCH_PARTY.put(
				key,
				JSON.stringify({ ...session, error: error || 'missing_code', errorDescription }),
				{ expirationTtl: 2 * 60 },
			);
			if (session.browser) {
				return error === 'access_denied'
					? trackerLoginComplete('Google Drive', true)
					: trackerLoginPage('Google Drive', 'error', { code: 400 });
			}
			return html(`<h1>Login failed</h1><p>${escapeHtml(errorDescription || error || 'No authorization code received.')}</p>`, 400);
		}
		await env.WATCH_PARTY.put(key, JSON.stringify({ ...session, code }), { expirationTtl: 5 * 60 });
		if (session.browser) return trackerLoginComplete('Google Drive', false);
		return html(`
<!doctype html>
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>MiruShin connected</title>
<body style="font-family: system-ui; padding: 24px; line-height: 1.5;">
  <h1>Google Drive connected</h1>
  <p>You can close this page and return to MiruShin.</p>
</body>
`);
	}

	if (!code) {
		return html(`<h1>Login failed</h1><p>${escapeHtml(error || 'No authorization code received.')}</p>`, 400);
	}

	const local = new URL(SHIKIMORI_DESKTOP_CALLBACK);
	local.searchParams.set('code', code);
	if (state) local.searchParams.set('state', state);
	const target = JSON.stringify(local.toString());

	return html(`
<!doctype html>
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Authorization code</title>
<script>setTimeout(function () { try { window.location.replace(${target}); } catch (e) {} }, 50);</script>
<body style="font-family: system-ui; padding: 24px; line-height: 1.5;">
  <h1>Authorization code</h1>
  <p>Returning to MiruShin… if the app did not pick it up, copy this code in by hand:</p>
  <input value="${escapeHtml(code)}" readonly style="width: 100%; font-size: 16px; padding: 12px;">
</body>
`);
}

function platformFrom(value: unknown): 'desktop' | 'mobile' {
	return value === 'mobile' ? 'mobile' : 'desktop';
}

function malClientId(env: Env, platform: 'desktop' | 'mobile'): string {
	return platform === 'mobile' ? (env.MAL_CLIENT_ID_MOBILE ?? '') : (env.MAL_CLIENT_ID_DESKTOP ?? '');
}

function malClientSecret(env: Env, platform: 'desktop' | 'mobile'): string {
	return platform === 'mobile' ? (env.MAL_CLIENT_SECRET_MOBILE ?? '') : (env.MAL_CLIENT_SECRET_DESKTOP ?? '');
}

function malRedirectUri(platform: 'desktop' | 'mobile'): string {
	return platform === 'mobile' ? MAL_MOBILE_REDIRECT_URI : MAL_DESKTOP_REDIRECT_URI;
}

async function malAuthorize(url: URL, env: Env): Promise<Response> {
	if (url.searchParams.get('state')?.startsWith(MAL_WEB_STATE_PREFIX)) return malBrowserAuthorize(url, env);
	const platform = platformFrom(url.searchParams.get('platform'));
	const codeChallenge = url.searchParams.get('code_challenge')?.trim() ?? '';
	const state = url.searchParams.get('state')?.trim() || 'mal';
	const clientId = malClientId(env, platform).trim();

	if (!clientId) return json({ error: 'missing_mal_client_id' }, 500);
	if (!codeChallenge) return json({ error: 'missing_code_challenge' }, 400);

	const authUrl = new URL(MAL_AUTHORIZE_URL);
	authUrl.searchParams.set('response_type', 'code');
	authUrl.searchParams.set('client_id', clientId);
	authUrl.searchParams.set('code_challenge', codeChallenge);
	authUrl.searchParams.set('code_challenge_method', 'plain');
	authUrl.searchParams.set('redirect_uri', malRedirectUri(platform));
	authUrl.searchParams.set('state', state);

	return Response.redirect(authUrl.toString(), 302);
}

function shikimoriAuthorizeUrl(env: Env, state: string): URL {
	const authUrl = new URL(SHIKIMORI_AUTHORIZE_URL);
	authUrl.searchParams.set('response_type', 'code');
	authUrl.searchParams.set('client_id', env.SHIKIMORI_CLIENT_ID.trim());
	authUrl.searchParams.set('redirect_uri', env.SHIKIMORI_REDIRECT_URI.trim());
	authUrl.searchParams.set('scope', 'user_rates');
	authUrl.searchParams.set('state', state);
	return authUrl;
}

async function shikimoriAuthorize(url: URL, env: Env): Promise<Response> {
	const state = url.searchParams.get('state')?.trim() || 'shikimori';
	if (state.startsWith(SHIKIMORI_BROWSER_STATE_PREFIX)) return shikimoriBrowserAuthorize(url, env);
	if (!env.SHIKIMORI_CLIENT_ID?.trim()) return json({ error: 'missing_shikimori_client_id' }, 500);
	if (!env.SHIKIMORI_REDIRECT_URI?.trim()) return json({ error: 'missing_shikimori_redirect_uri' }, 500);
	return Response.redirect(shikimoriAuthorizeUrl(env, state).toString(), 302);
}

function validBrowserState(state: string, prefix: string): boolean {
	return state.startsWith(prefix) && anilistProofPattern.test(state.slice(prefix.length));
}

function trackerBrowserCookie(state: string, value: string, seconds: number): string {
	return '__Host-mirushin-' + state + '=' + value + '; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=' + seconds;
}

function trackerBrowserProof(request: Request, state: string): string | undefined {
	const prefix = '__Host-mirushin-' + state + '=';
	return request.headers.get('Cookie')?.split(';').map(cookie => cookie.trim())
		.find(cookie => cookie.startsWith(prefix))?.slice(prefix.length);
}

function shikimoriBrowserConfigured(env: Env): boolean {
	return !!env.SHIKIMORI_CLIENT_ID?.trim() && !!env.SHIKIMORI_CLIENT_SECRET?.trim() &&
		!!env.SHIKIMORI_REDIRECT_URI?.trim();
}

function shikimoriEncryptionSecret(env: Env): string {
	return 'mirushin-shikimori-login-v1:' + env.SHIKIMORI_CLIENT_SECRET.trim();
}

async function shikimoriBrowserCallback(
	request: Request, state: string, code: string, denied: boolean, env: Env,
): Promise<Response> {
	if (!validBrowserState(state, SHIKIMORI_BROWSER_STATE_PREFIX) || !shikimoriBrowserConfigured(env) ||
		(!denied && (!code || code.length > 4096))) {
		return trackerLoginPage('Shikimori', 'error', { code: 400 });
	}
	const proof = trackerBrowserProof(request, state);
	if (!proof || !anilistProofPattern.test(proof)) {
		return trackerLoginPage('Shikimori', 'error', { code: 403 });
	}
	const result = denied ? null : await sealLoginResult(shikimoriEncryptionSecret(env), state, code, 300);
	if (!await env.ANILIST_LOGIN.getByName(state).complete(proof, result)) {
		return trackerLoginPage('Shikimori', 'error', { code: 403 });
	}
	return trackerLoginComplete('Shikimori', denied, trackerBrowserCookie(state, '', 0));
}

function trackerBrowserError(error: string, status: number): Response {
	return Response.json({ error }, { status, headers: authResponseHeaders });
}

async function shikimoriBrowserAuthorize(url: URL, env: Env): Promise<Response> {
	if (!shikimoriBrowserConfigured(env)) return trackerBrowserError('shikimori_not_configured', 503);
	const state = url.searchParams.get('state') ?? '';
	const challenge = url.searchParams.get('challenge') ?? '';
	if (!validBrowserState(state, SHIKIMORI_BROWSER_STATE_PREFIX) || !anilistProofPattern.test(challenge)) {
		return trackerBrowserError('invalid_session', 400);
	}
	const proof = bytesToBase64Url(crypto.getRandomValues(new Uint8Array(32)));
	if (!await env.ANILIST_LOGIN.getByName(state).start(challenge, proof)) return trackerBrowserError('invalid_session', 409);
	return new Response(null, {
		status: 302,
		headers: {
			...authResponseHeaders,
			Location: shikimoriAuthorizeUrl(env, state).toString(),
			'Set-Cookie': trackerBrowserCookie(state, proof, 300),
		},
	});
}

async function shikimoriBrowserToken(body: Record<string, unknown>, env: Env): Promise<Response> {
	if (!shikimoriBrowserConfigured(env)) return trackerBrowserError('shikimori_not_configured', 503);
	const { state, verifier } = body;
	if (typeof state !== 'string' || !validBrowserState(state, SHIKIMORI_BROWSER_STATE_PREFIX) ||
		typeof verifier !== 'string' || !anilistProofPattern.test(verifier)) return trackerBrowserError('invalid_session', 400);
	const session = await env.ANILIST_LOGIN.getByName(state).redeem(verifier);
	if ('error' in session) return trackerBrowserError(session.error, session.status);
	let code: string;
	try {
		code = await openLoginResult(shikimoriEncryptionSecret(env), state, session.token);
	} catch {
		return trackerBrowserError('session_expired', 410);
	}
	return shikimoriToken({ grant_type: 'authorization_code', code }, env);
}

function malBrowserConfigured(env: Env): boolean {
	return !!env.MAL_CLIENT_ID_WEB?.trim() && !!env.MAL_CLIENT_SECRET_WEB?.trim();
}

async function malBrowserAuthorize(url: URL, env: Env): Promise<Response> {
	if (!malBrowserConfigured(env)) return trackerLoginPage('MyAnimeList', 'error', { code: 503 });
	const state = url.searchParams.get('state') ?? '';
	const challenge = url.searchParams.get('challenge') ?? '';
	if (!validBrowserState(state, MAL_WEB_STATE_PREFIX) || !anilistProofPattern.test(challenge)) {
		return trackerLoginPage('MyAnimeList', 'error', { code: 400 });
	}
	const proof = bytesToBase64Url(crypto.getRandomValues(new Uint8Array(32)));
	const malVerifier = bytesToBase64Url(crypto.getRandomValues(new Uint8Array(32)));
	if (!await env.ANILIST_LOGIN.getByName(state).start(challenge, proof)) {
		return trackerLoginPage('MyAnimeList', 'error', { code: 409 });
	}
	// MAL only supports plain PKCE. Keep it separate from the verifier the
	// initiating MiruShin tab uses to redeem its result.
	const authorization = new URL(MAL_AUTHORIZE_URL);
	authorization.search = new URLSearchParams({
		response_type: 'code', client_id: env.MAL_CLIENT_ID_WEB!.trim(),
		code_challenge: malVerifier, code_challenge_method: 'plain',
		redirect_uri: MAL_WEB_REDIRECT_URI, state,
	}).toString();
	return new Response(null, {
		status: 302,
		headers: {
			...authResponseHeaders,
			Location: authorization.toString(),
			'Set-Cookie': trackerBrowserCookie(state, proof + '.' + malVerifier, 300),
		},
	});
}

async function malBrowserCallback(
	request: Request, state: string, code: string, denied: boolean, env: Env,
): Promise<Response> {
	const [proof, malVerifier] = trackerBrowserProof(request, state)?.split('.') ?? [];
	if (!malBrowserConfigured(env) || !validBrowserState(state, MAL_WEB_STATE_PREFIX) ||
		!proof || !anilistProofPattern.test(proof) || !malVerifier || !anilistProofPattern.test(malVerifier) ||
		(!denied && (!code || code.length > 4096))) {
		return trackerLoginPage('MyAnimeList', 'error', { code: 403 });
	}
	const result = denied ? null : await sealLoginResult(
		'mirushin-mal-login-v1:' + env.MAL_CLIENT_SECRET_WEB!.trim(), state, JSON.stringify({ code, malVerifier }), 300,
	);
	if (!await env.ANILIST_LOGIN.getByName(state).complete(proof, result)) {
		return trackerLoginPage('MyAnimeList', 'error', { code: 403 });
	}
	return trackerLoginComplete('MyAnimeList', denied, trackerBrowserCookie(state, '', 0));
}

async function malBrowserToken(payload: Record<string, unknown>, env: Env): Promise<Response> {
	if (!malBrowserConfigured(env)) return trackerBrowserError('mal_not_configured', 503);
	const { state, verifier } = payload;
	if (typeof state !== 'string' || !validBrowserState(state, MAL_WEB_STATE_PREFIX) ||
		typeof verifier !== 'string' || !anilistProofPattern.test(verifier)) {
		return trackerBrowserError('invalid_session', 400);
	}
	const session = await env.ANILIST_LOGIN.getByName(state).redeem(verifier);
	if ('error' in session) return trackerBrowserError(session.error, session.status);
	let code: string, malVerifier: string;
	try {
		({ code, malVerifier } = JSON.parse(await openLoginResult(
			'mirushin-mal-login-v1:' + env.MAL_CLIENT_SECRET_WEB!.trim(), state, session.token,
		)));
	} catch {
		return trackerBrowserError('session_expired', 410);
	}
	return malToken({ platform: 'web', grant_type: 'authorization_code', code, code_verifier: malVerifier }, env, true);
}

async function malToken(payload: Record<string, unknown>, env: Env, browserSession = false): Promise<Response> {
	const platform = platformFrom(payload.platform);
	const grantType = payload.grant_type;
	const web = payload.platform === 'web';
	if (web && !malBrowserConfigured(env)) return trackerBrowserError('mal_not_configured', 503);
	const clientId = web ? env.MAL_CLIENT_ID_WEB!.trim() : malClientId(env, platform).trim();
	if (!clientId) return json({ error: 'missing_mal_client_id' }, 500);
	if (web && !browserSession && grantType !== 'refresh_token') return trackerBrowserError('invalid_session', 400);

	if (grantType !== 'authorization_code' && grantType !== 'refresh_token') {
		return json({ error: 'unsupported_grant_type' }, 400);
	}

	const form = new URLSearchParams();
	form.set('client_id', clientId);
	form.set('grant_type', grantType);

	const clientSecret = web ? env.MAL_CLIENT_SECRET_WEB!.trim() : malClientSecret(env, platform).trim();
	if (clientSecret) form.set('client_secret', clientSecret);

	if (grantType === 'authorization_code') {
		const code = typeof payload.code === 'string' ? payload.code.trim() : '';
		const codeVerifier = typeof payload.code_verifier === 'string' ? payload.code_verifier.trim() : '';

		if (!code) return json({ error: 'missing_code' }, 400);
		if (!codeVerifier) return json({ error: 'missing_code_verifier' }, 400);

		form.set('code', code);
		form.set('code_verifier', codeVerifier);
		form.set('redirect_uri', web ? MAL_WEB_REDIRECT_URI : malRedirectUri(platform));
	}

	if (grantType === 'refresh_token') {
		const refreshToken = typeof payload.refresh_token === 'string' ? payload.refresh_token.trim() : '';

		if (!refreshToken) return json({ error: 'missing_refresh_token' }, 400);
		form.set('refresh_token', refreshToken);
	}

	let upstream: Response;
	try {
		upstream = await fetch(MAL_TOKEN_URL, {
			method: 'POST', body: form, redirect: 'manual', signal: AbortSignal.timeout(12_000),
		});
	} catch {
		return trackerBrowserError('mal_token_unavailable', 502);
	}
	if (upstream.status >= 300 && upstream.status < 400) {
		return trackerBrowserError('mal_token_unavailable', 502);
	}

	return new Response(await upstream.text(), {
		status: upstream.status,
		headers: {
			...authResponseHeaders,
			'Content-Type': upstream.headers.get('Content-Type') ?? 'application/json',
		},
	});
}

// MAL does not provide browser CORS. Relay only the routes MiruShin uses, with
// the caller's own MAL bearer. Never accept a host or follow upstream redirects.
async function malApi(request: Request, payload: Record<string, unknown>): Promise<Response> {
	const bearer = request.headers.get('Authorization');
	if (!bearer || !/^Bearer [\w.~+\/-]{1,8192}={0,2}$/.test(bearer)) {
		return trackerBrowserError('missing_mal_bearer', 401);
	}
	const { method, path, form } = payload;
	if (typeof path !== 'string' || path.length > 8192 || !/^\/(?:users|anime|manga)(?:[/?]|$)/.test(path) || path.includes('#')) {
		return trackerBrowserError('invalid_mal_endpoint', 400);
	}
	const endpoint = new URL(MAL_API_URL + path);
	const read = /^\/v2\/(?:users\/@me(?:\/(?:animelist|mangalist))?|anime\/(?:[1-9]\d*|ranking|season\/[1-9]\d{3}\/(?:winter|spring|summer|fall))|manga\/(?:[1-9]\d*|ranking))$/.test(endpoint.pathname);
	const catalogSearch = endpoint.pathname === '/v2/anime' || endpoint.pathname === '/v2/manga';
	const write = /^\/v2\/(?:anime|manga)\/[1-9]\d*\/my_list_status$/.test(endpoint.pathname);
	if (!(method === 'GET' && (read || catalogSearch)) && !(write && (method === 'PATCH' || method === 'DELETE'))) {
		return trackerBrowserError('invalid_mal_endpoint', 400);
	}
	let body: URLSearchParams | undefined;
	if (method === 'PATCH') {
		if (!form || typeof form !== 'object' || Array.isArray(form)) return trackerBrowserError('invalid_mal_form', 400);
		body = new URLSearchParams();
		for (const [name, value] of Object.entries(form)) {
			if (typeof value !== 'string' && typeof value !== 'number' && typeof value !== 'boolean') {
				return trackerBrowserError('invalid_mal_form', 400);
			}
			body.set(name, String(value));
		}
		if (body.toString().length > 32_768) return trackerBrowserError('invalid_mal_form', 400);
	}
	try {
		const upstream = await fetch(endpoint, {
			method: method as string, body, headers: { Authorization: bearer, Accept: 'application/json' },
			redirect: 'manual', signal: AbortSignal.timeout(15_000),
		});
		if (upstream.status === 204) return new Response(null, { status: 204, headers: authResponseHeaders });
		if (upstream.status >= 300 && upstream.status < 400) return trackerBrowserError('mal_api_unavailable', 502);
		if (!upstream.headers.get('Content-Type')?.toLowerCase().startsWith('application/json')) {
			return trackerBrowserError('mal_api_unavailable', upstream.status === 401 ? 401 : 502);
		}
		return new Response(upstream.body, {
			status: upstream.status, headers: { ...authResponseHeaders, 'Content-Type': 'application/json' },
		});
	} catch {
		return trackerBrowserError('mal_api_unavailable', 502);
	}
}

async function shikimoriToken(payload: Record<string, unknown>, env: Env): Promise<Response> {
	const grantType = payload.grant_type;

	if (grantType !== 'authorization_code' && grantType !== 'refresh_token') {
		return json({ error: 'unsupported_grant_type' }, 400);
	}

	const form = new URLSearchParams();
	form.set('grant_type', grantType);
	const clientId = (env.SHIKIMORI_CLIENT_ID ?? '').trim();
	const clientSecret = (env.SHIKIMORI_CLIENT_SECRET ?? '').trim();

	if (!clientId) return json({ error: 'missing_shikimori_client_id' }, 500);
	if (!clientSecret) return json({ error: 'missing_shikimori_client_secret' }, 500);

	form.set('client_id', clientId);
	form.set('client_secret', clientSecret);

	if (grantType === 'authorization_code') {
		const code = typeof payload.code === 'string' ? payload.code.trim() : '';
		const redirectUri = (env.SHIKIMORI_REDIRECT_URI ?? '').trim();
		if (!code) return json({ error: 'missing_code' }, 400);
		if (!redirectUri) return json({ error: 'missing_shikimori_redirect_uri' }, 500);

		form.set('code', code);
		form.set('redirect_uri', redirectUri);
	}

	if (grantType === 'refresh_token') {
		const refreshToken = typeof payload.refresh_token === 'string' ? payload.refresh_token.trim() : '';

		if (!refreshToken) return json({ error: 'missing_refresh_token' }, 400);
		form.set('refresh_token', refreshToken);
	}

	try {
		const upstream = await fetch(SHIKIMORI_TOKEN_URL, {
			method: 'POST',
			redirect: 'manual',
			headers: { Accept: 'application/json', 'User-Agent': env.SHIKIMORI_USER_AGENT?.trim() || 'MiruShin' },
			body: form,
			signal: AbortSignal.timeout(12_000),
		});
		const headers = new Headers(authResponseHeaders);
		const requestId = upstream.headers.get('X-Request-Id');
		if (requestId && /^[A-Za-z0-9-]{1,80}$/.test(requestId)) headers.set('X-Request-Id', requestId);
		if (!upstream.ok) {
			const data = await upstream.json<{ error?: string }>().catch(() => null);
			const error = data?.error === 'invalid_client' || data?.error === 'invalid_grant'
				? data.error : 'shikimori_exchange_failed';
			return Response.json({ error, provider_status: upstream.status }, {
				status: upstream.status >= 400 && upstream.status < 500 ? upstream.status : 502,
				headers,
			});
		}
		headers.set('Content-Type', upstream.headers.get('Content-Type') ?? 'application/json');
		return new Response(upstream.body, { status: upstream.status, headers });
	} catch {
		return Response.json({ error: 'shikimori_exchange_unavailable' }, { status: 502, headers: authResponseHeaders });
	}
}

type GooglePlatform = 'desktop' | 'tv';

function googlePlatform(value: unknown): GooglePlatform | null {
	if (value === 'desktop' || value === 'tv') return value;
	return null;
}

function googleCredentials(env: Env, platform: GooglePlatform): { clientId: string; clientSecret: string } {
	return platform === 'tv'
		? { clientId: (env.GOOGLE_WEB_CLIENT_ID ?? '').trim(), clientSecret: (env.GOOGLE_WEB_CLIENT_SECRET ?? '').trim() }
		: {
				clientId: (env.GOOGLE_DESKTOP_CLIENT_ID ?? '').trim(),
				clientSecret: (env.GOOGLE_DESKTOP_CLIENT_SECRET ?? '').trim(),
			};
}

function bytesToBase64Url(bytes: Uint8Array): string {
	return btoa(String.fromCharCode(...bytes)).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
}

async function sha256Base64Url(value: string): Promise<string> {
	const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(value));
	return bytesToBase64Url(new Uint8Array(digest));
}

function payloadString(payload: Record<string, unknown>, key: string, maxLength: number): string {
	const value = typeof payload[key] === 'string' ? payload[key].trim() : '';
	return value.length <= maxLength ? value : '';
}

async function googleUpstream(url: string, form: URLSearchParams): Promise<Response> {
	const upstream = await fetch(url, {
		method: 'POST',
		headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
		body: form.toString(),
	});

	return new Response(await upstream.text(), {
		status: upstream.status,
		headers: {
			...corsHeaders,
			'Cache-Control': 'no-store',
			'Content-Type': upstream.headers.get('Content-Type') ?? 'application/json',
		},
	});
}

async function googleDeviceCode(payload: Record<string, unknown>, env: Env): Promise<Response> {
	if (payload.platform !== 'tv') return json({ error: 'unsupported_platform' }, 400);
	const { clientId, clientSecret } = googleCredentials(env, 'tv');
	if (!clientId) return json({ error: 'missing_google_tv_client_id' }, 500);
	if (!clientSecret) return json({ error: 'missing_google_tv_client_secret' }, 500);
	const codeChallenge = payloadString(payload, 'code_challenge', 128);
	if (!/^[A-Za-z0-9._~-]{43,128}$/.test(codeChallenge)) return json({ error: 'invalid_code_challenge' }, 400);

	const state = `${GOOGLE_TV_STATE_PREFIX}${crypto.randomUUID().replaceAll('-', '')}`;
	const session: GoogleTvSession = { codeChallenge, browser: payload.browser === 'true' };
	await env.WATCH_PARTY.put(googleTvSessionKey(state), JSON.stringify(session), {
		expirationTtl: GOOGLE_TV_SESSION_TTL_SECONDS,
	});

	const authorizeUrl = new URL(GOOGLE_AUTHORIZE_URL);
	authorizeUrl.searchParams.set('client_id', clientId);
	authorizeUrl.searchParams.set('redirect_uri', GOOGLE_TV_REDIRECT_URI);
	authorizeUrl.searchParams.set('response_type', 'code');
	authorizeUrl.searchParams.set('scope', GOOGLE_DRIVE_APPDATA_SCOPE);
	authorizeUrl.searchParams.set('code_challenge', codeChallenge);
	authorizeUrl.searchParams.set('code_challenge_method', 'S256');
	authorizeUrl.searchParams.set('access_type', session.browser ? 'online' : 'offline');
	authorizeUrl.searchParams.set('prompt', 'consent');
	authorizeUrl.searchParams.set('state', state);

	return json({
		device_code: state,
		user_code: '',
		verification_uri: authorizeUrl.toString(),
		expires_in: GOOGLE_TV_SESSION_TTL_SECONDS,
		interval: 5,
	});
}

async function googleToken(payload: Record<string, unknown>, env: Env): Promise<Response> {
	const platform = googlePlatform(payload.platform);
	if (!platform) return json({ error: 'unsupported_platform' }, 400);
	const grantType = payloadString(payload, 'grant_type', 128);
	const { clientId, clientSecret } = googleCredentials(env, platform);
	if (!clientId) return json({ error: `missing_google_${platform}_client_id` }, 500);
	if (!clientSecret) return json({ error: `missing_google_${platform}_client_secret` }, 500);

	const form = new URLSearchParams({
		client_id: clientId,
		client_secret: clientSecret,
		grant_type: grantType,
	});

	if (grantType === 'authorization_code') {
		if (platform !== 'desktop') return json({ error: 'unsupported_grant_type' }, 400);
		const code = payloadString(payload, 'code', 4096);
		const codeVerifier = payloadString(payload, 'code_verifier', 256);
		const redirectUri = payloadString(payload, 'redirect_uri', 256);
		if (!code) return json({ error: 'missing_code' }, 400);
		if (!codeVerifier) return json({ error: 'missing_code_verifier' }, 400);
		if (redirectUri !== GOOGLE_DESKTOP_REDIRECT_URI) return json({ error: 'invalid_redirect_uri' }, 400);
		form.set('code', code);
		form.set('code_verifier', codeVerifier);
		form.set('redirect_uri', GOOGLE_DESKTOP_REDIRECT_URI);
	} else if (grantType === 'refresh_token') {
		const refreshToken = payloadString(payload, 'refresh_token', 4096);
		if (!refreshToken) return json({ error: 'missing_refresh_token' }, 400);
		form.set('refresh_token', refreshToken);
	} else if (grantType === GOOGLE_DEVICE_GRANT) {
		if (platform !== 'tv') return json({ error: 'unsupported_grant_type' }, 400);
		const deviceCode = payloadString(payload, 'device_code', 4096);
		const codeVerifier = payloadString(payload, 'code_verifier', 256);
		if (!deviceCode) return json({ error: 'missing_device_code' }, 400);
		if (!codeVerifier) return json({ error: 'missing_code_verifier' }, 400);
		if (!deviceCode.startsWith(GOOGLE_TV_STATE_PREFIX)) return json({ error: 'invalid_device_code' }, 400);
		const key = googleTvSessionKey(deviceCode);
		const rawSession = await env.WATCH_PARTY.get(key);
		if (!rawSession) return json({ error: 'expired_token', error_description: 'Authorization session expired.' }, 400);
		const session = JSON.parse(rawSession) as GoogleTvSession;
		if ((await sha256Base64Url(codeVerifier)) !== session.codeChallenge) {
			return json({ error: 'invalid_grant', error_description: 'PKCE verification failed.' }, 400);
		}
		if (session.error) {
			await env.WATCH_PARTY.delete(key);
			return json({ error: session.error, error_description: session.errorDescription ?? '' }, 400);
		}
		if (!session.code) {
			return json({ error: 'authorization_pending', error_description: 'Waiting for Google authorization.' }, 428);
		}
		form.set('grant_type', 'authorization_code');
		form.set('code', session.code);
		form.set('code_verifier', codeVerifier);
		form.set('redirect_uri', GOOGLE_TV_REDIRECT_URI);
		const response = await googleUpstream(GOOGLE_TOKEN_URL, form);
		await env.WATCH_PARTY.delete(key);
		return response;
	} else {
		return json({ error: 'unsupported_grant_type' }, 400);
	}

	return googleUpstream(GOOGLE_TOKEN_URL, form);
}

const authResponseHeaders = {
	...corsHeaders,
	'Cache-Control': 'no-store',
	'Referrer-Policy': 'no-referrer',
	'Access-Control-Expose-Headers': 'X-Request-Id, CF-Ray',
};

function aniListBrowserProofCookie(state: string, value: string, maxAge: number): string {
	return '__Host-mirushin-anilist-' + state + '=' + value + '; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=' + maxAge;
}

function aniListCallbackPage(): Response {
	return trackerLoginPage('AniList', 'waiting', { script: `
		const fragment = new URLSearchParams(location.hash.slice(1));
		const query = new URLSearchParams(location.search);
		history.replaceState(null, "", location.pathname);
		const state = fragment.get("state") || query.get("state");
		const token = fragment.get("access_token");
		const error = fragment.get("error") || query.get("error");
		const expiry = Number(fragment.get("expires_in"));
		const failed = () => location.replace("/anilist/complete?status=error");
		if (state && (token || error)) {
			fetch(location.pathname, {method:"POST", headers:{"Content-Type":"application/json"},
				body:JSON.stringify({state, access_token:token, expires_in:expiry, denied:!!error})})
				.then(result => {
					if (result.ok) location.replace("/anilist/complete" + (error ? "?status=denied" : ""));
					else failed();
				}).catch(failed);
		} else failed();
	` });
}

async function anilistRoute(request: Request, url: URL, env: Env): Promise<Response> {
	if (request.method === 'GET' && url.pathname === '/anilist/complete') {
		const tracker = url.searchParams.get('tracker');
		const provider = tracker === 'Shikimori' || tracker === 'MyAnimeList' || tracker === 'Google Drive' ? tracker : 'AniList';
		const status = url.searchParams.get('status');
		return trackerLoginPage(provider, status === 'error' || status === 'denied' ? status : 'success');
	}
	if (!aniListConfigured(env)) {
		return Response.json({ error: 'anilist_not_configured' }, { status: 503, headers: authResponseHeaders });
	}
	if (request.method === 'GET' && url.pathname === '/anilist/authorize') {
		const state = url.searchParams.get('state') ?? '';
		const challenge = url.searchParams.get('challenge') ?? '';
		if (!anilistProofPattern.test(state) || !anilistProofPattern.test(challenge)) {
			return Response.json({ error: 'invalid_session' }, { status: 400, headers: authResponseHeaders });
		}
		const session = env.ANILIST_LOGIN.getByName(state);
		const browserProof = btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(32))))
			.replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
		if (!await session.start(challenge, browserProof)) {
			return Response.json({ error: 'invalid_session' }, { status: 409, headers: authResponseHeaders });
		}
		return new Response(null, {
			status: 302,
			headers: {
				...authResponseHeaders,
				Location: aniListAuthorizeUrl(env, state).toString(),
				'Set-Cookie': aniListBrowserProofCookie(state, browserProof, 300),
			},
		});
	}
	if (request.method === 'GET' && url.pathname === '/anilist/callback') {
		return aniListCallbackPage();
	}
	if (request.method === 'POST' && url.pathname === '/anilist/callback') {
		const headers = { 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer' };
		if (request.headers.get('Origin') !== url.origin ||
			request.headers.get('Content-Type')?.split(';')[0] !== 'application/json') {
			return Response.json({ error: 'invalid_origin' }, { status: 403, headers });
		}
		const body = await readJsonObject(request, 16 * 1024);
		const state = body?.state;
		const accessToken = body?.access_token;
		const expiresIn = body?.expires_in;
		const denied = body?.denied === true;
		if (typeof state !== 'string' || !anilistProofPattern.test(state) || (!denied &&
			(typeof accessToken !== 'string' || accessToken.length > 8192 || !aniListTokenPattern.test(accessToken) ||
				typeof expiresIn !== 'number' || !Number.isSafeInteger(expiresIn) || expiresIn < 1 || expiresIn > 366 * 86400))) {
			return Response.json({ error: 'invalid_callback' }, { status: 400, headers });
		}
		const cookieName = '__Host-mirushin-anilist-' + state + '=';
		const browserProof = request.headers.get('Cookie')?.split(';')
			.map(cookie => cookie.trim()).find(cookie => cookie.startsWith(cookieName))?.slice(cookieName.length);
		if (!browserProof || !anilistProofPattern.test(browserProof)) {
			return Response.json({ error: 'invalid_session' }, { status: 403, headers });
		}
		const token = denied ? null : await sealAniListToken(env, state, accessToken as string, expiresIn as number);
		if (!await env.ANILIST_LOGIN.getByName(state).complete(browserProof, token)) {
			return Response.json({ error: 'invalid_session' }, { status: 403, headers });
		}
		return new Response(null, { status: 204, headers: { ...headers, 'Set-Cookie': aniListBrowserProofCookie(state, '', 0) } });
	}
	if (request.method === 'POST' && url.pathname === '/anilist/token') {
		const body = await readJsonObject(request, 16 * 1024);
		if (body?.action === 'availability') return new Response(null, { status: 204, headers: authResponseHeaders });
		const state = body?.state;
		const verifier = body?.verifier;
		if (typeof state !== 'string' || typeof verifier !== 'string' ||
			!anilistProofPattern.test(state) || !anilistProofPattern.test(verifier)) {
			return Response.json({ error: 'invalid_session' }, { status: 400, headers: authResponseHeaders });
		}
		const session = await env.ANILIST_LOGIN.getByName(state).redeem(verifier);
		if ('error' in session) {
			return Response.json({ error: session.error }, { status: session.status, headers: authResponseHeaders });
		}
		const expiresIn = Math.floor((session.token.expiresAt - Date.now()) / 1000);
		if (expiresIn < 1) return Response.json({ error: 'session_expired' }, { status: 410, headers: authResponseHeaders });
		try {
			const accessToken = await openAniListToken(env, state, session.token);
			return Response.json({ access_token: accessToken, expires_in: expiresIn }, { headers: authResponseHeaders });
		} catch {
			return Response.json({ error: 'session_expired' }, { status: 410, headers: authResponseHeaders });
		}
	}
	return Response.json({ error: 'not_found' }, { status: 404, headers: authResponseHeaders });
}

export default {
	async fetch(
		request: Request,
		env: Env,
		_context: ExecutionContext,
	): Promise<Response> {
		if (request.method === 'OPTIONS') return json({ ok: true });

		const url = new URL(request.url);

		if (!(await hasValidAppProof(request, url, env))) {
			return unauthorized();
		}

		if (url.pathname.startsWith('/anilist/')) return anilistRoute(request, url, env);

		const watchParty = await handleWatchParty(request, url, env);
		if (watchParty) return watchParty;

		if (request.method === 'GET' && url.pathname === '/callback') {
			return callbackPage(request, url, env);
		}

		if (request.method === 'GET' && url.pathname === '/mal/authorize') {
			return malAuthorize(url, env);
		}

		if (request.method === 'GET' && url.pathname === '/shikimori/authorize') {
			return shikimoriAuthorize(url, env);
		}

		const postRoutes = new Set(['/mal/token', '/token']);
		if (request.method !== 'POST' || !postRoutes.has(url.pathname)) {
			return json({ error: 'not_found' }, 404);
		}

		const body = await readJsonObject(request, 64 * 1024);
		if (!body || typeof body !== 'object') {
			return json({ error: 'invalid_request' }, 400);
		}

		const payload = body as Record<string, unknown>;

		if (url.pathname === '/mal/token') {
			if (payload.action === 'browser_login') return malBrowserToken(payload, env);
			if (payload.action === 'api') return malApi(request, payload);
			return malToken(payload, env);
		}
		if (payload.provider === 'google') {
			if (payload.action === 'device_code') return googleDeviceCode(payload, env);
			if (payload.action === 'token') return googleToken(payload, env);
			return json({ error: 'unsupported_google_action' }, 400);
		}
		if (payload.provider === 'shikimori' && payload.action === 'browser_login') {
			return shikimoriBrowserToken(payload, env);
		}
		return shikimoriToken(payload, env);
	},
} satisfies ExportedHandler<Env>;
