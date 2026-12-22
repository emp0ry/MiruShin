# MiruShin user guide

**English** · [Русский](guide.ru.md) · [日本語](guide.ja.md) · [Documentation](README.md)

## Import and export

Open **Settings → Data and storage → Import list from file**. Choose a MyAnimeList XML (.xml or .xml.gz) or Shikimori JSON (.json) file. MiruShin checks title IDs with AniList and, for Shikimori files, with Shikimori. No tracker login is required. Review the matches and confirm. Existing progress stays unchanged. Titles without a match are skipped.

To export, open **Settings → Data and storage → Export**. The list is saved as MyAnimeList XML or Shikimori JSON and works offline.

Offline exports include canonical local edits even before tracker delivery.
Entries without a verified target ID, ambiguous bindings and deleted entries are
excluded; skipped entries are reported. MAL XML preserves fuzzy start/finish dates
and manga volume progress. Shikimori JSON uses the actual Shikimori ID, never an
assumed MAL ID, and only fields supported by its importer (which has no date fields).

## Library sync and Google Drive

- **Choose Library sync source** in Settings → Data and storage. AniList is the default; only the selected catalog imports tracking changes. Local edits are sent to all connected catalogs, and an outage never silently changes the source. With full-library Drive sync off, changes from that catalog apply automatically; a newer pending local edit is preserved. Pull down in Library or use its refresh button to fetch the current list.
- 🔐 **Per-account workspaces** so switching AniList accounts also switches that account's Local Library and MAL/Shikimori connections.
- **Connect Google Drive Sync** to sync playback, source choices and portable settings. Starting with 3.2.0, new Drive preference and account uploads omit private credentials. They can include the selected profile ID, appearance, language, filters, reading direction and portable player settings. Eligible public root addon links can transfer without offline code. Sign in separately and configure private sources on each device. Each local sync journal stays linked to one Google account.
- **Sync full library** in Settings → Connections → Google Drive Sync is off by default, including after an update. This switch applies only to this device and is never synced through Drive. Enable it to restore or sync the complete Local Library. Existing backups and pending full-library changes are retained while it is off. Old cloud-only watch positions require temporarily enabling this switch; updated devices publish their existing local positions into the compact format automatically. A new device with no local library uses the selected catalog when it becomes available.
- Versions through 3.1.1 can back up tracker sessions, custom client secrets, provider credentials, relay preferences and offline addon files. Existing Drive records can still contain these values. Treat those files as sensitive. Revoke exposed credentials with their issuer. Disconnecting leaves these backups in place. The private 3.2.0 reader ignores stored tracker credentials and cookies on import. It also filters legacy Drive segments before applying them. The portable download inventory includes only catalog references and episode or chapter numbers. Download the media again on the receiving device.
- **Disconnect** signs Drive Sync out only on this device and leaves the private backup intact. **Delete account** removes MiruShin's private Drive records and then disconnects the device; it never deletes the user's Google account or local library.

## Notifications

In **Profile → AniList Settings → Notifications**, choose events for this device. Episode reminders are separate. Without a receiver, Android, iOS and macOS check on return and every five minutes during use. For background delivery use **Notifications → Web Push** and allow notifications in the browser. On iPhone and iPad, add the receiver to your Home Screen and open it there. [Background Web Push](../airing-push/README.md) for other events requires a personal Worker with its own AniList secret. Inbox filters only affect the list on screen.

Web Push is optional and requires [your own Cloudflare Worker](../airing-push/README.md). Open **Profile → AniList Settings → Web Push → Set up a new Worker → Deploy to Cloudflare**. Paste the copied key into **PAIRING_KEY** in Cloudflare. Paste the deployed Worker address into MiruShin and choose **Test and connect**.

To transfer the connection, choose **Settings → Connections → MiruShin ID → Encrypted connections → Web Push**. Save an encrypted copy or enable automatic sync. On another browser, sign in, enter your recovery key and restore Web Push. Only the Worker address and pairing key transfer. Check the address before confirming. Enable episode alerts separately in each browser.

After signing in to AniList, open **Profile → AniList Settings**. Enable **Airing Anime Notifications**, then **Push alerts on this device** and allow notifications. On iOS or iPadOS 16.4 or later, add MiruShin to the Home Screen and launch it there. The browser schedules the next episode for up to 64 titles. Reopen MiruShin regularly to refresh the schedule.

On Windows, Android and Linux, you can enable alerts in a browser that supports Web Push or in the installed web app. A single episode alert can include a poster alongside the MiruShin icon. Summaries keep the icon alone. Your browser and operating system decide which images are visible.

## MiruShin ID

MiruShin ID is an optional account for a small set of portable preferences. Guest mode, tracker connections and Google Drive sync remain available. The hosted preview uses Supabase Auth, Cloudflare Turnstile and Resend for account emails. Open **Settings → Connections → MiruShin ID → Sign in**. Choose **Create account** to register by email or **Continue with Google** on supported builds. New accounts are subject to server availability and signup limits. Google sign-in uses a separate permission request from Drive. Compatible servers can synchronize up to 100 current watching and reading positions. You can also save individual public addon references for review on another device. Contact [support@emp0ry.com](mailto:support@emp0ry.com) for help or follow the [account deletion instructions](https://mirushin.emp0ry.com/account-deletion.html).

Enable **Sync search and library** to carry over search languages, tab filters and sorting, AniList title language, default library page, airing preferences and automatic progress tracking. Searches and browser permissions stay on this device.

Web remembers your MiruShin ID in this browser when site storage is available. On a shared device, choose **Settings → Connections → MiruShin ID → Manage account → Sign out** before leaving. Private windows and clearing site data can remove the saved sign-in.

[Preview terms](../TERMS_OF_SERVICE.md) · [Privacy](../PRIVACY_POLICY.md) · [Content policy](../CONTENT_POLICY.md) · [Security reporting](../SECURITY.md) · [Third-party notices](../THIRD_PARTY_NOTICES.md)

## Playback diagnostics

If playback briefly pauses, enable **Player Settings → Playback diagnostics**.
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

## Catalogs and MiruShin Web

Install and open the app to browse the available metadata catalogs. If your build lacks a public TMDB credential, enter your TMDB Read Access Token under Settings → Connections → API Connections to use TMDB.

[Open MiruShin Web](https://mirushin.emp0ry.com/app/) to browse in your browser. The Web client is deployed separately. Browser addon playback requires a self-contained MP4 served with CORS, without custom headers, up to 64 MiB in 45 seconds. For offline playback or the bundled desktop BitTorrent engine, use a compatible native package.

## Players

- 📱 **iPhone web player**. Tap Fullscreen to open the current video in the iOS player. Picture in Picture is available when the browser and video support it. Return to the page for MiruShin controls and overlay subtitles.
- 🖥️ **Full-display fullscreen on macOS**, including the space beside the camera housing, with an optional switch in Player settings. [Behavior and validation](macos-fullscreen.md).
- 🖼️ **Picture-in-Picture** and native player handoff where the platform supports it.
- 🔐 **Host-controlled watch-party permissions** for guest play/pause, seek, and speed changes.
- 🎮 **Discord Rich Presence** on supported desktops.

## Linux

On Linux, the `.deb` desktop entry registers `mirushin://` links. AppImage
desktop integration uses the same scheme declaration. For the portable
`.tar.gz`, extract it and run `./install-url-handler.sh`; run
`./install-url-handler.sh --remove` before deleting that copy. Removal only
clears the handler when it still points to the same portable executable.

Linux also needs an unlocked Secret Service session for secure storage. On a
minimal installation, set up the desktop keyring before launching MiruShin.
The Debian package recommends GNOME Keyring. A desktop that already provides
an unlocked Secret Service can use its existing keyring.
