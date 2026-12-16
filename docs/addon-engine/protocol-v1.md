# MiruShin Extended Protocol v1

**English** · [Русский](protocol-v1.ru.md) · [日本語](protocol-v1.ja.md) · [Documentation](../README.md)

Expose a standard Stremio manifest and its base resources. Extension resources
live under the same transport, after the configured path prefix and before any
manifest query. Leave the base manifest and all base resource representations
compatible with Stremio. A reader-only or timing-only server can advertise an
empty standard catalog for discovery and provide its additional resources in
this namespace.

## Discovery

`GET /mirushin/v1/capabilities.json`

```json
{
  "namespace": "org.mirushin.addon",
  "version": 1,
  "capabilities": {"reader": 1, "streamDetails": 1, "timing": 1},
  "classification": "general",
  "catalogs": [
    {"type": "manga", "id": "shorts", "name": "Short comics", "extra": [{"name": "search"}]}
  ]
}
```

The client uses the base addon when discovery is missing or advertises a major
version it cannot use. Each capability has a version of its own. Clients use
the capabilities they recognize at the declared version and ignore unknown
keys. For compatible minor additions, make fields optional and preserve the
meaning of existing fields. For breaking changes, introduce a new capability
version and/or a new namespace major. Keep serving v1 during migration.

## HTTP resources

All v1 paths are relative to the manifest’s containing path. Each resource
takes individual percent-encoded type and identifier components, and may take
an extras path component using Stremio’s `key=value&key=value` encoding.
Standard requests remain `/catalog/…`, `/meta/…`, `/stream/…`, and
`/subtitles/…`. Use HTTP 404 for a missing resource and an empty list for a
valid resource with no matches.

| Path after `/mirushin/v1/` | Capability | Response |
| --- | --- | --- |
| `catalog/{type}/{catalogId}.json` | Declared catalog | `{"metas":[…]}` |
| `meta/{type}/{mediaId}.json` | Declared catalog | `{"meta":{…}}` |
| `chapters/{type}/{mediaId}.json` | `reader:1` | `{"chapters":[…]}` |
| `pages/{type}/{chapterId}.json` | `reader:1` | `{"chapterId":"…","pages":[…]}` |
| `stream-details/{type}/{videoId}.json` | `streamDetails:1` | `{"streams":[…]}` |
| `segments/{type}/{videoId}/release={id}&durationMs={ms}.json` | `timing:1` | `{"videoId":"…","releaseId":"…","durationMs":24000,"segments":[…]}` |

Extended metadata accepts the Stremio shape plus `classification`,
`contentDescriptors`, `ageRatings`, `externalIds`, `alternateTitles`, and
`readingDirection`. Use the media types `manga`, `manhwa`, or `manhua`
for comics. Set reading direction to `ltr` or `rtl`. Chapter IDs are stable
and unique within the addon and type. Page list order is reading order.
Send absolute raster image URLs. The optional `format` hint is useful for
clients choosing a decoder. The current client validates the HTTP MIME type.

```json
{
  "meta": {
    "id": "mock:comic",
    "type": "manga",
    "name": "The Mock Comic",
    "readingDirection": "rtl",
    "classification": "general",
    "externalIds": {"anilist": "1000", "mock": "mock:comic"}
  }
}
```

```json
{"chapters":[{"id":"mock:comic:1","name":"Chapter 1","number":1,"classification":"general"}]}
```

```json
{
  "chapterId": "mock:comic:1",
  "classification": "general",
  "pages": [{"url":"https://example.net/pages/1.png","format":"png"}]
}
```

## Source metadata and video segments

For details about a standard stream, repeat the exact URL from the corresponding
`/stream` response in `url`. A duplicate URL match is ambiguous. The matching
addon must use a stable `releaseId` identifying the video edit. Two cuts with
identical runtimes still need distinct release IDs. Use a namespace in shared
release IDs, such as `org.example.films:mock-cut-a`. Produce release IDs from
exact known releases or from verified content fingerprints. Avoid embedding
a personal token in a release ID.

```json
{
  "streams": [{
    "url":"https://example.net/media/mock.mp4",
    "releaseId":"org.example.films:mock-cut-a",
    "durationMs":24000,
    "resolution":"1080p",
    "width":1920,
    "height":1080,
    "hdr":"hdr10",
    "videoCodec":"hevc",
    "audio":[{"language":"ja","codec":"aac"},{"language":"en","codec":"aac","dubbed":true}],
    "classification":"general",
    "segments":[{"type":"opening","startMs":1000,"endMs":4000}]
  }]
}
```

An independent timing addon echoes the exact video ID and release ID and reports
its measured duration. MiruShin compares it to playback duration with a
two-second tolerance. Timestamps are integer milliseconds from the start and
the end is exclusive. Standard names are `opening`, `ending`, `recap`,
`preview`, `credits`, and `intro`. Additional names use lowercase ASCII
letters, digits, underscores, and hyphens. Contradictory ranges from one source
and overlaps with higher-priority ranges are discarded. Corrections for the
chosen source take priority, followed by source-specific timing, embedded
chapters, and independent timing ordered by installed addon priority. The
player uses openings and endings for skip buttons and user-configured auto-skip.

## Identity and policy

Keep a stable opaque addon identifier, plus provider-native identifiers as
strings under `externalIds`. Known namespaces are `anilist`, `mal`,
`shikimori`, `tmdb`, `imdb`, and `kitsu`. Localized and alternative
titles support display and lookup. A title match alone is insufficient to
merge two records. Preserve video IDs from the addon that defined them.
Explicit episode mappings may express `season`, `episode`, `absolute`,
`cour`, and `kind` (`regular`, `special`, `ova`, or `ona`).
A split-cour series can legitimately have two episodes labeled “1”.

Ratings are `general`, `teen`, `mature`, `explicit`, `unknown`, and
`prohibited`. Omitted or unfamiliar values become `unknown`. A content
descriptor is a lowercase string such as `strong-language` and an age rating
may use `{"system":"…","value":"…","region":"…"}`. A restricted ancestor
keeps its descendants restricted. The current Full policy rejects
`prohibited`. The Store policy prototype permits `general` and `teen`
only. A rating reported by an untrusted addon is a claim by its operator.
