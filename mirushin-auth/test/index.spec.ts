import { env } from 'cloudflare:workers';
import { createExecutionContext, waitOnExecutionContext } from 'cloudflare:test';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import worker from '../src/index';

const IncomingRequest = Request<unknown, IncomingRequestCfProperties>;

// Merge the test-pool env (which carries the WATCH_PARTY KV binding from
// wrangler.jsonc) with the OAuth secrets the existing tests rely on.
const baseEnv = {
	...env,
	SHIKIMORI_CLIENT_ID: 'shiki-client',
	SHIKIMORI_CLIENT_SECRET: 'shiki-secret',
	SHIKIMORI_REDIRECT_URI: 'https://auth.emp0ry.com/callback',
	SHIKIMORI_USER_AGENT: 'MiruShin',
	MAL_CLIENT_ID_DESKTOP: 'mal-desktop',
	MAL_CLIENT_ID_MOBILE: 'mal-mobile',
	MAL_CLIENT_ID_WEB: 'mal-web',
	MAL_CLIENT_SECRET_WEB: 'mal-web-secret',
	ANILIST_CLIENT_ID: 'anilist-client',
	ANILIST_CLIENT_SECRET: 'anilist-test-secret',
	APP_PROOF_SECRET: 'test-app-proof-secret',
};

interface ExpectedUpstream {
	url: string;
	method: string;
	check?: (request: Request) => Promise<void> | void;
	response: Response;
}

const expectedUpstream: ExpectedUpstream[] = [];
const unexpectedUpstream: string[] = [];

function expectUpstream(url: string, method: string, response: Response, check?: ExpectedUpstream['check']) {
	expectedUpstream.push({ url, method, response, check });
}

function hex(buffer: ArrayBuffer): string {
	return [...new Uint8Array(buffer)].map((byte) => byte.toString(16).padStart(2, '0')).join('');
}

async function appProofHeaders(): Promise<Record<string, string>> {
	const timestamp = Math.floor(Date.now() / 1000).toString();
	const encoder = new TextEncoder();
	const key = await crypto.subtle.importKey('raw', encoder.encode(baseEnv.APP_PROOF_SECRET), { name: 'HMAC', hash: 'SHA-256' }, false, [
		'sign',
	]);
	const signature = hex(await crypto.subtle.sign('HMAC', key, encoder.encode(timestamp)));
	return {
		'x-mirushin-timestamp': timestamp,
		'x-mirushin-signature': signature,
	};
}

async function appProofQuery(): Promise<string> {
	const headers = await appProofHeaders();
	const params = new URLSearchParams({
		ms_ts: headers['x-mirushin-timestamp'],
		ms_sig: headers['x-mirushin-signature'],
	});
	return params.toString();
}

async function pkceChallenge(verifier: string): Promise<string> {
	const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier));
	const binary = String.fromCharCode(...new Uint8Array(digest));
	return btoa(binary).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
}

async function fetchWorker(
	path: string,
	init?: RequestInit<IncomingRequestCfProperties>,
	options: { proof?: boolean } = {},
) {
	const headers = new Headers(init?.headers);
	const proof = options.proof ?? path !== '/callback';
	if (proof) {
		const appProof = await appProofHeaders();
		for (const [key, value] of Object.entries(appProof)) {
			headers.set(key, value);
		}
	}

	const request = new IncomingRequest(`https://auth.emp0ry.com${path}`, {
		...init,
		headers,
	});
	const ctx = createExecutionContext();
	const response = await worker.fetch(request, baseEnv, ctx);
	await waitOnExecutionContext(ctx);
	return response;
}

describe('mirushin-auth worker', () => {
	beforeEach(() => {
		vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
			const request = new Request(input, init);
			const expected = expectedUpstream[0];
			if (!expected || request.url !== expected.url || request.method !== expected.method) {
				unexpectedUpstream.push(`${request.method} ${request.url}`);
				throw new Error('Unexpected outbound request in Worker test');
			}
			await expected.check?.(request);
			expectedUpstream.shift();
			return expected.response;
		});
	});

	afterEach(() => {
		vi.unstubAllGlobals();
		const pending = expectedUpstream.splice(0).map(({ method, url }) => `${method} ${url}`);
		const unexpected = unexpectedUpstream.splice(0);
		expect({ pending, unexpected }).toEqual({ pending: [], unexpected: [] });
	});

	it('renders a callback error instead of throwing when no code is present', async () => {
		const response = await fetchWorker('/callback');

		expect(response.status).toBe(400);
		expect(await response.text()).toContain('Sign-in could not finish');
	});

	it('keeps the branded Shikimori manual fallback with a safe desktop redirect', async () => {
		const response = await fetchWorker('/callback?code=example%22%3C%2Fscript%3E&state=expected');
		const html = await response.text();
		expect(response.headers.get('cache-control')).toBe('no-store');
		expect(html).toContain('>新</span>MiruShin');
		expect(html).toContain('>Shikimori</p>');
		expect(html).toContain('readonly value="example&quot;&lt;/script&gt;"');
		expect(html).toContain('localhost:28374/?code=example%22%3C%2Fscript%3E&state=expected');
	});

	it('rejects protected routes without an app proof', async () => {
		const response = await fetchWorker(
			'/watch-party/rooms',
			{
				method: 'POST',
				headers: { 'content-type': 'application/json' },
				body: JSON.stringify({ offer: { type: 'offer', sdp: 'host-sdp' } }),
			},
			{ proof: false },
		);

		expect(response.status).toBe(401);
		expect((await response.json()) as unknown).toEqual({
			error: 'unauthorized',
		});
	});

	it('redirects default Shikimori authorization through the Worker', async () => {
		const response = await fetchWorker('/shikimori/authorize?state=shikimori', {
			redirect: 'manual',
		});

		expect(response.status).toBe(302);
		const location = new URL(response.headers.get('location') ?? '');
		expect(location.origin).toBe('https://shikimori.io');
		expect(location.pathname).toBe('/oauth/authorize');
		expect(location.searchParams.get('client_id')).toBe('shiki-client');
		expect(location.searchParams.get('redirect_uri')).toBe('https://auth.emp0ry.com/callback');
	});

	it('automatically exchanges a Shikimori browser code using a cookie-bound callback and one-time proof', async () => {
		const verifier = 'v'.repeat(43);
		const state = 'shikimori_web_' + 's'.repeat(43);
		const params = new URLSearchParams({ state, challenge: await pkceChallenge(verifier) });
		const start = await fetchWorker('/shikimori/authorize?' + params);
		expect(start.status).toBe(302);
		const authorize = new URL(start.headers.get('Location')!);
		expect(authorize.searchParams.get('state')).toBe(state);
		expect(authorize.searchParams.get('redirect_uri')).toBe('https://auth.emp0ry.com/callback');
		const cookie = start.headers.get('set-cookie')!;
		expect(cookie).toMatch(/; Secure; HttpOnly; SameSite=Lax; Max-Age=300$/);
		const redeem = (proof: string) => fetchWorker('/token', {
			method: 'POST',
			headers: { 'Content-Type': 'application/json' },
			body: JSON.stringify({ provider: 'shikimori', action: 'browser_login', state, verifier: proof }),
		});
		expect((await redeem(verifier)).status).toBe(428);
		const callback = '/callback?' + new URLSearchParams({ state, code: 'example-code' });
		expect((await fetchWorker(callback, {}, { proof: false })).status).toBe(403);
		const accepted = await fetchWorker(callback, { headers: { Cookie: cookie.split(';')[0] } }, { proof: false });
		expect(accepted.status).toBe(303);
		expect(accepted.headers.get('set-cookie')).toContain('Max-Age=0');
		const location = accepted.headers.get('location')!;
		expect(location).not.toContain('example-code');
		expect(await (await fetchWorker(location, {}, { proof: false })).text()).toContain('Access approved');
		expect((await redeem('b'.repeat(43))).status).toBe(403);
		expectUpstream('https://shikimori.io/oauth/token', 'POST',
			Response.json({ access_token: 'example-access', refresh_token: 'example-refresh', expires_in: 3600 }));
		const token = await redeem(verifier);
		expect(token.status).toBe(200);
		expect(token.headers.get('cache-control')).toBe('no-store');
		expect(await token.json()).toMatchObject({ access_token: 'example-access', refresh_token: 'example-refresh' });
		expect((await redeem(verifier)).status).toBe(410);
	});

	it('identifies a Shikimori upstream failure without forwarding its body', async () => {
		expectUpstream('https://shikimori.io/oauth/token', 'POST',
			new Response('Private upstream diagnostics', { status: 500, headers: { 'X-Request-Id': 'shiki-request' } }),
			async (request) => expect(await request.text()).toBe(new URLSearchParams({
				grant_type: 'authorization_code',
				client_id: 'shiki-client',
				client_secret: 'shiki-secret',
				code: 'test-code',
				redirect_uri: 'https://auth.emp0ry.com/callback',
			}).toString()));
		const response = await fetchWorker('/token', {
			method: 'POST',
			body: JSON.stringify({ grant_type: 'authorization_code', code: 'test-code' }),
		});
		expect(response.status).toBe(502);
		expect(response.headers.get('x-request-id')).toBe('shiki-request');
		expect(response.headers.get('cache-control')).toBe('no-store');
		expect(await response.json()).toEqual({ error: 'shikimori_exchange_failed', provider_status: 500 });
	});

	it('accepts the AniList callback from its browser and redeems the token once', async () => {
		const state = 's'.repeat(43);
		const verifier = 'v'.repeat(43);
		const postToken = (value: string) => fetchWorker('/anilist/token', {
			method: 'POST', body: JSON.stringify({ state, verifier: value }),
		});
		const start = await fetchWorker(`/anilist/authorize?state=${state}&challenge=${await pkceChallenge(verifier)}`);
		expect(start.status).toBe(302);
		const authorize = new URL(start.headers.get('location')!);
		expect(authorize.origin + authorize.pathname).toBe('https://anilist.co/api/v2/oauth/authorize');
		expect(Object.fromEntries(authorize.searchParams)).toEqual({
			client_id: 'anilist-client', state, response_type: 'token',
		});
		expect((await postToken(verifier)).status).toBe(428);
		const cookie = start.headers.get('set-cookie')!;
		expect(cookie).toMatch(/; Secure; HttpOnly; SameSite=Lax; Max-Age=300$/);
		const page = await fetchWorker('/anilist/callback', {}, { proof: false });
		expect(page.status).toBe(200);
		expect(page.headers.get('referrer-policy')).toBe('no-referrer');
		expect(page.headers.get('content-security-policy')).toContain("connect-src 'self'");
		expect(await page.text()).toContain('history.replaceState');
		const token = 'header.payload.signature';
		const callback = (origin: string, sessionCookie: string) => fetchWorker('/anilist/callback', {
			method: 'POST',
			headers: { 'Content-Type': 'application/json', Origin: origin, Cookie: sessionCookie },
			body: JSON.stringify({ state, access_token: token, expires_in: 3600 }),
		}, { proof: false });
		const cookiePair = cookie.split(';')[0];
		expect((await callback('https://example.net', cookiePair)).status).toBe(403);
		expect((await callback('https://auth.emp0ry.com', '')).status).toBe(403);
		const accepted = await callback('https://auth.emp0ry.com', cookiePair);
		expect(accepted.status).toBe(204);
		expect(accepted.headers.get('set-cookie')).toContain('Max-Age=0');
		expect((await callback('https://auth.emp0ry.com', cookiePair)).status).toBe(403);
		expect((await postToken('x'.repeat(43))).status).toBe(403);

		const attempts = await Promise.all([postToken(verifier), postToken(verifier)]);
		expect(attempts.map((response) => response.status).sort()).toEqual([200, 410]);
		const redeemed = attempts.find((response) => response.ok)!;
		expect(redeemed.headers.get('cache-control')).toBe('no-store');
		const payload = await redeemed.json<{access_token: string; expires_in: number}>();
		expect(payload.access_token).toBe(token);
		expect(payload.expires_in).toBeGreaterThanOrEqual(3595);
		expect(payload.expires_in).toBeLessThanOrEqual(3600);
	});

	it('rejects AniList callbacks without a matching browser session', async () => {
		const callback = await fetchWorker(
			'/anilist/callback', {
				method: 'POST',
				headers: { 'Content-Type': 'application/json', Origin: 'https://auth.emp0ry.com' },
				body: JSON.stringify({ state: 'u'.repeat(43), denied: true }),
			}, { proof: false },
		);
		expect(callback.status).toBe(403);
	});

	it('reports AniList availability without creating a session', async () => {
		const init = { method: 'POST', body: JSON.stringify({ action: 'availability' }) };
		const response = await fetchWorker('/anilist/token', init);
		expect(response.status).toBe(204);
		expect(response.headers.get('cache-control')).toBe('no-store');
		expect((await fetchWorker('/anilist/token', init, { proof: false })).status).toBe(401);
	});

	it('accepts app proof query parameters for browser redirects', async () => {
		const proof = await appProofQuery();
		const response = await fetchWorker(`/shikimori/authorize?state=shikimori&${proof}`, { redirect: 'manual' }, { proof: false });

		expect(response.status).toBe(302);
	});

	it('redirects MAL authorization with the platform-specific client id', async () => {
		const response = await fetchWorker('/mal/authorize?platform=mobile&code_challenge=verifier&state=mal', { redirect: 'manual' });

		expect(response.status).toBe(302);
		const location = new URL(response.headers.get('location') ?? '');
		expect(location.origin).toBe('https://myanimelist.net');
		expect(location.pathname).toBe('/v1/oauth2/authorize');
		expect(location.searchParams.get('client_id')).toBe('mal-mobile');
		expect(location.searchParams.get('redirect_uri')).toBe('app://mirushin/auth');
	});

	it('completes browser MAL authorization with separate verifiers and the registered redirect', async () => {
		const state = 'mal_web_' + 'm'.repeat(43);
		const verifier = 'v'.repeat(43);
		const start = await fetchWorker('/mal/authorize?' + new URLSearchParams({ state, challenge: await pkceChallenge(verifier) }));
		expect(start.status).toBe(302);
		const destination = new URL(start.headers.get('location')!);
		expect(destination.origin).toBe('https://myanimelist.net');
		expect(destination.searchParams.get('client_id')).toBe('mal-web');
		expect(destination.searchParams.get('redirect_uri')).toBe('https://auth.emp0ry.com/callback');
		expect(destination.searchParams.get('code_challenge_method')).toBe('plain');
		const malVerifier = destination.searchParams.get('code_challenge');
		expect(malVerifier).not.toBe(verifier);
		const callbackUrl = '/callback?' + new URLSearchParams({ state, code: 'test-code' });
		expect((await fetchWorker(callbackUrl, {}, { proof: false })).status).toBe(403);
		const accepted = await fetchWorker(callbackUrl, {
			headers: { Cookie: start.headers.get('set-cookie')!.split(';')[0] },
		}, { proof: false });
		expect(accepted.status).toBe(303);
		expect(accepted.headers.get('location')).toBe('/anilist/complete?tracker=MyAnimeList');
		const post = (proof: string) => fetchWorker('/mal/token', {
			method: 'POST', body: JSON.stringify({ action: 'browser_login', state, verifier: proof }),
		});
		expect((await post(malVerifier!)).status).toBe(403);
		expectUpstream('https://myanimelist.net/v1/oauth2/token', 'POST',
			Response.json({ access_token: 'test-access', expires_in: 3600 }),
			async (request) => {
				const form = new URLSearchParams(await request.text());
				expect(form.get('client_secret')).toBe('mal-web-secret');
				expect(form.get('code_verifier')).toBe(malVerifier);
				expect(form.get('redirect_uri')).toBe('https://auth.emp0ry.com/callback');
			});
		expect(await (await post(verifier)).json()).toMatchObject({ access_token: 'test-access' });
		expect((await post(verifier)).status).toBe(410);
	});

	it('relays the browser MAL profile with CORS and rejects arbitrary endpoints and methods', async () => {
		const api = (method: string, path: string) => fetchWorker('/mal/token', {
			method: 'POST', headers: { Authorization: 'Bearer fixture-bearer', Origin: 'http://127.0.0.1:18987' },
			body: JSON.stringify({ action: 'api', method, path }),
		});
		expectUpstream('https://api.myanimelist.net/v2/users/@me?fields=id', 'GET',
			Response.json({ id: 123 }),
			(request) => expect(request.headers.get('Authorization')).toBe('Bearer fixture-bearer'));
		const profile = await api('GET', '/users/@me?fields=id');
		expect(profile.headers.get('access-control-allow-origin')).toBe('*');
		expect(profile.headers.get('cache-control')).toBe('no-store');
		expect(await profile.json()).toEqual({ id: 123 });
		expect((await api('GET', 'https://example.org/users/@me')).status).toBe(400);
		expect((await api('GET', '/users/@me/../../oauth/token')).status).toBe(400);
		expect((await api('DELETE', '/users/@me')).status).toBe(400);
	});

	it('runs a full watch-party signaling handshake', async () => {
		// Host creates a room with its offer.
		const created = await fetchWorker('/watch-party/rooms', {
			method: 'POST',
			headers: { 'content-type': 'application/json' },
			body: JSON.stringify({ offer: { type: 'offer', sdp: 'host-sdp' } }),
		});
		expect(created.status).toBe(200);
		const { code } = (await created.json()) as { code: string };
		expect(code).toMatch(/^[A-Z0-9]{6}$/);

		// Guest fetches the offer.
		const offerRes = await fetchWorker(`/watch-party/rooms/${code}`);
		expect(offerRes.status).toBe(200);
		expect((await offerRes.json()) as unknown).toEqual({
			offer: { type: 'offer', sdp: 'host-sdp' },
		});

		// No answer yet -> 204.
		const emptyAnswer = await fetchWorker(`/watch-party/rooms/${code}/answer`);
		expect(emptyAnswer.status).toBe(204);

		// Guest posts its answer; host fetches it. The wait flag is the production
		// low-request path: one host request can wait for the answer instead of
		// polling every second.
		const postAnswer = await fetchWorker(`/watch-party/rooms/${code}/answer`, {
			method: 'POST',
			headers: { 'content-type': 'application/json' },
			body: JSON.stringify({ answer: { type: 'answer', sdp: 'guest-sdp' } }),
		});
		expect(postAnswer.status).toBe(200);
		const answerRes = await fetchWorker(`/watch-party/rooms/${code}/answer?wait=1`);
		expect((await answerRes.json()) as unknown).toEqual({
			answer: { type: 'answer', sdp: 'guest-sdp' },
		});

		// After pairing the room is deleted and gone.
		const deleted = await fetchWorker(`/watch-party/rooms/${code}`, {
			method: 'DELETE',
		});
		expect(deleted.status).toBe(200);
		const afterDelete = await fetchWorker(`/watch-party/rooms/${code}`);
		expect(afterDelete.status).toBe(404);
	});

	it('rejects malformed room codes and missing offers', async () => {
		const badCode = await fetchWorker('/watch-party/rooms/abc');
		expect(badCode.status).toBe(400);

		const missingOffer = await fetchWorker('/watch-party/rooms', {
			method: 'POST',
			headers: { 'content-type': 'application/json' },
			body: JSON.stringify({}),
		});
		expect(missingOffer.status).toBe(400);

		const unknownRoom = await fetchWorker('/watch-party/rooms/ZZZZZZ');
		expect(unknownRoom.status).toBe(404);
	});
});
