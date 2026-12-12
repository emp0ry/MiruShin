# Privacy Policy

Effective date: September 24, 2026

This Privacy Policy applies to **MiruShin**, published by **emp0ry**, and to the repository at **https://github.com/emp0ry/MiruShin**.

## Summary

MiruShin offers local guest use. The experimental MiruShin ID integration adds an optional hosted account for settings synchronization. Public enrollment is closed. MiruShin provides a media player and discovery interface. The app primarily stores settings and tokens on your device, then connects to third-party services you choose to use, such as TMDB, AniList, MyAnimeList, Shikimori, and user-installed addons.

Default MyAnimeList and Shikimori login uses a small Cloudflare Worker at `auth.emp0ry.com` to keep shared OAuth app credentials out of the public app binary. Watch with Friends also uses that Worker for short-lived room pairing. Optional Google Drive Sync stores app-private cross-device data in the signed-in user's Google Drive `appDataFolder`.

## Experimental MiruShin ID

The optional account uses Supabase Auth and PostgreSQL. The official preview project is in Frankfurt, Germany. Supabase manages email addresses, account and session identifiers, authentication records, verification and access tokens. If you set a username or declare an age group, the service stores that value with the relevant account. The age record includes a method, policy version and time of declaration. It needs no date of birth or identity document.

If you enable cloud settings, the application sends changes to the theme, accent, startup page and layout options. Supabase retains current values and one revision while the account is active. The MiruShin ID service receives no library, watch or reading history, download files, addon credentials or tracker tokens. Google Drive remains a separate optional service, described below.

You can export supported cloud account data as JSON or permanently delete the live cloud account and its associated settings and age record from MiruShin ID settings. Sign in again before export or deletion. Local files and external accounts are managed independently. Supabase may retain operational logs or backups under its service settings. The operator must confirm the applicable retention schedule before opening public signup. Account protection uses aggregate admission totals and per-account write counters. [Account deletion instructions](https://mirushin.emp0ry.com/account-deletion.html) · [Contact MiruShin support](mailto:support@emp0ry.com)

Cloudflare Turnstile processes browser and connection information during account security checks to help prevent automated abuse. MiruShin sends the short-lived result to Supabase Auth for verification. Resend processes the recipient address, message content and delivery status for account confirmation, password recovery and account security notices. Open and click tracking are disabled. Google sign-in for MiruShin ID is disabled in the hosted preview. The optional Google Drive integration has its own permissions and sign-in.

The Universal Addon Engine contacts Stremio-compatible and MiruShin Extended servers you choose. These services can receive your network address and the media or catalog IDs you request. Configured manifest URLs may contain account credentials for the addon. Native Full builds also support opt-in Legacy Sora modules, which may make their own network requests. If you enable BitTorrent, peers and tracker operators may see your connection's IP address.

## Device age ranges

Experimental App Store and Google Play profiles can receive an age band and its source from Apple or Google. MiruShin uses that device-local result for age-appropriate presentation and keeps it separate from the optional MiruShin ID declaration. The app sends no platform age response, parental permission, installation identifier or proof document to MiruShin Cloud, Drive, trackers or addons. The device's platform handles any age-sharing prompt.

The mature-content and artwork blur choices are stored on the device. Adult metadata opt-in lasts for the current eligible session. MiruShin uses provider labels and local presentation rules for artwork. MiruShin Cloud does not receive image files for classification.

## Data Stored on Your Device

Depending on how you use the app, MiruShin may store the following locally on your device:

- App settings, theme preferences, language preferences, and player settings
- Metadata cache and image cache
- Local library data and playback progress
- Installed addon records and addon ordering
- Exported files you explicitly choose to create
- API credentials and session tokens you enter or receive through login, including TMDB, AniList, MyAnimeList, and Shikimori tokens

Sensitive tokens are intended to be stored using platform-secure storage where supported.

## Optional Google Drive Sync

If you explicitly connect Google Drive Sync, MiruShin uses the limited `drive.appdata` permission to store data in the private `appDataFolder` of the Google account you select. This data is not placed in the user's normal visible Drive files.

Synced data can include:

- Separate anime and manga Local Library workspaces for each AniList account, including complete checksummed Library checkpoints, operations, tombstones, provider bindings, tracker delivery state, and conflicts
- Render and filter metadata cached from connected catalog providers, such as titles, descriptions, artwork URLs, genres, studios, relations, episode/chapter totals, scores, popularity, favourites, and airing information
- Episode playback positions, completion state, watch cycles, and stream/source/server/voiceover/quality preferences
- Online and offline addon configuration and content, addon ordering, and user-added addon catalog sources
- Saved AniList account profiles and the MyAnimeList and Shikimori connections assigned to each profile
- AniList, MyAnimeList, and Shikimori access/refresh tokens required to restore those connections on another device
- User-provided tracker OAuth client identifiers and a user-provided Shikimori client secret when custom tracker credentials are enabled
- User-provided API connection settings and credentials, including Fanart.tv, TMDB, TVDB, addon web proxy, and AniList client configuration
- Persistent Watch with Friends connection preferences, including a self-hosted relay URL and trusted relay origins
- Per-account Library and app preferences, including language, title display, notifications, automatic progress tracking, default Library page, and per-page view/sort/filter choices

Google Drive OAuth access/refresh tokens remain on the device and are not uploaded into Drive. MiruShin's own shared OAuth client secrets remain in the Cloudflare Worker and are not included in the app or Drive data. Active Watch with Friends rooms, room IDs, invite/join tokens, participants, source cookies, downloaded media files, and temporary caches are not synced.

Account and library records use separate account/workspace identifiers so switching AniList accounts does not overwrite another account's Local Library or MAL/Shikimori connections. Drive records use complete checksummed checkpoints plus immutable operation segments and deletion tombstones rather than uploading the live SQLite file.

Disconnecting Google Drive stops MiruShin from accessing the Drive account on that device. Data already written to `appDataFolder` may remain in the Google account until it is removed through the relevant Google account or app-data controls.

## Third-Party Services

MiruShin can send requests to third-party services when you enable or use related features. These may include:

- TMDB for metadata and imagery
- AniList for login, profile data, tracking, library sync, reviews, and social features
- MyAnimeList for login, profile data, tracker sync, and export/import workflows
- Shikimori for login, profile data, tracker sync, title data, and metadata enrichment flows
- Cloudflare Workers for default MyAnimeList and Shikimori OAuth authorization/token proxying, and for short-lived Watch with Friends room pairing
- Google Drive for optional private cross-device synchronization in the user's `appDataFolder`
- AniSkip for skip-marker data
- Discord for Rich Presence features on supported desktop platforms
- User-installed addons and any services those modules contact

These services operate under their own privacy policies and terms. MiruShin cannot control how third-party services or third-party modules collect, process, or retain data.

## OAuth Proxy

For default MyAnimeList and Shikimori login, MiruShin sends OAuth authorization codes and refresh-token requests through `auth.emp0ry.com`, a Cloudflare Worker operated for MiruShin. The Worker forwards those requests to the relevant provider and returns the provider response to the app.

The Worker is used to avoid shipping shared OAuth app credentials in public releases. It is not an analytics service. Cloudflare may process request metadata as part of providing and securing the Worker service.

## Watch with Friends

Watch with Friends uses `auth.emp0ry.com` only to exchange a temporary room offer
and answer while devices pair. After pairing, playback sync events travel over a
peer-to-peer WebRTC data channel between the devices. These events can include
the selected title/episode descriptor, addon and episode identifiers, playback
position, play/pause state, speed, selected server/quality/voiceover identifiers,
and host-granted guest permissions. MiruShin does not route video streams through
the Worker.

## No First-Party Analytics Service

Based on the repository codebase, MiruShin does not include its own hosted analytics backend, advertising SDK, or first-party telemetry service operated by `emp0ry`.

## User-Installed Modules

MiruShin does not ship with built-in addons. If you install third-party modules, those modules may make their own network requests and may process titles, episode information, stream URLs, or related data needed for their functionality.

You are responsible for reviewing and trusting any module you install.

## Account and Content Responsibility

If you connect AniList, MyAnimeList, Shikimori, or provide other credentials, you do so voluntarily. If you use your own content sources or third-party modules, you are responsible for the legality of that use and for any data those sources process.

## Data Sharing

MiruShin does not sell your personal data. Data may still be transmitted directly from your device to third-party services when you use features that depend on those services.

## Security

No software can guarantee absolute security. You are responsible for securing your devices, Google account, exported files, and any credentials you enter into the app. Enabling Google Drive Sync means tracker session credentials are copied to private app data in the Google account you select so other authorized MiruShin devices can restore them.

## Changes to This Policy

This Privacy Policy may be updated as MiruShin changes. When the policy is updated in the repository, the updated version becomes the current version.
