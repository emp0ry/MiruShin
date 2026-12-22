<p align="center">
  <img src="assets/icons/logo.png" alt="MiruShin logo" width="180">
</p>

<h1 align="center">MiruShin</h1>
<p align="center"><strong>A New Way to Watch.</strong></p>

<p align="center"><strong>English</strong> · <a href="README.ru.md">Русский</a> · <a href="README.ja.md">日本語</a> · <a href="docs/README.md">Documentation</a></p>

<p align="center">
  <b>Discover anime, films and shows. Keep your library and progress together.</b>
</p>

<p align="center">
  <a href="https://github.com/emp0ry/MiruShin/releases/latest">
    <img alt="Latest Release" src="https://shieldcn.dev/github/release/emp0ry/MiruShin/stable.svg?size=xs&amp;label=Release&amp;color=8b5cf6&amp;split=true&amp;labelColor=1f2937">
  </a>
  <a href="https://github.com/emp0ry/MiruShin/releases/latest">
    <img alt="Total Downloads" src="https://shieldcn.dev/github/downloads/emp0ry/MiruShin.svg?size=xs&amp;label=Downloads&amp;color=ff6d00&amp;split=true&amp;labelColor=1f2937">
  </a>
  <img alt="Views" src="https://shieldcn.dev/views/repo/emp0ry/MiruShin.svg?size=xs&amp;label=Views&amp;color=2563eb&amp;split=true&amp;labelColor=1f2937">
  <a href="https://github.com/emp0ry/MiruShin/actions/workflows/verify.yml?query=branch%3Amain">
    <img alt="CI status" src="https://shieldcn.dev/github/ci/emp0ry/MiruShin.svg?workflow=verify.yml&amp;branch=main&amp;size=xs&amp;color=1f2937">
  </a>
  <a href="https://www.buymeacoffee.com/emp0ry">
    <img alt="Buy Me a Coffee" src="https://shieldcn.dev/badge/Buy_Me_a_Coffee-emp0ry-FFDD00.svg?size=xs&amp;logo=buymeacoffee&amp;logoColor=111827">
  </a>
 <img alt="Platforms" src="https://shieldcn.dev/badge/Platforms-Android_%7C_Android_TV_%7C_iOS_%7C_Windows_%7C_macOS_%7C_Linux_%7C_Web-111827.svg?size=xs">  <img alt="Trackers" src="https://shieldcn.dev/badge/Trackers-AniList_%7C_MAL_%7C_Shikimori-16A34A.svg?size=xs&amp;split=true&amp;labelColor=1f2937">
  <a href="LICENSE">
    <img alt="License: GPL-3.0" src="https://shieldcn.dev/badge/License-GPL--3.0-8b5cf6.svg?size=xs&amp;split=true&amp;labelColor=1f2937">
  </a>
</p>

<p align="center">
<a href="https://mirushin.emp0ry.com/app/">Open MiruShin Web</a> ·
<a href="https://github.com/emp0ry/MiruShin/releases/latest">Download for your device</a> ·
<a href="https://mirushin.emp0ry.com/">Website</a>
</p>

The Universal Addon Engine supports user-installed Stremio-compatible manifests and MiruShin Extended resources. Independent native builds support opt-in Legacy Sora modules. [Sora Web](sora-web-worker/) runs supported modules in an isolated browser environment with your own Cloudflare Worker. Available resources and playback capabilities depend on the addon, platform and edition. [Universal Addon Engine developer guide](docs/addon-engine/README.md)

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

## What You Can Do

| | |
| --- | --- |
| 🔥 **Discover** | Browse trending, popular, and filtered rails. Switch between TMDB and AniList catalogs anytime. |
| 📚 **Library** | Keep your own library, sync AniList, MyAnimeList, and Shikimori, continue watching, and track your progress in one place. |
| ☁️ **Google Drive Sync** | Back up portable settings, progress and eligible addon links. Full library sync is optional. |
| ▶️ **Watch** | Play HLS, MP4, and DASH with quality selection, voiceovers, subtitles, and autoplay next. |
| 👥 **Watch Together** | Create a Watch with Friends room by code or QR and sync playback peer-to-peer across devices. |
| 📥 **Offline** | Download episodes from the watch page and play them later from the Downloaded library tab. |
| ⏭️ **Skip Smartly** | AniSkip markers let you jump openings and endings automatically. |
| 👤 **Profile** | View AniList activity, favourites, feed, statistics, and reviews. MAL XML and Shikimori JSON exports work offline from Settings → Export, using the active Local Library workspace. |
| 🎨 **Make It Yours** | English, Russian, and Japanese UI with themes, accent colors, and layouts for mobile, desktop, and TV. |

### Playback diagnostics

If playback briefly pauses, enable **Settings → Player → Playback diagnostics**.
The **D** key in the player marks a micro-pause without pausing playback.
The key works only while diagnostics are enabled, outside text fields, and without
Ctrl/Alt/Cmd/Shift modifiers. Holding it does not create repeated marks.
Use **Save diagnostic report** in Player Settings to save/share the report manually.
Diagnostics are at the end of Player Settings, away from routine playback controls.
The memory-only journal is bounded to the last ten minutes and includes the actual
MPV/FVP engine and route, playback/buffer transitions, commands, proxy timings,
local checkpoints, Drive activity and Flutter frame timings. Stream URLs, tokens,
cookies and credentials are omitted. Reports are not automatically saved to Drive.
Disable the mode to detach its additional observers. Diagnostics do not change
decoder, synchronization, seek preview or recovery settings; a recording is needed
before attributing micro-pauses to a specific cause.

Offline exports include canonical local edits even before tracker delivery.
Entries without a verified target ID, ambiguous bindings and deleted entries are
excluded; skipped entries are reported. MAL XML preserves fuzzy start/finish dates
and manga volume progress. Shikimori JSON uses the actual Shikimori ID, never an
assumed MAL ID, and only fields supported by its importer (which has no date fields).

**More goodies**

- 📺 **Android TV** with remote-friendly navigation throughout.
- 🖼️ **Picture-in-Picture** and native player handoff where the platform supports it.
- 🔐 **Host-controlled watch-party permissions** for guest play/pause, seek, and speed changes.
- 🎮 **Discord Rich Presence** on supported desktops.
- 📱 **iPhone web player**. Tap Fullscreen to open the current video in the iOS player. Picture in Picture is available when the browser and video support it. Return to the page for MiruShin controls and overlay subtitles.
- 🖥️ **Full-display fullscreen on macOS**, including the space beside the camera housing, with an optional switch in Player settings. [Behavior and validation](docs/macos-fullscreen.md).
- 🔄 **Tracker sync** for AniList, MyAnimeList, and Shikimori account workflows.
- 🔐 **Per-account workspaces** so switching AniList accounts also switches that account's Local Library and MAL/Shikimori connections.
- 📥 **Import a list** from another site via Library → Import list from file. Choose MyAnimeList XML (.xml or .xml.gz) or Shikimori JSON (.json). MiruShin checks title IDs online with AniList and, for Shikimori exports, Shikimori. Review the matches before adding new titles. No tracker login is required. Existing entries keep their progress. Unmatched titles are skipped.
- 📤 **Exports** to MyAnimeList XML and Shikimori JSON.
- 🧩 **Addons** for source search, installable from a manifest URL.
- **Content & Safety** for mature content, optional neutral adult metadata, and supported sensitive-artwork controls. [Content policy](CONTENT_POLICY.md)

## Download

[Open MiruShin Web](https://mirushin.emp0ry.com/app/) to browse in your browser. The Web client is deployed separately. Browser addon playback requires a self-contained MP4 served with CORS, without custom headers, up to 64 MiB in 45 seconds. For offline playback or the bundled desktop BitTorrent engine, use a compatible native package.

### Sora Web

[Open Addons](https://mirushin.emp0ry.com/app/#/addons) → **⋯** → **Sora Web** → **Deploy to Cloudflare**. The app copies a new pairing key. Confirm the deployment in your own Cloudflare account, paste the Worker address back into MiruShin and choose **Test and connect**. You can then add a trusted module by HTTPS link or from the clipboard. Your Worker reads public documents from domains you allow. If a video service refuses a Worker request, **Allow in this tab** lets the selected addon request public video links directly from that domain until you reload. The service sees your IP address.

Choose **Always allow in all tabs** to remember this addon and domain in this browser, even after a reload. Revoke it in **Addons → Sora Web → Direct playback permissions**. Video plays directly from compatible sources. No Sora relay is operated by MiruShin.

[Setup and test module](sora-web-worker/README.md) · [Инструкция на русском](sora-web-worker/README.ru.md) · [日本語ガイド](sora-web-worker/README.ja.md)

[![Deploy to Cloudflare](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/emp0ry/MiruShin/tree/main/sora-web-worker)

### Native apps

The [GitHub release](https://github.com/emp0ry/MiruShin/releases/latest) contains nine files for five native platforms.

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
`.tar.gz`, extract it and run `./install-url-handler.sh`; run
`./install-url-handler.sh --remove` before deleting that copy. Removal only
clears the handler when it still points to the same portable executable.

Linux also needs an unlocked Secret Service session for secure storage. On a
minimal installation, set up the desktop keyring before launching MiruShin.
The Debian package recommends GNOME Keyring. A desktop that already provides
an unlocked Secret Service can use its existing keyring.

### iOS one-tap install

MiruShin works with **AltStore**, **SideStore**, **Feather**, and **LiveContainer**, so you can install the `.ipa` and get future updates automatically. Tap a button **on your iPhone or iPad** (with the installer app already set up):

<p align="center">
  <a href="https://intradeus.github.io/http-protocol-redirector/?r=altstore%3A%2F%2Fsource%3Furl%3Dhttps%3A%2F%2Fmirushin.emp0ry.com%2Fsource.json">
    <img alt="Add to AltStore" src="https://shieldcn.dev/badge/AltStore-Add_Source-7E3FF2.svg?size=sm&amp;split=true&amp;labelColor=1f2937">
  </a>
  <a href="https://intradeus.github.io/http-protocol-redirector/?r=sidestore%3A%2F%2Fsource%3Furl%3Dhttps%3A%2F%2Fmirushin.emp0ry.com%2Fsource.json">
    <img alt="Add to SideStore" src="https://shieldcn.dev/badge/SideStore-Add_Source-2D7CF0.svg?size=sm&amp;split=true&amp;labelColor=1f2937">
  </a>
  <a href="https://intradeus.github.io/http-protocol-redirector/?r=feather%3A%2F%2Fsource%2Fhttps%3A%2F%2Fmirushin.emp0ry.com%2Fsource.json">
    <img alt="Add to Feather" src="https://shieldcn.dev/badge/Feather-Add_Source-15B8A6.svg?size=sm&amp;split=true&amp;labelColor=1f2937">
  </a>
  <a href="https://intradeus.github.io/http-protocol-redirector/?r=livecontainer%3A%2F%2Fsource%3Furl%3Dhttps%3A%2F%2Fmirushin.emp0ry.com%2Fsource.json">
    <img alt="Add to LiveContainer" src="https://shieldcn.dev/badge/LiveContainer-Add_Source-FF6A00.svg?size=sm&amp;split=true&amp;labelColor=1f2937">
  </a>
</p>

Prefer to add it manually? Paste this URL into your installer's **Sources → Add** screen:

```text
https://mirushin.emp0ry.com/source.json
```

## Getting Started

Install and open the app to browse the available metadata catalogs. If your build lacks a public TMDB credential, enter your TMDB Read Access Token under Settings → API Connections to use TMDB.

Optional connections and features

- **Sign in to AniList, MyAnimeList, or Shikimori** to sync library status and progress. AniList also unlocks profile pages, social surfaces, exports, and the AniList catalog.
- **Choose Library sync source** in Settings → Library Log. AniList is the default; only the selected catalog imports tracking changes. Local edits are sent to all connected catalogs, and an outage never silently changes the source. With full-library Drive sync off, changes from that catalog apply automatically; a newer pending local edit is preserved. Pull down in Library or use its refresh button to fetch the current list.
- **Add modules to watch** by opening the **Addons** page and pasting a trusted module manifest URL, then install and enable it.
- **Watch with friends** from Settings or the player. The host creates a short-lived room code/QR, guests join on their own device, and playback events sync after pairing.
- **Connect Google Drive Sync** to sync playback, source choices and portable settings. Starting with 3.2.0, new Drive preference and account uploads omit private credentials. They can include the selected profile ID, appearance, language, filters, reading direction and portable player settings. Eligible public root addon links can transfer without offline code. Sign in separately and configure private sources on each device. Each local sync journal stays linked to one Google account.
- **Sync full library** in Settings → Google Drive Sync is off by default, including after an update. This switch applies only to this device and is never synced through Drive. Enable it to restore or sync the complete Local Library. Existing backups and pending full-library changes are retained while it is off. Old cloud-only watch positions require temporarily enabling this switch; updated devices publish their existing local positions into the compact format automatically. A new device with no local library uses the selected catalog when it becomes available.
- Versions through 3.1.1 can back up tracker sessions, custom client secrets, provider credentials, relay preferences and offline addon files. Existing Drive records can still contain these values. Treat those files as sensitive. Revoke exposed credentials with their issuer. Disconnecting leaves these backups in place. The private 3.2.0 reader ignores stored tracker credentials and cookies on import. It also filters legacy Drive segments before applying them. The portable download inventory includes only catalog references and episode or chapter numbers. Download the media again on the receiving device.
- **Disconnect** signs Drive Sync out only on this device and leaves the private backup intact. **Delete account** removes MiruShin's private Drive records and then disconnects the device; it never deletes the user's Google account or local library.

> [!TIP]
> Switch between TMDB and AniList anytime by tapping the top-left logo (or via **More** in compact mode).

## Support the Project

Love MiruShin? Fuel its development with a coffee! ☕

<a href="https://www.buymeacoffee.com/emp0ry" target="_blank">
  <img src="https://shieldcn.dev/badge/Buy_Me_A_Coffee-FFDD00.svg?size=sm&amp;logo=buymeacoffee&amp;logoColor=111827" alt="Buy Me A Coffee" />
</a>

## Disclaimer

> [!IMPORTANT]
> **MiruShin is a media player and interface layer. It does not host, upload, or redistribute media files. Offline files are saved locally only when the user chooses to download from their own configured sources.**

- MiruShin ships no media files, source links, addon manifests, or private API credentials. Metadata comes from external catalog services. Users supply their own addons and media sources. Builds can include provider-approved public client configuration.
- Episode and movie playback depends solely on content, services, and modules that the **user** chooses to add. The developer (`emp0ry`) neither provides nor endorses any such source.
- Trailer and theme previews use third-party services. **Anime Themes** lists openings and endings from [AnimeThemes](https://animethemes.moe/). Play requests a clip from their server. The adjacent link opens its original page. See their [terms](https://animethemes.moe/about/terms-of-service) and [project guidelines](https://animethemes.moe/about/faq) before using the integration in another distribution.
- Addons are third-party code, created and maintained by their own authors. They may make network requests. **Only install modules from creators you trust.** Their content and behavior are the responsibility of their creators, not of MiruShin or `emp0ry`.
- By using MiruShin you accept sole responsibility for the content you access and for complying with all applicable local, national, and international laws, including copyright, licensing terms, and other intellectual property rights. You must ensure you hold the legal right to access or use any content.
- The software is provided **"as is"** and **"as available"**, without warranties of any kind. To the maximum extent permitted by law, the developer accepts no liability for user actions, user-provided content, or third-party services or modules.
- This product uses the TMDB API but is not endorsed or certified by TMDB.
- Media Details gallery backgrounds are provided by [Fanart.tv](https://fanart.tv/). Maintainers can supply the registered project key through `FANART_TV_PUBLIC_API_KEY`. Users can optionally add their Fanart.tv personal key in API Connections for earlier access to newly added artwork.

For the full terms, see the [Legal Notice](LEGAL.md).

## Legal

MiruShin
Copyright (C) 2026 emp0ry

This program is free software: you can redistribute it and/or modify it
under the terms of the GNU General Public License as published by the Free
Software Foundation, version 3.

This program is distributed in the hope that it will be useful, but WITHOUT
ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS
FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

- [License](LICENSE)
- [Privacy Policy](PRIVACY_POLICY.md)
- [Legal Notice](LEGAL.md)

## For Developers

<details>
<summary>Build from source & project details</summary>

### Requirements

- Flutter (stable channel; Android CI pins 3.47.9 for the current Gradle/AGP toolchain)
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

- Mobile client ID: `40342`, redirect `app://mirushin/auth`
- Desktop client ID: `40343`, redirect `http://localhost:28372/`

On mobile the OAuth flow uses an embedded WebView callback; on desktop MiruShin listens for a localhost callback.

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

## AniList and episode alerts

In **Profile → AniList Settings → Notifications**, choose events for this device. Episode reminders are separate. Without a receiver, Android, iOS and macOS check on return and every five minutes during use. For background delivery use **Notifications → Web Push** and allow notifications in the browser. On iPhone and iPad, add the receiver to your Home Screen and open it there. [Background Web Push](airing-push/README.md) for other events requires a personal Worker with its own AniList secret. Inbox filters only affect the list on screen.

Web Push is optional and requires [your own Cloudflare Worker](airing-push/README.md). Open **Profile → AniList Settings → Web Push → Set up a new Worker → Deploy to Cloudflare**. Paste the copied key into **PAIRING_KEY** in Cloudflare. Paste the deployed Worker address into MiruShin and choose **Test and connect**.

To transfer the connection, choose **Settings → Connections → MiruShin ID → Encrypted connections → Web Push**. Save an encrypted copy or enable automatic sync. On another browser, sign in, enter your recovery key and restore Web Push. Only the Worker address and pairing key transfer. Check the address before confirming. Enable episode alerts separately in each browser.

After signing in to AniList, open **Profile → AniList Settings**. Enable **Airing Anime Notifications**, then **Push alerts on this device** and allow notifications. On iOS or iPadOS 16.4 or later, add MiruShin to the Home Screen and launch it there. The browser schedules the next episode for up to 64 titles. Reopen MiruShin regularly to refresh the schedule.

On Windows, Android and Linux, you can enable alerts in a browser that supports Web Push or in the installed web app. A single episode alert can include a poster alongside the MiruShin icon. Summaries keep the icon alone. Your browser and operating system decide which images are visible.

## Experimental MiruShin ID

Enable **Sync search and library** to carry over search languages, tab filters and sorting, AniList title language, default library page, airing preferences and automatic progress tracking. Searches and browser permissions stay on this device.

Web remembers your MiruShin ID in this browser when site storage is available. On a shared device, choose **Settings → Connections → MiruShin ID → Manage account → Sign out** before leaving. Private windows and clearing site data can remove the saved sign-in.

MiruShin ID is an optional account for a small set of portable preferences. Guest mode, tracker connections and Google Drive sync remain available. The hosted preview uses Supabase Auth, Cloudflare Turnstile and Resend for account emails. Open **Settings → Connections → MiruShin ID → Sign in**. Choose **Create account** to register by email or **Continue with Google** on supported builds. New accounts are subject to server availability and signup limits. Google sign-in uses a separate permission request from Drive. Compatible servers can synchronize up to 100 current watching and reading positions. You can also save individual public addon references for review on another device. Contact [support@emp0ry.com](mailto:support@emp0ry.com) for help or follow the [account deletion instructions](https://mirushin.emp0ry.com/account-deletion.html).

[Preview terms](TERMS_OF_SERVICE.md) · [Privacy](PRIVACY_POLICY.md) · [Content policy](CONTENT_POLICY.md) · [Security reporting](SECURITY.md) · [Third-party notices](THIRD_PARTY_NOTICES.md)

## Distribution profiles

MiruShin is a media client with optional tracker accounts and user-installed data sources. Structured Stremio-compatible and MiruShin Extended addons use fixed app capabilities. Legacy Sora executes downloaded scripts with consent in supported independent builds. Official Web uses a separate QuickJS sandbox and a personal Worker. Marketplace build profiles are experimental and preserve standard playback, metadata and local library functions. See the channel-specific feature and review matrix. [Distribution readiness](docs/distribution-readiness.md)

## Website

The [product website](https://mirushin.emp0ry.com/) is also available at [emp0ry.com/MiruShin/](https://emp0ry.com/MiruShin/). Website sources and publication are maintained in the private emp0ry.com project. Native releases refresh the website downloads and iOS feed. The Web build is published independently under `/app/`.
