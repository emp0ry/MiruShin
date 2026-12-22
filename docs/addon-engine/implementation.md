# Universal Addon Engine implementation report

**English** · [Русский](implementation.ru.md) · [日本語](implementation.ja.md) · [Documentation](../README.md)

This report describes the Phase 1 baseline. See the [Phase 2 guide](phase-2.md)
for current behavior and verification.

## Baseline and migration

This work starts from MiruShin 3.0.10 at commit `9695e23` on the local
`experiment/universal-addon-engine` branch. The existing Addons section
managed Legacy JS modules and their configuration through the Legacy JS store. The
player already handled seek restoration, opening and ending buttons,
timeline ticks, and independent auto-skip preferences. Tracker, library,
download, and settings persistence use existing stores.

The HTTP registry has its own schema version and uses the operating system’s
secure storage. Configured manifest paths and queries can contain secrets.
Install and update await a successful save before publishing registry state.
An unreadable record is left available for recovery. The migration retains
Legacy addon files, preferences, and source selections in their current
stores. Upgraders can re-enable Legacy execution after reviewing the warning.
New network addons have independent identity. Transfers of source selections
and viewing progress between a Legacy JS addon and a replacement server need an
explicit identity crosswalk.

## Architecture

| Layer | Implementation |
| --- | --- |
| Transport | Dedicated native HTTP with HTTP(S) origin rules, DNS checks and address pinning for API requests, bounded bodies, a deadline, cancellation, an eight-request limit, and a short in-memory cache |
| Base protocol | Stremio manifest and resource routing, configured prefixes, custom IDs, catalog extras and pagination, metadata, video lists, stream responses, and subtitles |
| Extended protocol | Optional same-origin discovery with a separate major version and capability versions. The same client handles Extended catalog, chapter, page, source detail, and timing responses |
| Management | URL review and installation, configuration links, capabilities, local-network consent, enable and disable, priority, manual manifest refresh, and uninstall |
| Playback | Existing Flutter player, source ordering, installed subtitle discovery, direct media destination preflight, in-player episode selection, and saved playback restoration |
| Reader | Addon catalog, chapters, and one-page-at-a-time raster image loading with left-to-right or right-to-left navigation |
| Legacy | Explicit engine and module authorization, cancellation on disable, and an execution check at the native bridge. Build staging can drop Flutter JS and the vendored Android QuickJS component |
| Identity and policy | Scoped addon IDs, provider ID comparisons, deterministic episode matching where mappings are supplied, conflict rejection, hierarchical addon content checks, and separate Full and Store edition rules |

The Stremio installation parser handles manifest URLs and `stremio://`
links. The same app-level handler accepts a wrapped MiruShin installation
link, and platform scheme declarations cover Android, iOS, and macOS.
The pending make-install request stays in memory until the install UI opens.
The user reviews the manifest before committing the installation.

Skip resolution validates intervals against the measured playback duration.
Corrections attach to the selected source. Independent providers must echo
the exact video and release IDs, along with a compatible duration. The player
uses the existing OP/ED controls and shows other segment types on the
timeline. Embedded chapter extraction is implemented for the direct MDK
backend. The legacy timing fallback reuses AniSkip with duration checks and
uses Anira where existing metadata supplies a compatible runtime hint.

## Security boundaries and remaining work

- The HTTP client owns JSON, reader images, and addon subtitle fetches.
  Independent addon servers receive scoped resource arguments and their own
  configured URL. MiruShin account or tracker tokens are outside this client.
  Native video backends still handle nested playlists, redirects, and the
  subsequent media connections. The destination preflight covers the initial
  address. Full end-to-end network enforcement in every player backend
  remains release-blocking.
- Legacy uses an in-process shared JavaScript runtime with a compatibility
  network bridge. The bridge no longer returns clearance-store cookies to
  addon code. It can still make network requests and a long-running script
  can block the runtime. Process isolation, enforceable network grants, and
  abuse-resistant native runtime quotas are outstanding. The browser
  runtime no longer evaluates Legacy JS code in the app’s JavaScript context.
- The current stream integration recognizes HTTP/HLS/DASH sources and hands
  YouTube and external links to the browser when those are the available
  sources. Torrent, Usenet, archives, and several other Stremio stream types
  are recognized or rejected as unsupported. MiruShin did not have a
  torrent backend in this checkout. Stremio IPFS, legacy v1/v2 transports,
  activity events, and native EPG support remain outside this revision.
- Network addons are browsed from the Addons section, including explicit
  media ID lookup for source-only addons. Global Discovery, recommendations,
  artwork, tracker linking, and the unified Watch source picker still need
  integration. External IDs declared by an addon are unverified and do
  not automatically link MiruShin tracker entries. The matching primitives
  support exact identifiers, explicit episode numbering, and ambiguity
  rejection. Provider-wide crosswalks and alias reconciliation remain open.
- The extension schema covers richer stream and chapter metadata. The current
  UI consumes a subset, including the reading direction, resolution and HDR
  labels, ratings, and release timing. Persistent reader progress, alternate
  audio and dubbing selection, richer artwork and descriptors, and a general
  content-policy integration with the rest of the app remain open.
- The edition staging path removes JavaScript from the dependency graph.
  Store policy in this revision governs addon flows, with unclassified
  content treated as unknown. Untrusted content ratings are operator
  declarations. Full app-wide Store eligibility and iOS distribution
  variants require device and packaging verification.

## Recommended follow-through

1. Enforce the same destination rules throughout the chosen playback backend,
   including playlist, seek-preview, cast, and subtitle handoffs. Verify MP4,
   HLS, playlist redirects, reconnects, and stream switching with local video
   fixtures on native targets.
2. Validate the runtime trust boundaries and package contents on each native
   target. Establish bounded out-of-process execution for remaining Legacy JS
   migration users where supported.
3. Build verified provider crosswalks and connect network addons to Discovery,
   Watch, and Reading progress. Expand compatibility using a corpus of
   authorized Stremio servers before enabling more transport types.

## Verification results

| Check | Observed result |
| --- | --- |
| Dart static analysis | Passed with no issues |
| Full Flutter test suite | 1,129 passed, 8 skipped |
| New addon test files | 10 passed, including URL review, Legacy consent, local network authorization, malformed responses, secure registry reload, and timing changes when switching streams and episodes |
| Official SDK interoperability | A loopback server using the official Stremio Addon SDK 1.6.10 passed manifest, search extras, escaped custom IDs, metadata, stream, and subtitle requests from MiruShin’s shared client |
| Extended conformance | Three Python tests passed, including Draft 2020-12 schema validation. The loopback sample served a 12-second synthetic MP4, manga pages, and release-specific timings |
| Addons appearance | Six reviewed before-and-after renders of the real Flutter widgets. Desktop dark at 1100 × 840, compact light at 390 × 844, and tablet dark with a custom accent at 768 × 940 |
| Store staging | The staged dependency graph resolved without `flutter_js`. Its runtime source and vendored Android QuickJS sources were absent |
| macOS | Debug app built on Xcode 27.2 with a local generated-project deployment override. The isolated app launched. The native UI inspection session expired before a native window capture |
| Web | Release build compiled. The Web addon transport and Legacy runtime are gated |
| iOS | Unsigned build attempted. After local SDK and output-directory workarounds, the Runner link failed on Flutter framework symbols |
| Android and Android TV | Build stopped because the host has no Android SDK. Device and remote-control checks remain open |
| Windows and Linux | Flutter requires a corresponding host for these builds. Runtime verification remains open |

The Flutter checks used the host SQLite library and blank local compile-time
credentials. The screenshot harness used the app’s theme and fonts with test
preferences. The patch was checked against the baseline with
`git apply --check`. Production media playback, native device layouts,
Store packaging, and iOS distribution variants remain unverified.
