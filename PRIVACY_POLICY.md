# Privacy Policy

**English** · [Русский](docs/translations/PRIVACY_POLICY.ru.md) · [日本語](docs/translations/PRIVACY_POLICY.ja.md) · [Documentation](docs/README.md)

Effective date: September 24, 2026

This Privacy Policy applies to **MiruShin**, published by **emp0ry**, and to the repository at **https://github.com/emp0ry/MiruShin**.

## Summary

MiruShin offers local guest use. The experimental MiruShin ID integration adds an optional hosted account for settings synchronization. You can register by verified email or Google, subject to signup limits. MiruShin provides a media player and discovery interface. The app primarily stores settings and tokens on your device, then connects to third-party services you choose to use, such as TMDB, AniList, MyAnimeList, Shikimori, and user-installed addons.

Default MyAnimeList and Shikimori login uses a small Cloudflare Worker at `auth.emp0ry.com` to keep shared OAuth app credentials out of the public app binary. Watch with Friends also uses that Worker for short-lived room pairing. Optional Google Drive Sync stores app-private cross-device data in the signed-in user's Google Drive `appDataFolder`.

## Experimental MiruShin ID

The optional account uses Supabase Auth and PostgreSQL. The official preview project is in Frankfurt, Germany. Supabase manages email addresses, account and session identifiers, authentication records, verification and access tokens. If you set a username or declare an age group, the service stores that value with the relevant account. The age record includes a method, policy version and time of declaration. It needs no date of birth or identity document.

When you sign in on Web, MiruShin saves an encrypted session in this browser’s IndexedDB to restore sign-in on later visits. The browser stores the encryption key with the session. The saved session excludes your password and Google provider tokens. Sign out to remove it from this browser. Clearing site data also removes other local records.

If you enable cloud settings, the application sends changes to the theme, accent, startup page and layout options. Supabase retains current values and one revision while the account is active. Full libraries, event histories and downloaded files stay separate from MiruShin ID. Settings sync excludes credentials. Google Drive remains a separate optional service, described below.

You can separately turn on **Sync search and library**. Supabase then stores the order of your enabled search languages and each tab’s sort order and filters, including selected and excluded tags. These preferences can reveal your interests. They use ordinary account settings storage, outside the encrypted connections copy. Tab identifiers are hashed on the device. Search text and custom list names are excluded. Turning this off stops updates on this device and leaves the last cloud copy in place. For AniList, this also saves your title language, default library page, episode alert setting and scope, and automatic progress tracking preference. Browser notification permission stays on each device.

**Reader sync** is off by default. With your consent, MiruShin ID stores reading preferences and the most recent position for up to 100 online editions. These records include hashed edition and chapter identifiers, a page or paragraph, offsets, zoom and, for novels, a hash of the paragraph to locate it after edits. Hashes may reveal what you read to someone familiar with the catalog. Bookmarks, reading history and chapter content stay on your device. Disabling this option stops new transfers from that device. You can delete the cloud copy in Reader settings or by deleting your account. Other devices with sync enabled may upload data again.

**Encrypted connections (optional)**

In Settings → Connections → MiruShin ID, open Encrypted connections. Save your recovery key outside the app, select the groups you want and confirm Save encrypted copy. To restore, sign in to the same MiruShin ID, enter the key and choose Restore selected. Manual transfers affect only the selected groups.

For automatic updates, choose the groups on each trusted device and enable **Sync connections automatically**. Enter your recovery key once per device or browser profile. The first sync restores existing cloud groups and uploads missing ones. While MiruShin is open, it checks for changes after edits, on resume and every two minutes. If both copies changed, choose which one to save or restore.

Automatic sync is off by default. Enabling it saves the key in device secure storage or in an encrypted browser record. Scripts running on this site can use browser storage, so avoid shared browsers. Turning it off or signing out of MiruShin ID removes the saved key on this device. Keep a separate copy in your password manager. A new sign-in or clearing site data requires the key again.

Depending on your selection, the copy can include all AniList accounts and linked MyAnimeList and Shikimori sessions, custom OAuth settings, Google Drive account details and tokens, Worker addresses and pairing keys for Legacy Web and Web Push, and personal Fanart.tv, TMDB and TVDB keys and subscriber PIN. Browsers do not save Drive refresh tokens. A provider may require a new sign-in.

The app encrypts the copy on your device with AES-256-GCM. Supabase stores the encrypted copy and its revision under your account. The recovery key is never sent to MiruShin ID or included in account exports. Anyone with access to the account and key can restore the copy. A lost key cannot be recovered. Delete cloud copy or delete your account to remove the live copy. This does not revoke sessions on other devices.

On compatible preview servers you can separately enable Resume across devices. This sends language, player and reading preferences, up to 100 current positions on version 2 servers (16 on older servers) and up to 12 addon identity hashes with protocol, order and enabled state. Media identifiers and positions can reveal viewing or reading interests. Addon hashes can identify common installations. A separate Save reference action lets you designate up to 24 public root manifests. This stores the domain, protocol, installation identity digest, priority and enabled state so another device can reconstruct the address. A domain may reveal your interests. Never approve a personal or private address. Preview contacts that host before installation. You can remove the cloud reference without uninstalling the addon. Configure private sources and approve installations locally. Turning sync off leaves the last cloud copy in place. Account export and deletion cover these records.

You can export supported cloud account data as JSON or permanently delete the live cloud account and its associated settings and age record from MiruShin ID settings. Sign in again before export or deletion. Local files and external accounts are managed independently. Supabase may retain operational logs or backups under its service settings. The operator must confirm the applicable retention schedule before opening public signup. Account protection uses aggregate admission totals and per-account write counters. [Account deletion instructions](https://mirushin.emp0ry.com/account-deletion.html) · [Contact MiruShin support](mailto:support@emp0ry.com)

Cloudflare Turnstile processes browser and connection information during account security checks to help prevent automated abuse. MiruShin sends the short-lived result to Supabase Auth for verification. Resend processes the recipient address, message content and delivery status for account confirmation, password recovery and account security notices. Open and click tracking are disabled. On supported builds, Google sign-in requests basic identity, email and profile information. Google processes the authentication request and Supabase uses the returned identity for your MiruShin ID account. The optional Google Drive integration has its own permissions and sign-in.

The Universal Addon Engine contacts Stremio-compatible and MiruShin Extended servers you choose. These services can receive your network address and the media or catalog IDs you request. Configured manifest URLs may contain account credentials for the addon. Native Full builds also support opt-in Legacy JS modules, which may make their own network requests. If you enable BitTorrent, peers and tracker operators may see your connection’s IP address and the requested info hash. The bundled desktop engine contacts tracker.opentrackr.org and open.stealth.si.

**Legacy Web (optional).** Your browser runs supported modules in an isolated JavaScript environment. Legacy JS manifest, script and module document requests go to the Cloudflare Worker you connect, then to hosts you allow. MiruShin does not operate a relay for these requests. Your Worker and Cloudflare can process requested URLs and search terms. Module authors can send title information to allowed sites. If the source refuses the Worker's stream lookup, you can allow the named addon to request public video links directly from the displayed host until you reload this tab. Choose **Always allow in all tabs** to remember this addon and domain in this browser, even after a reload. Revoke it in **Addons → Legacy Web → Direct playback permissions**. The saved permission includes the addon ID, a fingerprint of its code and settings, and the domain. It stays out of MiruShin ID sync. A change to the addon code requires new consent. The host receives your IP address and the requested path. The lookup uses browser CORS checks and omits cookies, the pairing key, addon headers and referrer. Direct media requests disclose your network address to the source. The tab temporarily remembers up to 16 unapproved hostnames for review in Legacy Web settings. It keeps media URLs returned in episode documents in memory per addon for up to 30 minutes of playback matching. Only use trusted modules and public links without credentials. Your browser stores the Worker address, approved hostnames and pairing key in local site storage, separate from regular backups. You can explicitly include the Worker address and pairing key in an encrypted MiruShin ID copy. The deployment button copies the key to your clipboard. Disconnect in Addons → Legacy Web to remove the local connection. Rotate the secret or remove the Worker in your Cloudflare account to revoke access on other devices.

## Device age ranges

Experimental App Store and Google Play profiles can receive an age band and its source from Apple or Google. MiruShin uses that device-local result for age-appropriate presentation and keeps it separate from the optional MiruShin ID declaration. The app sends no platform age response, parental permission, installation identifier or proof document to MiruShin Cloud, Drive, trackers or addons. The device's platform handles any age-sharing prompt.

The mature-content and artwork blur choices are stored on the device. The separate guest age declaration and opt-in are held in memory only on supported builds. They expire on restart or identity change. A signed-in eligible account on independent builds or official Web can remember its choice locally under an account-specific key. Eligibility is checked again. Provider requests may reveal the effective filter to the selected service. Private QA diagnostics record aggregate catalog counts and filter state without queries, titles or identity details. MiruShin uses provider labels and local presentation rules for artwork. MiruShin Cloud does not receive image files for classification.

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

Depending on the selected options, Drive can store the following data.

- Separate anime and manga Local Library workspaces for each AniList account, including complete checksummed Library checkpoints, operations, tombstones, provider bindings, tracker delivery state, and conflicts
- Render and filter metadata cached from connected catalog providers, such as titles, descriptions, artwork URLs, genres, studios, relations, episode/chapter totals, scores, popularity, favourites, and airing information
- Episode playback positions, completion state, watch cycles, and stream/source/server/voiceover/quality preferences

In version 3.2, new Drive preference and account uploads omit private credentials. They can include the selected profile ID, appearance, language, filters, reading direction and portable player settings. Eligible public root addon links can transfer without offline code. Sign in separately and configure private sources on each device. Each local sync journal stays linked to one Google account.

Versions through 3.1.1 can back up tracker sessions, custom client secrets, provider credentials, relay preferences and offline addon files. Existing Drive records can still contain these values. A restore may reinstate a saved session. Disconnecting leaves these backups in place.

Drive sync excludes Google Drive access and refresh tokens. They stay on the device unless you explicitly include Google Drive in an encrypted MiruShin ID copy. MiruShin's own shared OAuth client secrets remain in the Cloudflare Worker and are not included in the app or Drive data. Active Watch with Friends rooms, room IDs, invite/join tokens, participants, source cookies, downloaded media files, and temporary caches are not synced.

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
- AnimeThemes for opening and ending metadata and artwork. Opening anime details can send the catalog ID or title to AnimeThemes. Selecting Play requests the video from their server.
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

## Optional analytics on MiruShin Web

The [hosted web app](https://mirushin.emp0ry.com/app/) asks once per browser or installed web app before using Google Analytics 4. Declining keeps all features available. Native apps do not load this tag. The public product pages use separate website analytics.

If you allow analytics, cookies configured for 90 days help estimate visitors. The tag receives a fixed app address and records a browser or installed web app launch. Google also receives technical details about your device and connection. We exclude account IDs, private links, titles, searches, library contents and playback history. Advertising features are disabled for these events.

[Change your choice](https://mirushin.emp0ry.com/privacy#no-first-party-analytics-service) in the same browser to stop future collection. An installed web app may use separate storage. Clearing its site data resets this choice along with other local settings. The app respects Global Privacy Control and Do Not Track.

## AniList and episode alerts

Additional AniList alerts are off by default. On Android, iOS and macOS, MiruShin saves the event choices and last check per account locally. It checks selected events when you return and every five minutes during use. A lock screen alert may reveal the event type.

If you pair a native app, the device saves the Worker credentials and event choices in secure storage outside backups. The browser exchanges a single-use ten-minute code for a subscription on your Worker. It receives generic alerts through Web Push. The Worker stores the browser push endpoint and your AniList ID and event types while active. Signing out or changing accounts requests disconnection. If offline, the app retries when reopened and the registration expires after 31 days without renewal.

For background inbox alerts, you separately supply your own Worker with an [AniList access token](https://docs.anilist.co/guide/auth/) that has broad account access. The app sends the viewer ID and selected event types with the schedule. The Worker checks AniList every ten minutes and stores the selection and latest event ID and time for up to 31 days after the last schedule update. It does not request message contents or mark notifications read. The browser stores the alert label and selection locally. Disabling alerts requests cancellation. Remove the secret from Cloudflare separately.

When you connect Web Push, this browser saves the address of your personal Cloudflare Worker, a pairing key and a random device ID. If you select Web Push in MiruShin ID’s encrypted connections, only the Worker address and pairing key are included in that copy. Device IDs, subscriptions, reminder times and notification permissions stay out of account sync. The Worker creates a signing key for that device. When you enable alerts, it receives the device ID, your browser’s push endpoint and reminder times. It sends an empty signal through the browser’s push service.

Your browser stores the title, episode number and optional poster URL locally. To display a poster, the browser may request it from AniList’s image server when the alert arrives. Anyone who can see your lock screen may see the title, episode number and poster.

Turning off alerts or signing out of AniList clears local reminders and requests cancellation. The connection remains available. Disconnecting Web Push also removes local pairing settings and asks your Worker to delete this device’s signing key and queue. If unreachable, the Worker can retain the signing key. Pending reminders expire after the last scheduled alert or when the push service rejects an expired subscription. Schedules cover up to 31 days.

## User-Installed Modules

MiruShin does not ship with built-in addons. If you install third-party modules, those modules may make their own network requests and may process titles, episode information, stream URLs, or related data needed for their functionality.

You are responsible for reviewing and trusting any module you install.

## Account and Content Responsibility

If you connect AniList, MyAnimeList, Shikimori, or provide other credentials, you do so voluntarily. If you use your own content sources or third-party modules, you are responsible for the legality of that use and for any data those sources process.

## Data Sharing

MiruShin does not sell your personal data. Data may still be transmitted directly from your device to third-party services when you use features that depend on those services.

## Security

No software can guarantee absolute security. You are responsible for securing your devices, Google account, exported files, and any credentials you enter into the app. Older Drive backups may contain tracker sessions. Keep the recovery key for encrypted connections separate from your MiruShin ID sign-in details.

## Changes to This Policy

This Privacy Policy may be updated as MiruShin changes. When the policy is updated in the repository, the updated version becomes the current version.

### Public title cache in the 3.2 preview

The browser keeps a limited index of public Russian catalog text in IndexedDB, shared between tabs on the same origin. Older public title buckets migrate from local storage on first use. The native app keeps this index in a separate local SQLite database. Entries use provider identifiers and may indicate titles you browsed. The index is excluded from cloud synchronization. Clearing the metadata cache removes the index. A later online lookup can populate it again.
