import { DurableObject } from 'cloudflare:workers';

const SESSION_TTL_MS = 5 * 60 * 1000;
const SESSION_KEY = 'login';
export const anilistProofPattern = /^[A-Za-z0-9_-]{43}$/;
export const aniListTokenPattern = /^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/;

export interface AniListEnv {
	ANILIST_CLIENT_ID?: string;
	ANILIST_CLIENT_SECRET?: string;
	ANILIST_LOGIN: DurableObjectNamespace<AniListLoginSession>;
}

interface LoginSession {
	challenge: string;
	browserProof: string;
	expiresAt: number;
	token?: SealedToken;
	outcome?: 'denied' | 'consumed';
}

interface SealedToken {
	iv: Uint8Array;
	bytes: ArrayBuffer;
	expiresAt: number;
}

export function aniListConfigured(env: AniListEnv): boolean {
	return !!env.ANILIST_CLIENT_ID?.trim() && !!env.ANILIST_CLIENT_SECRET?.trim();
}

export function aniListAuthorizeUrl(env: AniListEnv, state: string): URL {
	const url = new URL('https://anilist.co/api/v2/oauth/authorize');
	// The implicit grant uses the callback registered on this OAuth client.
	// AniList rejects an explicit redirect_uri for response_type=token.
	url.search = new URLSearchParams({
		client_id: env.ANILIST_CLIENT_ID!.trim(),
		response_type: 'token',
		state,
	}).toString();
	return url;
}

export class AniListLoginSession extends DurableObject {
	async start(challenge: string, browserProof: string): Promise<boolean> {
		return this.ctx.storage.transaction(async (txn) => {
			const existing = await txn.get<LoginSession>(SESSION_KEY);
			if (existing && existing.expiresAt > Date.now()) return false;
			const expiresAt = Date.now() + SESSION_TTL_MS;
			await txn.put(SESSION_KEY, { challenge, browserProof, expiresAt });
			await txn.setAlarm(expiresAt);
			return true;
		});
	}

	async complete(browserProof: string, token: SealedToken | null): Promise<boolean> {
		return this.ctx.storage.transaction(async (txn) => {
			const session = await txn.get<LoginSession>(SESSION_KEY);
			if (!session || session.expiresAt <= Date.now() || session.outcome ||
				session.token || session.browserProof !== browserProof) return false;
			if (token) session.token = token;
			else session.outcome = 'denied';
			await txn.put(SESSION_KEY, session);
			return true;
		});
	}

	async redeem(verifier: string): Promise<{ token: SealedToken } | { status: number; error: string }> {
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
			if (!session.token) return { status: 428, error: 'authorization_pending' };
			const { browserProof, expiresAt, token } = session;
			await txn.put(SESSION_KEY, { browserProof, challenge, expiresAt, outcome: 'consumed' });
			return { token };
		});
	}

	async alarm(): Promise<void> {
		await this.ctx.storage.deleteAll();
	}
}

const encoder = new TextEncoder();

async function loginEncryptionKey(material: string): Promise<CryptoKey> {
	const key = await crypto.subtle.digest('SHA-256', encoder.encode(material));
	return crypto.subtle.importKey('raw', key, 'AES-GCM', false, ['encrypt', 'decrypt']);
}

export async function sealLoginResult(secret: string, state: string, token: string, expiresIn: number): Promise<SealedToken> {
	const iv = crypto.getRandomValues(new Uint8Array(12));
	const bytes = await crypto.subtle.encrypt(
		{ name: 'AES-GCM', iv, additionalData: encoder.encode(state) },
		await loginEncryptionKey(secret),
		encoder.encode(token),
	);
	return { iv, bytes, expiresAt: Date.now() + expiresIn * 1000 };
}

export async function openLoginResult(secret: string, state: string, token: SealedToken): Promise<string> {
	const plain = await crypto.subtle.decrypt(
		{ name: 'AES-GCM', iv: token.iv, additionalData: encoder.encode(state) },
		await loginEncryptionKey(secret),
		token.bytes,
	);
	return new TextDecoder().decode(plain);
}


export function sealAniListToken(env: AniListEnv, state: string, token: string, expiresIn: number): Promise<SealedToken> {
	return sealLoginResult('mirushin-anilist-login-v1:' + env.ANILIST_CLIENT_SECRET!.trim(), state, token, expiresIn);
}

export function openAniListToken(env: AniListEnv, state: string, token: SealedToken): Promise<string> {
	return openLoginResult('mirushin-anilist-login-v1:' + env.ANILIST_CLIENT_SECRET!.trim(), state, token);
}
