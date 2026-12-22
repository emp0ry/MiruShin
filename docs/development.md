# MiruShin development

**English** · [Русский](development.ru.md) · [日本語](development.ja.md) · [Documentation](README.md)

## Requirements

- Flutter (stable channel; Android CI pins 3.47.9 for the current Gradle/AGP toolchain)
- Dart SDK compatible with `sdk: ^3.11.4`

## Run locally

```bash
git clone https://github.com/emp0ry/MiruShin.git
cd MiruShin
flutter pub get --enforce-lockfile
cp -n .env.example .env
dart run build_runner build
flutter run
```

Set public provider configuration in `.env` before code generation. Keep personal credentials in Settings. Run a specific target with `flutter run -d macos`, `-d windows`, `-d linux`, or `-d android`.

For release profile selection and public client configuration, see [Distribution and age assurance](distribution-readiness.md).

## AniList client defaults

- Mobile client ID: `40342`, redirect `app://mirushin/auth`
- Desktop client ID: `40343`, redirect `http://localhost:28372/`

On mobile the OAuth flow uses an embedded WebView callback; on desktop MiruShin listens for a localhost callback.

All default AniList clients share a request queue with a conservative rolling
budget and server-directed cooldowns (`Retry-After` / `X-RateLimit-Reset`).
Settings cache updates reuse the current account's remote settings instead of
fetching them again. Board snapshots stay fresh for five minutes, and background
Library updates retain the visible list and scroll position.

## MyAnimeList and Shikimori OAuth

Default MyAnimeList and Shikimori login goes through the Cloudflare Worker in
[`mirushin-auth`](../mirushin-auth/). The same Worker also provides short-lived
Watch with Friends WebRTC pairing. Shared OAuth app credentials are Cloudflare
secrets and are not committed to this repository or bundled into Flutter builds.

For self-hosting, follow the [Worker setup guide](../mirushin-auth/README.md#self-hosting) to configure your own domain, provider redirects, KV namespace and secrets.

## Project layout

```text
lib/
  app/        # app shell, routing, theme, localization
  core/       # shared infrastructure, constants, widgets, cache, utilities
  features/   # domain-focused feature modules
  shared/     # app-wide models and shared data structures
```

The public application-link routes and platform registration behavior are
documented in [`docs/DEEP_LINKS.md`](DEEP_LINKS.md).

## Built with

Flutter · Riverpod · GoRouter · Dio · media_kit (mpv) & FVP · WebView Flutter · Flutter Secure Storage

## Addons

The Universal Addon Engine supports user-installed Stremio-compatible manifests and MiruShin Extended resources. Independent native builds support opt-in Legacy Sora modules. [Sora Web](../sora-web-worker/) runs supported modules in an isolated browser environment with your own Cloudflare Worker. Available resources and playback capabilities depend on the addon, platform and edition. [Universal Addon Engine developer guide](addon-engine/README.md)

Media Details gallery backgrounds are provided by [Fanart.tv](https://fanart.tv/). Maintainers can supply the registered project key through `FANART_TV_PUBLIC_API_KEY`. Users can optionally add their Fanart.tv personal key in API Connections for earlier access to newly added artwork.

## Distribution profiles

MiruShin is a media client with optional tracker accounts and user-installed data sources. Structured Stremio-compatible and MiruShin Extended addons use fixed app capabilities. Legacy Sora executes downloaded scripts with consent in supported independent builds. Official Web uses a separate QuickJS sandbox and a personal Worker. Marketplace build profiles are experimental and preserve standard playback, metadata and local library functions. See the channel-specific feature and review matrix. [Distribution readiness](distribution-readiness.md)

## Website

The [product website](https://mirushin.emp0ry.com/) is also available at [emp0ry.com/MiruShin/](https://emp0ry.com/MiruShin/). Website sources and publication are maintained in the private emp0ry.com project. Native releases refresh the website downloads and iOS feed. The Web build is published independently under `/app/`.
