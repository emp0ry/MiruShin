# Universal Addon Engine

**English** · [Русский](README.ru.md) · [日本語](README.ja.md) · [Documentation](../README.md)

[Legacy JS readers](legacy-js.md)

MiruShin installs an HTTPS Stremio manifest and requests JSON from the addon’s
server. The same addon may expose MiruShin Extended resources under a separate
path. An addon can run on the developer’s infrastructure or on a server the user
operates, including a user-authorized LAN host. The app does not need a Stremio
account or an official Stremio service.

[Beta maintainer checklist](final-beta.md) ·
[Phase 4 maintainer checklist](phase-4.md) ·
[Integration guide](phase-3.md) ·
[Phase 2 implementation guide](phase-2.md) ·
[Phase 1 implementation report](implementation.md) ·
[MiruShin Extended v1 specification](protocol-v1.md) ·
[JSON Schema](schemas/mirushin-v1.schema.json) ·
[Example server](examples/) ·
[Legacy JS migration guide](legacy-js-migration.md) ·
[Reusable AI migration prompt](legacy-js-migration-prompt.md)

## Install and configure

1. Open **Addons** and select **Install from URL**. Use a manifest URL ending
   in `/manifest.json` or a `stremio://` install link.
2. For a trusted LAN or localhost installation, authorize local network access
   for that origin before selecting **Review addon**. The local authorization
   also permits cleartext HTTP at that origin. Use HTTPS for public manifests.
3. Review the addon and select **Install addon**. If the addon requires
   configuration, open its setup page in the system browser and return with
   the configured install URL. Treat the configured URL like a password.
4. Use **Browse** for the addon’s catalogs. Addon priority also orders sources
   returned by other installed addons for matching video IDs. **Check for
   updates** refreshes the installed manifest and advertised capabilities.

The base Stremio API remains the authority for standard fields and routes.
Consult the official [protocol](https://stremio.github.io/stremio-addon-sdk/protocol.html),
[manifest](https://github.com/Stremio/stremio-addon-sdk/blob/master/docs/api/responses/manifest.md),
[metadata](https://github.com/Stremio/stremio-addon-sdk/blob/master/docs/api/responses/meta.md),
[stream](https://github.com/Stremio/stremio-addon-sdk/blob/master/docs/api/responses/stream.md),
and [subtitle](https://github.com/Stremio/stremio-addon-sdk/blob/master/docs/api/requests/defineSubtitlesHandler.md)
documentation. Return resource JSON and declare supported resource types and ID
prefixes. Include configured path and query components in your transport URL
where needed. MiruShin keeps them at the original origin across requests.

## Self-host and test

Use the included loopback example with mock pages and synthetic media. For a
LAN host, bind to its LAN interface, control access with your firewall, and give
users its LAN address. On a phone or TV, `localhost` denotes that device. For an
internet deployment, terminate TLS with a valid certificate, expose the
application through your own host, use reasonable request timeouts, and send
CORS headers for Stremio and MiruShin Web. Serve the API as JSON with
UTF-8 encoding. No language-specific runtime is required. JavaScript,
TypeScript, Python, Go, and Rust can implement the same HTTP contract.

Use versioned fixtures to validate routes and JSON. Test empty catalogs, invalid
IDs, mixed valid and malformed items, authorization failures, duration
mismatches, and an unavailable extension endpoint. Avoid logging configured
URLs, media signatures, and addon user data. Reserve account and tracker
credentials for their original providers.

## Edition capability

Full builds keep the native Legacy Engine available for opt-in. Browser builds
choose a Legacy runtime stub. Network manifests, metadata, catalogs, text
subtitles, and manga images use browser CORS on HTTPS or localhost. Browser
video supports bounded, self-contained MP4 files with direct, credential-free
responses. See the current guide for limits and host verification steps.

Packaged Full builds for macOS, Windows x64, and Linux x64 bundle the
WebTorrent runtime and open it on demand. The player asks before joining
a swarm. The desktop engine uses BitTorrent v1, TCP peers and two built-in
public IPv4 UDP trackers. It ignores addon tracker and web seed URLs. It
serves MP4, M4V, MKV and WebM candidates through an authenticated loopback
endpoint. The gateway checks the media signature before passing a stream
to the decoder.

The embedded engine starts with no files selected. Only pieces overlapping
the requested file range are selected, in windows of up to 8 MiB or one
larger piece. WebTorrent checks each piece against its hash. The in-memory
cache holds up to 96 MiB of verified pieces per torrent, with up to four
sessions and eight readers per session. A backwards seek can fetch an
evicted piece again. Cache limits exclude protocol buffers, pending pieces
and the decoder. Metadata is bounded to 8192 files, 262144 pieces and
32 MiB per piece. Total batch size and film length do not determine the
cache size. The first probe has its own two-minute ceiling and progress
watchdog. Backend retries share the decoder startup deadline.

Run `npm test` in `tool/addon-torrent-companion` after installing its locked
dependencies. The large-pack regression uses two loopback peers and a
synthetic 74 GiB index. It transfers selected test pieces only.

Android, Android TV, iOS, and Web have no bundled
automatic torrent engine. Desktop and other native builds keep the
advanced loopback companion setting for existing setups.

The standalone desktop artifact workflows stage and smoke-test the pinned
runtime. Development builds can stage it after the Flutter build with
`python3 tool/addon-torrent-companion/stage.py <desktop-bundle>`.

Addon exports include the existing Legacy JS format and a `networkAddons`
array for public, unconfigured HTTPS manifest URLs. Configured and local
addresses are left out, with a notice before export. Importing a network
addon reviews its current manifest again. Local-network permissions do
not travel in exports.

Stage a submission profile using `python3 tool/stage_store_addon_build.py /path/to/new/staging-directory --profile apple-app-store`. The staging tool removes the Legacy runtime and Flutter JS dependency. Structured addons remain available within the capabilities of the selected profile. Standard manifests and media are parsed as data. Catalog classifications and optional artwork classifications describe the corresponding payloads. Media storage, torrent and executable script support vary across profiles. A network addon gets local access only after consent for its own origin. HTTPS is required for public addon requests. The app checks native DNS results and redirects, and Web uses browser CORS with credentials omitted. [Distribution policy and reviewer notes](../distribution-readiness.md)

Build the staged checkout with `--dart-define=MIRUSHIN_DISTRIBUTION=apple-app-store` or the exact profile selected during staging. Official Web and independent builds support a manually selected video source for an eligible coarse adult record. For this path, the stream row must carry a `classification` value of `general`, `teen` or `mature`, with `mature` subject to the app's mature-content setting. Return a direct HTTPS URL on the addon origin. A manifest rating or a work rating cannot replace the stream classification. Browser playback additionally requires a CORS-compatible, self-contained MP4. [Content safety matrix](../content-safety-verification.md)
