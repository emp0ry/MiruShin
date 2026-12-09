declare module "cloudflare:test" {
	interface ProvidedEnv extends Env {
		WATCH_PARTY: KVNamespace;
		ANILIST_LOGIN: DurableObjectNamespace<import('../src/anilist').AniListLoginSession>;
	}
}
