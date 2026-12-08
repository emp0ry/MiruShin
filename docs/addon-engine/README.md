# Universal Addon Engine

MiruShin installs an HTTPS Stremio manifest and requests JSON from the addon’s
server. The same addon may expose MiruShin Extended resources under a separate
path. An addon can run on the developer’s infrastructure or on a server the user
operates, including a user-authorized LAN host. The app does not need a Stremio
account or an official Stremio service.

[Implementation and verification](implementation.md) ·
[MiruShin Extended v1 specification](protocol-v1.md) ·
[JSON Schema](schemas/mirushin-v1.schema.json) ·
[Example server](examples/) ·
[Sora migration guide](sora-migration.md) ·
[Reusable AI migration prompt](sora-migration-prompt.md)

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
CORS headers for Stremio and future browsers. Serve the API as JSON with
UTF-8 encoding. No language-specific runtime is required. JavaScript,
TypeScript, Python, Go, and Rust can implement the same HTTP contract.

Use versioned fixtures to validate routes and JSON. Test empty catalogs, invalid
IDs, mixed valid and malformed items, authorization failures, duration
mismatches, and an unavailable extension endpoint. Avoid logging configured
URLs, media signatures, and addon user data. Reserve account and tracker
credentials for their original providers.

## Edition capability

Full builds keep the native Legacy Engine available for opt-in. Browser builds
choose a runtime stub because the previous browser implementation evaluated
addons in the app's JavaScript context. The shared HTTP protocol remains
independent of the network backend. The current browser build also selects an
unavailable HTTP transport until CORS and network authorization have their
own browser implementation.

To stage a Store dependency graph, run
`python3 tool/stage_store_addon_build.py /path/to/new/staging-directory`. Set
up generated build files in the staged checkout as for a regular build. Pass
`--dart-define=MIRUSHIN_EDITION=store` to a Flutter build. The staging command
substitutes the Legacy stub, drops the Flutter JS dependency, and excludes
the Android QuickJS sources. `MIRUSHIN_LEGACY_ADDONS=false` alone controls
execution in Full builds. MiruShin has no torrent backend in this revision.
