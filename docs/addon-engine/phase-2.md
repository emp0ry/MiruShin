# Universal Addon Engine Phase 2

**English** · [Русский](phase-2.ru.md) · [日本語](phase-2.ja.md) · [Documentation](../README.md)

The [Phase 3 guide](phase-3.md) describes the current download and Web playback behavior.

## Build and integration

- The regular Watch page offers **Browse network sources** for a movie or a
  selected episode. It uses verified IDs already stored with the library item
  and compatible IDs from the app's TMDB and AniZip clients. Playback keeps
  the canonical library ID, progress, and tracker linkage. Source priority
  follows the installed registry.
- Board and Discovery surface eligible catalogs. Discovery search uses catalogs
  advertising `search`. Manga detail opens addon catalogs with a unique exact
  provider-ID match. A chapter reader saves the last page for the installed
  addon and title on the device. Board-wide reading history, synchronizing
  reader progress to trackers, and offline addon downloads remain open.
- For TV, IMDb and TMDB season/episode coordinates use the library numbering,
  including season zero when the metadata lists specials. Anime uses an
  entry-scoped AniList, MAL, Shikimori, or Kitsu ID and local episode ordinal.
  Film aliases use the title ID. Missing or conflicting crosswalks remain
  unresolved. IMDb absolute numbering, explicit episode crosswalks for anime
  split cours and OVAs, automatic Shikimori discovery, and arbitrary source
  namespaces need additional verified provider data.
- Phase 1's MiruShin Extended v1 resource paths, capability versions, and
  JSON schema remain valid. Extended `stream-details` can provide release
  timing by exact stream URL. An independent timing addon must return the
  requested video ID, release ID, and matching measured duration. Manual
  corrections apply only to the selected source. Legacy playback retains
  the existing AniSkip/Anira fallback. A duration match alone is insufficient
  evidence for applying AniSkip timestamps to an unidentified addon release.
  See the [v1 contract](protocol-v1.md) and [Legacy JS guide](legacy-js-migration.md).

## Media and network contract

| Capability | Current support |
| --- | --- |
| Native video | Progressive ISO BMFF/MP4 and inspected HLS with MPEG-TS or fMP4 segments, including nested playlists and identity AES-128 keys. Restricted formats include DASH, DRM, HLS variable substitution, LL-HLS parts, content steering, and encrypted byte-range segments. |
| Stremio source options | HTTP(S) streams, manifest/embedded streams, subtitles, common source labels and the existing playback source picker. `ytId` and `externalUrl` are explicit external handoffs. Usenet, web-seeded archives, IPFS, and platform-specific behavior hints need their own implementation. |
| Media headers | `Accept`, `Accept-Language`, `User-Agent`, `Origin`, and `Referer` on the original media origin. Cookie and authorization headers are excluded and all addon-provided headers are dropped at a different origin. Leave signed URL parameters at the origin that issues them. |
| Browser HTTP | Secure page context, browser Fetch CORS, no ambient credentials or referrer, redirect-free responses, bounded bodies and cancellation. The browser controls DNS and local-network prompts. HTTPS public endpoints are supported in principle, and cleartext HTTP is limited to explicitly authorized loopback. Media playback stays gated in the browser. |
| Torrents | Optional native companion for BitTorrent v1 hex/base32 BTIH, magnet links and `infoHash`, zero-based `fileIdx`, or the largest MP4. Use the example below. WebTorrent and its dependencies stay outside the Flutter application. |

The native playback controller gives its backend only a random scoped
`127.0.0.1` URL. The session validates and pins the connection address for
each upstream request, checks redirect destinations without downgrading TLS,
rewrites HLS references, and reads and decrypts AES-128 segments before the
backend gets the independently checked media bytes. The addon API, subtitles,
and manga image transport checks its own destinations and restricts redirects
to the original origin. Local permission grants access to one explicit
origin. Link-local service ranges and other reserved destinations are blocked
by the native DNS policy. Playback replaces and closes the session with the
owning engine. Protected native AVPlayer handoff and seek-thumbnail fetching
are disabled. Decode still uses the existing native libraries. This design
is an application-level network boundary, with codec and platform validation
still required before release.

Publish browser endpoints with `Access-Control-Allow-Origin` for the MiruShin
origin or `*` on public endpoints. Serve manifest, API, subtitle and image
responses directly. Browser local-network and certificate requirements can
vary by deployment. Use a configured HTTPS endpoint with an appropriate
certificate for a LAN hostname. The browser connects directly to each addon.

## Local torrent companion

On a native machine with Node 22 or newer, install the companion separately.
Supply a comma-separated allowlist of trackers that you operate or are
authorized to use. The companion ignores trackers, peers, and web seeds
declared by addon magnets. It binds on IPv4 loopback and disables DHT, local
discovery and automatic NAT traversal. Peer connections use the operator's
tracker. The companion uses temporary piece storage and evicts idle torrents.

```sh
cd tool/addon-torrent-companion
npm ci --omit=optional
MIRUSHIN_TORRENT_TRACKERS=http://127.0.0.1:6969/announce npm start
```

Paste the private URL printed by the companion into **Addons → Local torrent
companion** on the same device. A remote companion is unsupported. The
feature is off until configured. Availability follows the named distribution's
torrent capability and the `MIRUSHIN_TORRENT_COMPANION=false` build override.

## Reproduce platform checks

1. Use the Flutter version in `.github/workflows/verify.yml`. Run its
   generated-settings steps and locked dependency setup, then run
   `flutter analyze --no-pub` and `flutter test --no-pub`. Tests starting a
   loopback server require a runner permitted to bind/connect locally.
2. Generate a 12-second synthetic sample and start the reference addon.

   ```sh
   ffmpeg -f lavfi -i 'color=c=teal:s=640x360:r=24:d=12' \
     -c:v libx264 -g 12 -pix_fmt yuv420p -movflags +faststart /tmp/addon-fixture.mp4
   python3 docs/addon-engine/examples/mock_addon.py --video /tmp/addon-fixture.mp4
   ```

3. Install `http://127.0.0.1:8787/video/manifest.json`,
   `http://127.0.0.1:8787/manga/manifest.json`, and
   `http://127.0.0.1:8787/timing/manifest.json` with local authorization. Open
   the video source and check opening at 1–3 s and independent ending at
   9–11 s. Check auto-skip both enabled and disabled. Read both color pages,
   exit the chapter, and choose **Continue reading**.
4. Run desktop build workflows on their respective hosts. Run the Android
   debug and release workflows with the checked-in Gradle setup and SDK.
   Install the APK on both a phone and an Android TV target. Test D-pad
   focus in URL entry, catalog tabs, sources, subtitles, skip controls,
   and the reader. In an emulator, publish the fixture on an explicitly
   permitted host address reachable from that emulator. Use no staging token
   or build with release signing for that fixture.
5. Use the `build-ios.yml` inputs to verify each existing distribution path
   on a compatible signed test device. The local Xcode 27.2 build used an
   independent `XCODE_XCCONFIG_FILE` with `IPHONEOS_DEPLOYMENT_TARGET=15.0`
   for installed Pods and `CODE_SIGNING_ALLOWED=NO`. The arm64 simulator
   build also used `ARCHS=arm64` and excluded `x86_64` for the simulator SDK.
   To launch that unsigned simulator build, copy `Runner.app` to a temporary
   directory and sign each executable inside `Frameworks/*.framework`
   individually with `codesign --force --sign -`. Use the executable name
   from each bundle's `CFBundleExecutable`. Then sign any top-level `.dylib`
   files and the copied app the same way. Install the copy in a disposable
   simulator. The local test needed individual signatures for bundled media
   libraries such as `Ass.framework`.
6. Serve `flutter build web --dart-define=MIRUSHIN_DISTRIBUTION=official-web`
   output from localhost or HTTPS. Install a
   fixture on a distinct origin with CORS. Verify positive and negative CORS,
   redirects, credential omission, and local network denial without consent.
   Allow the browser to surface its own permission prompt if applicable.
