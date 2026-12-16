# MiruShin deep-link contract

**English** · [Русский](DEEP_LINKS.ru.md) · [日本語](DEEP_LINKS.ja.md) · [Documentation](README.md)

`mirushin://` is MiruShin's permanent application URL scheme. Incoming links
are parsed by one typed, length-bounded application service before navigation.
Unknown routes, unsupported provider/type pairs, non-positive IDs, duplicate
query parameters, extra parameters, and malformed encoding are ignored.

## Media

The public HTTPS media routes are:

```text
https://mirushin.emp0ry.com/anilist/anime/<positive-id>
https://mirushin.emp0ry.com/anilist/manga/<positive-id>
https://mirushin.emp0ry.com/tmdb/movie/<positive-id>
https://mirushin.emp0ry.com/tmdb/tv/<positive-id>
```

They resolve to the corresponding application routes:

```text
mirushin://anilist/anime/<positive-id>
mirushin://anilist/manga/<positive-id>
mirushin://tmdb/movie/<positive-id>
mirushin://tmdb/tv/<positive-id>
```

The provider in the link selects the repository used for that details request.
Before opening the details page, MiruShin also switches and saves the matching
catalog: AniList links select AniList, and TMDB links select TMDB.

Media sharing and Discord Rich Presence use the clean HTTPS routes. On the
static GitHub Pages site, `404.html` validates a clean media path and forwards
it to the existing `open.html` bridge, which attempts the application URL and
keeps a manual **Open in MiruShin** button available.

The legacy bridge remains supported:

```text
https://mirushin.emp0ry.com/open.html?target=mirushin%3A%2F%2Fanilist%2Fanime%2F21
```

The static pages publish only generic MiruShin social metadata. Per-media
titles, descriptions, and posters are not generated.

## Watch with Friends

The original default connection remains P2P signaling/WebRTC. Its shared invite
uses the same public HTTPS opener as media links:

```text
https://mirushin.emp0ry.com/open.html?target=mirushin%3A%2F%2Fwatch-party%2Fjoin%3Fcode%3DABC123
```

The encoded `mirushin://watch-party/join?code=ABC123` target remains accepted
directly for backward compatibility.

Self-hosted relay rooms generate only an HTTPS bearer invite on the configured
relay, preserving any configured base path:

```text
https://relay.example[/base]/join?room=<room-id>&token=<guest-join-token>
```

The relay's self-contained landing page opens the app through the internal
bridge below. The bridge is accepted as input but is not the shared invite:

```text
mirushin://watch-party/join?invite=<percent-encoded-canonical-https-invite>
```

New relay invites contain no `relay`, `transport`, or host-token parameter.
Legacy `mirushin:///watch-party/join?...transport=relay...` links remain
readable for compatibility. A guest token is a short-lived bearer secret and
must not be logged, cached, or placed in a referrer.

## Platform activation

- Android and iOS/macOS register the custom scheme in their application
  manifests. Flutter's competing iOS/Android handler is disabled so the
  centralized `app_links` listener receives each activation once.
- Windows repairs the exact per-user `HKCU\Software\Classes\mirushin`
  registration on every manual launch. A second launch forwards the link to the
  matching running executable and foregrounds its window.
- Linux desktop entries declare `x-scheme-handler/mirushin` and pass one URI
  with `%u`. The GTK application forwards later command lines to the running
  instance. `.deb` and integrated AppImage packages use the packaged desktop
  entry; portable tar archives include `install-url-handler.sh`.

Cold activations are queued until the router's first frame without a timer.
Warm activations use the same queue and dispatcher. Immediate duplicate
platform emissions are suppressed for two seconds.
