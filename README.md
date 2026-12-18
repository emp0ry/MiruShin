<p align="center">
  <img src="assets/icons/logo.png" alt="MiruShin logo" width="180">
</p>

<h1 align="center">MiruShin</h1>
<p align="center"><strong>A New Way to Watch.</strong></p>

<p align="center"><strong>English</strong> · <a href="README.ru.md">Русский</a> · <a href="README.ja.md">日本語</a> · <a href="docs/README.md">Documentation</a></p>

<p align="center">A media player, reader and local library for anime, manga, films and TV series.</p>

<p align="center">
  <a href="https://github.com/emp0ry/MiruShin/releases/latest">
    <img alt="Latest Release" src="https://img.shields.io/github/v/release/emp0ry/MiruShin?style=flat-square&logo=github&logoColor=white&label=Release&color=8b5cf6&labelColor=1f2937">
  </a>
  <a href="LICENSE">
    <img alt="License: GPL--3.0" src="https://img.shields.io/badge/License-GPL--3.0-8b5cf6?style=flat-square&labelColor=1f2937">
  </a>
</p>

<p align="center">
<a href="https://mirushin.emp0ry.com/app/">Open MiruShin Web</a> ·
<a href="https://github.com/emp0ry/MiruShin/releases/latest">Download for your device</a> ·
<a href="https://mirushin.emp0ry.com/">Website</a>
</p>

Browse titles and artwork from TMDB and AniList, save titles to your library and track episodes or chapters. You can start as a guest. MiruShin comes without videos, chapters or preinstalled playback addons. For playback and reading, connect a source you have permission to use.

## Getting started

1. **Catalogs.** Select the logo at the top left to switch between TMDB and AniList. On compact screens, use **More**. If your build needs a TMDB Read Access Token, enter it under **Settings → Connections → API Connections**.
2. **Library.** Open a title to save it and set its status or progress. Connecting AniList also gives you access to your profile, activity, favourites and reviews.
3. **Playback and reading.** Open **Addons**, enter a trusted manifest URL and review the addon before enabling it. Supported formats, audio tracks, subtitles and downloads depend on the source and device.
4. **Watch with Friends.** Create a room from the player or settings and share the code or QR code. Each participant opens their own source. The room synchronizes playback controls.

## Library sync

Select the AniList catalog, then connect AniList, MyAnimeList or Shikimori in **Settings → Connections**. Choose which list to read under **Settings → Data and storage → Library sync → Library sync source**. The default is AniList. Local edits can be sent to all connected trackers.

- **First import.** On Web and in the native apps, a new library with only the selected tracker connected imports its list automatically after a complete refresh. This first import does not write back to the tracker.
- **Review before merging.** If you have other trackers connected, local changes, previous deletions or a different approved account, MiruShin may ask you to review the list. Even with zero local entries, a merge can affect another connected tracker. Open **Import library** to check the entries before deciding.
- **Refresh.** Pull down in the library or use the refresh button. If the selected tracker is unavailable, MiruShin keeps your choice and pending local edits.
- **Switching accounts.** Each AniList account has its own local library and its own MyAnimeList and Shikimori connections.

<details>
<summary>Import and export files</summary>

- **Import a list** from another site via Library → Import list from file. Choose MyAnimeList XML (.xml or .xml.gz) or Shikimori JSON (.json). MiruShin checks title IDs online with AniList and, for Shikimori exports, Shikimori. Review the matches before adding new titles. No tracker login is required. Existing entries keep their progress. Unmatched titles are skipped.
- **Settings → Data and storage → Export** saves the current local library as MyAnimeList XML or Shikimori JSON, even offline.

Offline exports include canonical local edits even before tracker delivery.
Entries without a verified target ID, ambiguous bindings and deleted entries are
excluded. The export reports skipped entries. MAL XML preserves fuzzy start/finish dates
and manga volume progress. Shikimori JSON uses the actual Shikimori ID, never an
assumed MAL ID, and only fields supported by its importer (which has no date fields).

</details>

<details>
<summary>Google Drive sync and backups</summary>

- **Connect Google Drive Sync** to sync playback, source choices and portable settings. Starting with 3.2.0, new Drive preference and account uploads omit private credentials. They can include the selected profile ID, appearance, language, filters, reading direction and portable player settings. Eligible public root addon links can transfer without offline code. Sign in separately and configure private sources on each device. Each local sync journal stays linked to one Google account.
- **Sync full library (Experimental)** in Settings → Connections → Google Drive Sync is off by default, including after an update. This switch applies only to this device and is never synced through Drive. Enable it to restore or sync the complete Local Library. Existing backups and pending full-library changes are retained while it is off. Old cloud-only watch positions require temporarily enabling this switch. Updated devices publish their existing local positions into the compact format automatically. A new device with no local library uses the selected catalog when it becomes available.
- Versions through 3.1.1 can back up tracker sessions, custom client secrets, provider credentials, relay preferences and offline addon files. Existing Drive records can still contain these values. Treat those files as sensitive. Revoke exposed credentials with their issuer. Disconnecting leaves these backups in place. The private 3.2.0 reader ignores stored tracker credentials and cookies on import. It also filters legacy Drive segments before applying them. The portable download inventory includes only catalog references and episode or chapter numbers. Download the media again on the receiving device.
- **Disconnect** signs Drive Sync out only on this device and leaves the private backup intact. **Delete account** removes MiruShin's private Drive records and then disconnects the device. It never deletes the user's Google account or local library.

</details>

## Screenshots

<div align="center">

<img src="https://mirushin.emp0ry.com/assets/imgs/board.png?v=3.0.0" alt="MiruShin discovery board" width="49%">
<img src="https://mirushin.emp0ry.com/assets/imgs/player.png?v=window-rounded" alt="MiruShin macOS player showing Jujutsu Kaisen" width="49%">
<img src="https://mirushin.emp0ry.com/assets/imgs/board-wide.png" alt="MiruShin wide desktop Board with labeled sidebar navigation" width="100%">

</div>

<details><summary><h3>Mobile version</h3></summary>

<div align="center">

<img src="https://mirushin.emp0ry.com/assets/imgs/mobile_tmdb.png?v=3.0.0" alt="Mobile discovery" width="30%">
<img src="https://mirushin.emp0ry.com/assets/imgs/mobile_detail.png?v=3.0.0" alt="Mobile title detail" width="30%">
<img src="https://mirushin.emp0ry.com/assets/imgs/mobile_player.png" alt="Mobile player" width="30%">

</div>

</details>

<details>
<summary>Player and platform features</summary>

- **Player** features include HLS, MP4, DASH, autoplay and optional opening and ending skips using AniSkip markers on supported sources.
- **Interface** languages are English, Russian and Japanese.
- **Android TV** with remote-friendly navigation throughout.
- **Picture-in-Picture** and native player handoff where the platform supports it.
- **Host-controlled watch-party permissions** for guest play/pause, seek, and speed changes.
- **Discord Rich Presence** on supported desktops.
- **iPhone web player**. Tap Fullscreen to open the current video in the iOS player. Picture in Picture is available when the browser and video support it. Return to the page for MiruShin controls and overlay subtitles.
- **Full-display fullscreen on macOS**, including the space beside the camera housing, with an optional switch in Player settings. [Behavior and validation](docs/macos-fullscreen.md).
- **Content & Safety** for mature content, optional neutral adult metadata, and supported sensitive-artwork controls. [Content policy](CONTENT_POLICY.md)

</details>

<details>
<summary>Playback diagnostics</summary>

If playback briefly pauses, enable **Settings → Player → Playback diagnostics**.
The **D** key in the player marks a micro-pause without pausing playback.
The key works only while diagnostics are enabled, outside text fields, and without
Ctrl/Alt/Cmd/Shift modifiers. Holding it does not create repeated marks.
Use **Save diagnostic report** in Player Settings to save or share the report manually.
Diagnostics are at the end of Player Settings, away from routine playback controls.
The memory-only journal is bounded to the last ten minutes and includes the actual
MPV/FVP engine and route, playback/buffer transitions, commands, proxy timings,
local checkpoints, Drive activity and Flutter frame timings. Stream URLs, tokens,
cookies and credentials are omitted. Reports are not automatically saved to Drive.
Disable the mode to detach its additional observers. Diagnostics do not change
decoder, synchronization, seek preview or recovery settings. A recording is needed
before attributing micro-pauses to a specific cause.

</details>

## Download

[MiruShin Web](https://mirushin.emp0ry.com/app/) runs in the browser and is updated separately from the native apps. Playback through a file addon in the browser requires a self-contained MP4 served with CORS, without custom headers, up to 64 MiB in 45 seconds. For offline playback or the bundled desktop BitTorrent engine, use a compatible native package.

### Native apps

Choose a package from the [latest GitHub release](https://github.com/emp0ry/MiruShin/releases/latest).

| Platform | What to download |
| --- | --- |
| **Android / Android TV** | `.apk` |
| **iOS** | Unsigned `.ipa` for signing with a compatible installer, or add the source below |
| **Windows** | `.exe` installer, `.msi` installer, or portable `.zip` |
| **macOS** | `.dmg` |
| **Linux** | `AppImage`, `.tar.gz`, or `.deb` |

> [!NOTE]
> The independent Windows packages are unsigned. The macOS app has an ad hoc signature. Download only from this repository and check the SHA-256 digest on the release page before installing. Investigate any security warnings before continuing.

On Linux, the `.deb` desktop entry registers `mirushin://` links. AppImage
desktop integration uses the same scheme declaration. For the portable
`.tar.gz`, extract it and run `./install-url-handler.sh`. Run
`./install-url-handler.sh --remove` before deleting that copy. Removal only
clears the handler when it still points to the same portable executable.

Linux also needs an unlocked Secret Service session for secure storage. On a
minimal installation, set up the desktop keyring before launching MiruShin.
The Debian package recommends GNOME Keyring. A desktop that already provides
an unlocked Secret Service can use its existing keyring.

### iOS installation sources

On your iPhone or iPad, set up a compatible installer and select it below to add the MiruShin source.

<p align="center">
  <a href="https://intradeus.github.io/http-protocol-redirector/?r=altstore%3A%2F%2Fsource%3Furl%3Dhttps%3A%2F%2Fmirushin.emp0ry.com%2Fsource.json">
    <img alt="Add to AltStore" src="https://img.shields.io/badge/AltStore-Add%20Source-7E3FF2?style=for-the-badge&logoColor=white&labelColor=1f2937">
  </a>
  <a href="https://intradeus.github.io/http-protocol-redirector/?r=sidestore%3A%2F%2Fsource%3Furl%3Dhttps%3A%2F%2Fmirushin.emp0ry.com%2Fsource.json">
    <img alt="Add to SideStore" src="https://img.shields.io/badge/SideStore-Add%20Source-2D7CF0?style=for-the-badge&logoColor=white&labelColor=1f2937">
  </a>
  <a href="https://intradeus.github.io/http-protocol-redirector/?r=feather%3A%2F%2Fsource%2Fhttps%3A%2F%2Fmirushin.emp0ry.com%2Fsource.json">
    <img alt="Add to Feather" src="https://img.shields.io/badge/Feather-Add%20Source-15B8A6?style=for-the-badge&logoColor=white&labelColor=1f2937">
  </a>
  <a href="https://intradeus.github.io/http-protocol-redirector/?r=livecontainer%3A%2F%2Fsource%3Furl%3Dhttps%3A%2F%2Fmirushin.emp0ry.com%2Fsource.json">
    <img alt="Add to LiveContainer" src="https://img.shields.io/badge/LiveContainer-Add%20Source-FF6A00?style=for-the-badge&logoColor=white&labelColor=1f2937">
  </a>
</p>

To add the source manually, paste the URL below in **Sources → Add**.

```text
https://mirushin.emp0ry.com/source.json
```

## Addons

The Universal Addon Engine supports user-installed Stremio-compatible manifests and MiruShin Extended resources. Independent native builds support opt-in Legacy Sora modules. [Sora Web](sora-web-worker/) runs supported modules in an isolated browser environment with your own Cloudflare Worker. Available resources and playback capabilities depend on the addon, platform and edition. [Universal Addon Engine developer guide](docs/addon-engine/README.md)

### Sora Web

The Worker fetches public documents from domains you allow. Videos play directly from the source and must meet the browser’s format and CORS requirements. Check the service’s terms before allowing a domain.

[Open Addons](https://mirushin.emp0ry.com/app/#/addons) → **Sora Web** → **Deploy to Cloudflare**. The app copies a new pairing key. Confirm the deployment in your own Cloudflare account, paste the Worker address back into MiruShin and choose **Test and connect**. You can then add a trusted module by HTTPS link or from the clipboard. If a video service refuses a Worker request, **Allow in this tab** lets the selected addon request public video links directly from that domain until you reload. The service sees your IP address.

Choose **Always allow in all tabs** to remember this addon and domain in this browser, even after a reload. Revoke it in **Addons → Sora Web → Direct playback permissions**. No Sora relay is operated by MiruShin.

[Setup and test module](sora-web-worker/README.md) · [Инструкция на русском](sora-web-worker/README.ru.md) · [日本語ガイド](sora-web-worker/README.ja.md)

[![Deploy to Cloudflare](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/emp0ry/MiruShin/tree/main/sora-web-worker)

## Disclaimer

MiruShin uses external metadata services and does not host videos or chapters. You choose your sources and addons. Offline downloads from your sources are stored on your device. Builds can include public API client settings. Keep personal credentials private.

- Addons can make network requests. Legacy Sora modules run third-party JavaScript. Install only addons whose authors you trust and follow the terms of the services you connect.
- By using MiruShin you accept sole responsibility for the content you access and for complying with all applicable local, national, and international laws, including copyright, licensing terms, and other intellectual property rights. You must ensure you hold the legal right to access or use any content.
- The software is provided **"as is"** and **"as available"**, without warranties of any kind. To the maximum extent permitted by law, the developer accepts no liability for user actions, user-provided content, or third-party services or modules.
- This product uses the TMDB API but is not endorsed or certified by TMDB.
- Media Details gallery backgrounds are provided by [Fanart.tv](https://fanart.tv/). Maintainers can supply the registered project key through `FANART_TV_PUBLIC_API_KEY`. Users can optionally add their Fanart.tv personal key in API Connections for earlier access to newly added artwork.

## Legal

- [License](LICENSE)
- [Privacy Policy](PRIVACY_POLICY.md)
- [Legal Notice](LEGAL.md)

## For Developers

<details>
<summary>Build from source & project details</summary>

### Requirements

- Flutter (stable channel, Android CI pins 3.47.9 for the current Gradle/AGP toolchain)
- Dart SDK compatible with `sdk: ^3.11.4`

### Run locally

```bash
git clone https://github.com/emp0ry/MiruShin.git
cd MiruShin
flutter pub get --enforce-lockfile
cp -n .env.example .env
dart run build_runner build
flutter run
```

Set public provider configuration in `.env` before code generation. Keep personal credentials in Settings. Run a specific target with `flutter run -d macos`, `-d windows`, `-d linux`, or `-d android`.

For release profile selection and public client configuration, see [Distribution and age assurance](docs/distribution-readiness.md).

### AniList client defaults

- Mobile client ID `40342`, redirect `app://mirushin/auth`
- Desktop client ID `40343`, redirect `http://localhost:28372/`

On mobile the OAuth flow uses an embedded WebView callback. On desktop MiruShin listens for a localhost callback.

All default AniList clients share a request queue with a conservative rolling
budget and server-directed cooldowns (`Retry-After` / `X-RateLimit-Reset`).
Settings cache updates reuse the current account's remote settings instead of
fetching them again. Board snapshots stay fresh for five minutes, and background
Library updates retain the visible list and scroll position.

### MyAnimeList and Shikimori OAuth

Default MyAnimeList and Shikimori login goes through the Cloudflare Worker in
[`mirushin-auth`](mirushin-auth/). The same Worker also provides short-lived
Watch with Friends WebRTC pairing. Shared OAuth app credentials are Cloudflare
secrets and are not committed to this repository or bundled into Flutter builds.

For self-hosting, follow the [Worker setup guide](mirushin-auth/README.md#self-hosting) to configure your own domain, provider redirects, KV namespace and secrets.

### Project layout

```text
lib/
  app/        # app shell, routing, theme, localization
  core/       # shared infrastructure, constants, widgets, cache, utilities
  features/   # domain-focused feature modules
  shared/     # app-wide models and shared data structures
```

The public application-link routes and platform registration behavior are
documented in [`docs/DEEP_LINKS.md`](docs/DEEP_LINKS.md).

### Built with

Flutter · Riverpod · GoRouter · Dio · media_kit (mpv) & FVP · WebView Flutter · Flutter Secure Storage

</details>

## Credits

- [TMDB](https://www.themoviedb.org/) for metadata and imagery
- [AniList](https://anilist.co/) for profile, tracking, and social data
- [MyAnimeList](https://myanimelist.net/) for tracker sync and export workflows
- [Shikimori](https://shikimori.io/) for tracker sync and Russian-title enrichment flows
- [AniSkip](https://aniskip.com/) for OP/ED marker support

## Episode alerts on the web

After signing in to AniList, open **Profile → AniList Settings**. Enable **Airing Anime Notifications**, then **Episode alerts on this device** and allow notifications. On iOS or iPadOS 16.4 or later, add MiruShin to the Home Screen and launch it there. The browser schedules the next episode for up to 64 titles. Reopen MiruShin regularly to refresh the schedule.

Copy `airing-push/wrangler.jsonc` to `airing-push/wrangler.local.jsonc` and set your Worker name and rate limit namespace ID. If you self-host, set your origin in `airing-push/index.mjs` and the Worker URL and public VAPID key in `web/airing-client.js`. Store the corresponding private P-256 JWK only in the Worker secret `VAPID_KEY`. Deploy the Worker separately with `wrangler deploy --config airing-push/wrangler.local.jsonc`.

## Experimental MiruShin ID

Enable **Sync search and library** to carry over search languages, tab filters and sorting, AniList title language, default library page, airing preferences and automatic progress tracking. Searches and browser permissions stay on this device.

Web remembers your MiruShin ID in this browser when site storage is available. On a shared device, choose **Settings → Connections → MiruShin ID → Manage account → Sign out** before leaving. Private windows and clearing site data can remove the saved sign-in.

MiruShin ID is an optional account for a small set of portable preferences. Guest mode, tracker connections and Google Drive sync remain available. The hosted preview uses Supabase Auth, Cloudflare Turnstile and Resend for account emails. Open **Settings → Connections → MiruShin ID → Sign in**. Choose **Create account** to register by email or **Continue with Google** on supported builds. New accounts are subject to server availability and signup limits. Google sign-in uses a separate permission request from Drive. Compatible servers can synchronize up to 100 current watching and reading positions. You can also save individual public addon references for review on another device. Contact [support@emp0ry.com](mailto:support@emp0ry.com) for help or follow the [account deletion instructions](https://mirushin.emp0ry.com/account-deletion.html).

[Preview terms](TERMS_OF_SERVICE.md) · [Privacy](PRIVACY_POLICY.md) · [Content policy](CONTENT_POLICY.md) · [Security reporting](SECURITY.md) · [Third-party notices](THIRD_PARTY_NOTICES.md)

## Distribution profiles

MiruShin is a media client with optional tracker accounts and user-installed data sources. Structured Stremio-compatible and MiruShin Extended addons use fixed app capabilities. Legacy Sora executes downloaded scripts with consent in supported independent builds. Official Web uses a separate QuickJS sandbox and a personal Worker. Marketplace build profiles are experimental and preserve standard playback, metadata and local library functions. See the channel-specific feature and review matrix. [Distribution readiness](docs/distribution-readiness.md)

## Website

The [product website](https://mirushin.emp0ry.com/) is also available at [emp0ry.com/MiruShin/](https://emp0ry.com/MiruShin/). Website sources and publication are maintained in the private emp0ry.com project. Native releases refresh the website downloads and iOS feed. The Web build is published independently under `/app/`.

[Support the Project](https://www.buymeacoffee.com/emp0ry)
