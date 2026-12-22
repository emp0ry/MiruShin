# Legacy JS to Stremio + MiruShin Extended Migration Guide

**English** · [Русский](legacy-js-migration.ru.md) · [日本語](legacy-js-migration.ja.md) · [Documentation](../README.md)

Migrate only modules, media, and upstream integrations you are authorized to
operate and redistribute. Keep the old addon available during acceptance
testing and record the authorized features and data sources it supports.

1. Inventory the module’s manifest, settings, network destinations, and
   functions. Decide which server routes will provide each behavior.
2. Move authorized upstream calls behind server-side handlers. Keep upstream
   tokens in server configuration. Rate-limit user requests, validate input,
   and use a fixed outbound origin list so user arguments cannot turn the
   addon into an open proxy. Use mocked upstream responses in tests.
3. Give series, videos, chapters, and releases stable IDs. Keep a crosswalk
   from existing addon and provider identifiers. Compare split cours,
   specials, dubbed cuts, and distinct release runtimes explicitly.
4. Add an ordinary Stremio manifest and implement the standard resources below.
   Add MiruShin Extended discovery and routes for the extra functionality.
5. Verify with the SDK protocol and the Extended schemas. Compare old and
   new results with the same fixtures. Test unavailable upstreams,
   configuration, unsupported media, invalid results, and mismatched releases.
6. Run the server independently and share its HTTPS manifest URL through an
   authorized channel. Keep versioned configuration backups during rollout.

| Legacy JS behavior | Server resource |
| --- | --- |
| Search or browse | Stremio `catalog` with `search`, filters, and `skip` as supported |
| Details and episode lists | Stremio `meta` and its `videos` collection |
| Resolve playable source | Stremio `stream` for the video ID |
| Soft subtitles | Per-stream `subtitles` or the Stremio `subtitles` resource |
| Chapters and image pages | Extended `chapters` and `pages` |
| OP/ED and other timings | Extended `stream-details` or independent `segments` |
| Languages, dubbing, quality, HDR | Extended `stream-details` |

Do not label legacy title guesses as verified identity mappings. If a timestamp
only applies to one file, bind it to that release and its duration. Existing
MiruShin library records, progress, settings, downloads, and Legacy JS data stay in
their current stores. A new addon has its own ID, so migrating a Legacy source
selection or mapping progress to a new addon-specific title requires an
explicit, verified crosswalk. Keep the old addon until that mapping is checked.
