# Universal Addon Engine integration and verification

**English** · [Русский](phase-3.ru.md) · [日本語](phase-3.ja.md) · [Documentation](../README.md)

## Library and tracker identity

Watch queries installed addons with IDs already verified for the library title.
The existing AniZip service supplies optional anime ID crosswalks. TMDB
supplies IMDb IDs for identified TMDB titles. Shikimori can supply an anime
ID through the existing franchise lookup when a single entry explicitly
matches the verified MAL ID. Provider conflicts suppress the disputed alias.
This build bundles no mapping data sets. [AniZip](https://ani.zip/) ·
[TMDB API](https://developer.themoviedb.org/docs/getting-started) ·
[Shikimori API](https://shikimori.one/api/doc)

Anime aliases identify a particular entry and its own episode order. Use an
entry-specific Kitsu, AniList, MAL, or Shikimori ID for split cours or standalone
OVAs. For TV, the client uses the library's explicit season and episode numbers,
including season zero. Anime movies can use a verified movie IMDb or TMDB ID.
Unresolved absolute/seasonal crosswalks stay unavailable automatically. In the
Watch source picker, **Open addon catalog or enter a video ID** opens that
addon's catalog and ID tools independently of the library title and its trackers.

The online reader saves a device-local checkpoint that Board can reopen. A
MiruShin Extended chapter may declare `trackerChapter` as a positive integer
only when it is the canonical tracker chapter for the title. On the last page,
MiruShin exposes **Mark chapter read** when the addon title matches the library
by verified provider ID and the declared number occurs once. This action
advances an active local tracker entry by exactly one chapter and uses the
existing tracker delivery queue and account preferences. Offline reading
retains its own page checkpoint. Automatic reader tracker updates and whole
title completion require additional evidence about the edition and chapter order.

## Downloads and browser media

- On native platforms, select a source in the player, then open **Settings →
  Download this source**. Direct MP4, supported finished HLS and companion
  MP4 torrents use the normal Downloads queue. Only the guarded loopback
  session contacts the source. Downloads retain an opaque source selection and
  protocol IDs. A changed or expired media URL may require selecting a current
  source again. Temporary signed URLs and companion credentials stay out of
  the registry.
- MP4 byte resumption requires a strong upstream ETag. The guarded session
  binds its outgoing validator to the final resource. HLS and manga restart
  the transfer when the implementation cannot verify the earlier bytes as
  part of the current snapshot. A chapter opens offline after all pages and
  its index are written. The existing queue provides progress, pause, retry,
  and deletion. A simple embedded-only stream has no durable download entry
  point. Native downloads support optional bounded WebVTT and SubRip tracks.
- `downloadAllowed: false` in Extended `stream-details` or on an Extended
  chapter hides the action and rejects a queued retry. A standard stream
  may also set `downloadAllowed: false` in `behaviorHints` as a MiruShin
  hint. Only offer content you have permission to distribute and store.
- Web playback accepts redirect-free, self-contained `.mp4` files up to
  64 MiB that the browser can decode. The app fetches bytes directly with
  CORS and without credential forwarding, validates the container and local
  track data references, then plays a Blob URL. Use HTTPS or an explicitly
  authorized HTTP localhost origin. A browser may still require its own
  permission to reach local hosts. Web video with required custom request
  headers, Web HLS, browser downloads, torrent playback on Web, and DRM are
  unavailable. Return a permitted direct MP4 when browser playback is needed.

## Reproduce verification

1. From the repository, install the locked Flutter dependencies and generate
   settings as in `.github/workflows/verify.yml`. Run `flutter analyze` and
   `flutter test --concurrency=4`. The native addon tests need loopback
   sockets. Run `python3 -m unittest -v test_mock_addon` from `examples/` with
   `jsonschema` installed for schema validation.
2. Generate the test MP4 and run the example server using the commands in the
   [example README](examples/README.md). Install the `/video/manifest.json`,
   `/manga/manifest.json`, and `/timing/manifest.json` fixtures with local
   authorization. In Watch and Browse verify video, subtitles, and source
   timing. Queue the MP4 and the manga chapter. Close the fixture server
   after completion and use Downloads to reopen both. Pause an in-flight
   request, retry, and delete it from Downloads. For a resumable video,
   configure the test server to serve strong ETags and byte ranges.
3. Serve the Web build over localhost and run the fixtures on a separate
   port with CORS. Review and install the video addon, play the synthetic clip,
   and verify that a redirected MP4 fails. Repeat in Firefox, Chromium and
   Safari where available. MPEG-4 container support does not guarantee support
   for its audio or video codecs.
4. Run `flutter build windows --dart-define=MIRUSHIN_DISTRIBUTION=desktop`
   or the corresponding Linux command on its host OS
   using `.github/workflows/build-windows.yml` or `build-linux.yml`. On Windows
   specifically run `flutter test test/sora_js_runtime_test.dart --plain-name
   'Windows replays Cloudflare clearance on the effective redirected host'`.
   Use an isolated legacy fixture profile with existing source preferences,
   progress, and downloads. Enable and disable Legacy and verify the stored
   data remains recoverable.
5. Use `build-android.yml` for the APK. Verify on a phone and a TV device,
   including D-pad focus in the install dialog, source picker, downloads,
   subtitles and reader. Use a fixture origin reachable from the emulator or
   device and enable local permission only for that origin.
6. Use [`package-ios-ipa.sh`](../../package-ios-ipa.sh) and `build-ios.yml` for
   an unsigned IPA. Use the simulator signing steps in the
   [Phase 2 guide](phase-2.md). A device test requires a signing route that the
   maintainer controls. Verify Sideloadly or standard sideloading, AltStore or
   SideStore, TrollStore, Jailbreak and LiveContainer independently on their
   supported devices. Stage `apple-app-store` with
   `tool/stage_store_addon_build.py --profile apple-app-store` and pass
   `--dart-define=MIRUSHIN_DISTRIBUTION=apple-app-store` when building the copy.

## Security boundary

Use the network addon transport for JSON, subtitles, and raster pages. Native
download and playback share the per-request destination policy, DNS pinning,
HLS rewrite and key decryption. The downstream downloader is restricted to
the gateway's exact loopback origin and bypasses system proxies. Web applies
browser DNS and local-network policy and fetches directly from the addon.
Legacy Sora remains separately consented in Full builds and still runs an
in-process compatibility JavaScript runtime. Keep third-party Legacy code
disabled unless you trust its author.
