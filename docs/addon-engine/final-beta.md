# Universal Addon Engine beta checklist

**English** · [Русский](final-beta.ru.md) · [日本語](final-beta.ja.md) · [Documentation](../README.md)

Start with [MiruShin v3.0.10](https://github.com/emp0ry/MiruShin/releases/tag/v3.0.10)
(build 123, commit `9695e23`). Use disposable profiles and authorized test
content. The beta uses the existing Stremio and Extended protocols, profile
formats, secure storage, and production build configuration.

## Upgrade and retained settings

1. In the official release, save two Legacy addons in a known order and
   enable just one. Choose a source, server, audio language and quality. Set
   distinct watch and reading progress, favorite both library entries, and
   download a fixture episode. Choose a custom accent, playback speed, OP/ED
   preferences and a Drive sync setting. Shut down and back up the profile
   consistently before launching the candidate.
2. Use a working copy of the backup. For the protected credential check, use
   an isolated OS user with dedicated accounts and the normal production
   application identity. The review package has a separate bundle ID and its
   own credential scope. Use the existing release workflow to reproduce the
   official ad hoc signing path.
3. Check the Legacy registry, priority, configuration, selected streams and
   settings. Review the warning to authorize Legacy execution, then enable
   and disable it. Check that Library history, favorites, both reading and
   watch progress, and Continue Watching/Reading remain usable. Open a saved
   video with the fixture server stopped and verify playback restoration.
4. Compare retained AniList, MyAnimeList, Shikimori and Drive credentials and
   settings with the v3.0.10 behavior. Existing macOS Login Keychain prompts
   are expected under ad hoc signing. Credential loss or plaintext
   persistence is a failure. Use only test accounts for actual delivery.

## Addon compatibility and reliability

1. Install the [video, manga, and timing fixtures](examples/README.md). Check
   a standard Stremio install URL, a configured addon, an explicitly
   authorized LAN or localhost endpoint, and a remote TLS endpoint. Test
   ordering, enable/disable, formatting of errors, and update after a
   disabled-state change.
2. Browse, search and open metadata. Play MP4, finished HLS, and an indexed
   companion torrent. Change audio, subtitles, source and release. Verify
   manual and automatic OP/ED skip and a separate timing addon. Pause,
   resume, and retry downloads. Open stored video and manga with the source
   unavailable. Use the [Phase 4 fixture steps](phase-4.md) to check rotated
   signed URLs and recovery after app restart.
3. From Watch, check an exact title match, a separate related anime entry,
   an explicit TV special, and conflicting IDs. Use manual video ID lookup
   when the addon uses an unverified absolute or seasonal order. Verify that
   a chosen episode writes to the intended library entry.
4. With dedicated AniList, MAL and Shikimori accounts, test automatic episode
   progress and completion, then repeat with automatic progress disabled.
   For verified manga, select **Mark chapter read** after rendering the final
   page of the next chapter. Disconnect and reconnect the tracker network
   and check that delivery happens once. Compare existing Drive behavior
   using a dedicated Drive account and separate profile.
   In the Web beta, open **Settings → Connections → AniList Accounts** and
   sign in through the browser. After approval, return to MiruShin and refresh
   both Library tabs. Verify that a same-account sign-in after an expired
   session resumes any queued changes. Check Shikimori in **Connections** and
   confirm the expected profile name. Use the separately deployed
   `mirushin-auth` Worker for these browser checks.
5. Compare Light, Dark, OLED, and a custom accent. Tab through Addons, the
   source picker, player and Downloads. Check mobile layouts, Android TV
   focus and localized labels on available targets.

## Platform handoff

Run the existing Flutter verification and artifact-only target build workflows
as described in the [platform guide](phase-3.md). The Windows build workflow
runs the redirected-host Legacy regression with a fake solver. Verify actual
WebView2 behavior separately on Windows. Test the browser
fixture in Firefox, Chromium and Safari with normal browser security
settings. Use an isolated Safari automation session if available.
Use [Apple's WebDriver setup](https://developer.apple.com/documentation/safari-developer-tools/macos-enabling-webdriver)
in the test environment.

Keep the release configuration for iOS device signing. Verify standard
sideloading, AltStore, SideStore, Feather, TrollStore, Jailbreak, and
LiveContainer separately on their supported devices. The simulator build
uses a separate package. Staging for Store remains optional. Full beta
packages retain the existing native torrent and Legacy capabilities.

The [v1 specification](protocol-v1.md), [schemas](schemas/), and [Legacy JS
migration guide and reusable prompt](legacy-js-migration.md) document the API,
reference server and conversion workflow. The beta does not change the wire
protocol or require a hosted MiruShin proxy.
