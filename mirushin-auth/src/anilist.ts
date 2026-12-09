import { DurableObject } from 'cloudflare:workers';

const REDIRECT_URI = 'https://auth.emp0ry.com/anilist/callback';
const SESSION_TTL_MS = 5 * 60 * 1000;
const SESSION_KEY = 'login';
export const anilistProofPattern = /^[A-Za-z0-9_-]{43}$/;

export interface AniListEnv {
	ANILIST_CLIENT_ID?: string;
	ANILIST_CLIENT_SECRET?: string;
	ANILIST_LOGIN: DurableObjectNamespace<AniListLoginSession>;
}

interface LoginSession {
	challenge: string;
	expiresAt: number;
	code?: string;
	outcome?: 'denied' | 'consumed';
}

export function aniListConfigured(env: AniListEnv): boolean {
	return !!env.ANILIST_CLIENT_ID?.trim() && !!env.ANILIST_CLIENT_SECRET?.trim();
}

export function aniListAuthorizeUrl(env: AniListEnv, state: string): URL {
	const url = new URL('https://anilist.co/api/v2/oauth/authorize');
	url.search = new URLSearchParams({
		client_id: env.ANILIST_CLIENT_ID!.trim(),
		redirect_uri: REDIRECT_URI,
		response_type: 'code',
		state,
	}).toString();
	return url;
}

export class AniListLoginSession extends DurableObject {
	async start(challenge: string): Promise<boolean> {
		return this.ctx.storage.transaction(async (txn) => {
			const existing = await txn.get<LoginSession>(SESSION_KEY);
			if (existing && existing.expiresAt > Date.now()) {
				return existing.challenge === challenge && !existing.code && !existing.outcome;
			}
			const expiresAt = Date.now() + SESSION_TTL_MS;
			await txn.put(SESSION_KEY, { challenge, expiresAt });
			await txn.setAlarm(expiresAt);
			return true;
		});
	}

	async complete(code: string | null): Promise<boolean> {
		return this.ctx.storage.transaction(async (txn) => {
			const session = await txn.get<LoginSession>(SESSION_KEY);
			if (!session || session.expiresAt <= Date.now() || session.outcome || session.code) return false;
			if (code) session.code = code;
			else session.outcome = 'denied';
			await txn.put(SESSION_KEY, session);
			return true;
		});
	}

	async redeem(verifier: string): Promise<{ code: string } | { status: number; error: string }> {
		const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier));
		const challenge = btoa(String.fromCharCode(...new Uint8Array(digest)))
			.replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
		return this.ctx.storage.transaction(async (txn) => {
			const session = await txn.get<LoginSession>(SESSION_KEY);
			if (!session) return { status: 428, error: 'authorization_pending' };
			if (session.expiresAt <= Date.now() || session.outcome === 'consumed') {
				return { status: 410, error: 'session_expired' };
			}
			if (session.challenge !== challenge) return { status: 403, error: 'invalid_verifier' };
			if (session.outcome === 'denied') return { status: 400, error: 'access_denied' };
			if (!session.code) return { status: 428, error: 'authorization_pending' };
			const { code, expiresAt } = session;
			await txn.put(SESSION_KEY, { challenge, expiresAt, outcome: 'consumed' });
			return { code };
		});
	}

	async alarm(): Promise<void> {
		await this.ctx.storage.deleteAll();
	}
}

export async function exchangeAniListCode(
	code: string,
	env: AniListEnv,
): Promise<{ status: number; data: Record<string, unknown> }> {
	try {
		const response = await fetch('https://anilist.co/api/v2/oauth/token', {
			method: 'POST',
			redirect: 'manual',
			headers: { Accept: 'application/json', 'Content-Type': 'application/json' },
			body: JSON.stringify({
				grant_type: 'authorization_code',
				client_id: env.ANILIST_CLIENT_ID!.trim(),
				client_secret: env.ANILIST_CLIENT_SECRET!.trim(),
				redirect_uri: REDIRECT_URI,
				code,
			}),
			signal: AbortSignal.timeout(12_000),
		});
		const data = response.ok ? await response.json<{ access_token?: string; expires_in?: number }>() : null;
		if (typeof data?.access_token === 'string' && data.access_token.trim() &&
			typeof data.expires_in === 'number' && Number.isFinite(data.expires_in) && data.expires_in > 0) {
			return { status: 200, data: { access_token: data.access_token, expires_in: data.expires_in } };
		}
		return { status: 502, data: { error: 'anilist_exchange_failed', provider_status: response.status } };
	} catch {
		return { status: 502, data: { error: 'anilist_exchange_unavailable' } };
	}
}
