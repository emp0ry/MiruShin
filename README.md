<p align="center">
  <img src="assets/icons/logo.png" alt="MiruShin logo" width="180">
</p>

<h1 align="center">MiruShin</h1>
<p align="center"><strong>A New Way to Watch.</strong></p>

<p align="center"><strong>English</strong> · <a href="docs/translations/README.ru.md">Русский</a> · <a href="docs/translations/README.ja.md">日本語</a> · <a href="docs/README.md">Documentation</a></p>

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
  <a href="https://github.com/emp0ry/MiruShin/actions/workflows/release-all.yml?query=branch%3Amain">
    <img alt="CI status" src="https://shieldcn.dev/github/ci/emp0ry/MiruShin.svg?workflow=release-all.yml&amp;branch=main&amp;size=xs&amp;color=1f2937">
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

## What you can do

| | |
| --- | --- |
| 🔥 **Discover** | Trending, popular and filtered titles from AniList and TMDB. |
| 📚 **Library** | Keep your list and progress in one place. Sync with AniList, MyAnimeList and Shikimori, or start without an account. |
| ▶️ **Watch and read** | Play video and read manga from the addons you install. Pick quality, audio and subtitles. |
| ⏭️ **Skip** | Jump over openings and endings with AniSkip. |
| 👥 **Watch together** | Invite friends with a code or QR and stay in sync. |
| 📥 **Offline** | Download episodes in the apps and watch them later. |
| 🔔 **Episode alerts** | Get a reminder when a new episode airs. |
| 🎨 **Make it yours** | English, Russian and Japanese, themes and accent colors, layouts for phone, desktop and Android TV. |

## Download

**In the browser:** [open MiruShin Web](https://mirushin.emp0ry.com/app/).

**As an app:** choose a file from the [latest release](https://github.com/emp0ry/MiruShin/releases/latest).

| Platform | What to download |
| --- | --- |
| **Android / Android TV** | Choose [one APK](https://mirushin.emp0ry.com/#downloads) for your device below. |
| **iOS** | Unsigned `.ipa` for signing with a compatible installer, or add the source below |
| **Windows** | `.exe` installer, `.msi` installer, or portable `.zip` |
| **macOS** | `.dmg` |
| **Linux** | `AppImage`, `.tar.gz`, or `.deb` |

> [!NOTE]
> The independent Windows packages are unsigned. The macOS app has an ad hoc signature. Download only from this repository and check the SHA-256 digest on the release page before installing. Investigate any security warnings before continuing.

### Android and Android TV

Download one APK for the Android system on your device.

| File ending | Choose this for |
| --- | --- |
| `-arm64-v8a.apk` | Most recent Android phones and tablets, and TVs running 64-bit ARM Android |
| `-armeabi-v7a.apk` | Phones and TV boxes running 32-bit ARM Android, even on some 64-bit processors |
| `-x86_64.apk` | Intel or AMD devices and emulators running x86-64 Android |

If you're unsure, run `adb shell getprop ro.product.cpu.abilist` and pick the first supported entry in that list. Older releases have one universal APK. To switch from it, install the matching newer APK over the existing GitHub build. Keep the app installed to preserve your data.

At launch, MiruShin checks for updates and automatically downloads the matching APK over any connection, including mobile data. You can cancel the download or check manually in **Settings → App information → App updates**. Tap **Install** when the download is ready. Android may ask you to allow installs from MiruShin the first time. Confirm each update in the Android installer.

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

## Getting started

1. **Open MiruShin** and choose your language and catalog. You can browse as a guest.
2. **Bring your list.** Sign in to AniList, MyAnimeList or Shikimori, or import a file in **Settings → Data and storage**.
3. **Add a source.** MiruShin comes without video or manga. Open **Addons → Add** and paste the manifest address from an author you trust. Stremio addons work too.

Tap the logo at the top left, or **More** on a phone, to switch between AniList and TMDB.

### Home screen widgets

Add MiruShin from the widget gallery on your phone, then open the app once to populate the widgets. On iOS, pick a small, medium or large size for each widget. On Android, drag the resize handles on launchers that support them. In **Settings → Preferences → Home screen widgets**, choose the theme, visibility and available filters for each widget type. Copies of the same type share these options.

On **macOS 14 or later**, move MiruShin to Applications and open it once. Right-click the desktop, choose **Edit Widgets** and search for MiruShin. Pick a small, medium or large widget for the desktop or Notification Center. In **Settings → Preferences → Desktop widgets**, you can change the background, filter content and hide personal data. macOS controls the final transparency and refresh timing.

The GitHub DMG includes all 20 widgets in one ad-hoc signed extension. Registration can vary across Macs. If a widget appears but stays empty, return to MiruShin and press **Refresh**. If the app still can’t detect that widget, turn on **Always update this widget** in its settings. Turn it off when you remove the widget. The app writes selected content and thumbnails to a local file that the extension can read. It does not share your account credentials. Widgets show the most recent snapshot while MiruShin is closed.

Pick a solid background from the palette or enter a hex colour. Android also supports a transparent background per widget type. On iOS 26 and later, select **Clear** in the Home Screen customisation menu to use the system-wide transparent appearance. iOS decides when to hide the widget background.

**Profile → History** groups watching and reading by day. The combined activity calendar includes daily totals from your AniList profile by default. Separate anime and manga calendars use local activity because AniList supplies a single daily total. Upcoming episodes and the countdown can show your library, titles you’re watching, or all upcoming AniList airings.

When installing through SideStore, keep the single **MiruShinWidgets** extension and register its own App ID. All 20 widgets share that extension. If data is missing, check that the app and extension have the same App Group after signing.

### Need more?

- [Import and export](docs/guide.md#import-and-export)
- [Library sync](docs/guide.md#library-sync)
- [Notifications](docs/guide.md#notifications)
- [MiruShin ID](docs/guide.md#mirushin-id)
- [Legacy JS modules in the browser](legacy-web-worker/README.md)
- [Full user guide](docs/guide.md) · [All documentation](docs/README.md)

## Support the Project

Love MiruShin? Fuel its development with a coffee! ☕

<a href="https://www.buymeacoffee.com/emp0ry" target="_blank">
  <img src="https://shieldcn.dev/badge/Buy_Me_A_Coffee-FFDD00.svg?size=sm&amp;logo=buymeacoffee&amp;logoColor=111827" alt="Buy Me A Coffee" />
</a>

## Disclaimer

> [!IMPORTANT]
> **MiruShin is a media player and interface. It does not host, upload or redistribute media, and it ships without sources or addons.**

- You choose the addons and sources. Install only those you trust, and make sure you have the right to access the content.
- Addons are made by independent authors, who are responsible for their content and behavior.
- The software is provided "as is", without warranties of any kind.
- This product uses the TMDB API but is not endorsed or certified by TMDB.

Read the full [Legal Notice](LEGAL.md), [Privacy Policy](PRIVACY_POLICY.md) and [Content Policy](CONTENT_POLICY.md).

## Visitors

<p align="center">
  <img alt="Visitors" src="https://count.getloli.com/get/@mirushin?theme=moebooru">
</p>

## For developers

- [Build from source and project layout](docs/development.md)
- [Create an addon](docs/addon-engine/README.md)
- [Report a security problem](SECURITY.md)

## License

Copyright (C) 2026 emp0ry. MiruShin is free software under the [GNU General Public License, version 3](LICENSE). It comes without any warranty.

## Credits

- [TMDB](https://www.themoviedb.org/) for metadata and imagery
- [AniList](https://anilist.co/) for profile, tracking, and social data
- [MyAnimeList](https://myanimelist.net/) for tracker sync and export workflows
- [Shikimori](https://shikimori.io/) for tracker sync and Russian-title enrichment flows
- [AniSkip](https://aniskip.com/) for OP/ED marker support
- [Fanart.tv](https://fanart.tv/) for gallery backgrounds
- [AnimeThemes](https://animethemes.moe/) for openings and endings
