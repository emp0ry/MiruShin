# Metadata provider age restriction audit

MiruShin applies the same presentation checks to provider responses and to saved or cached results. Eligibility uses the current MiruShin ID account's confirmed server record. Named distribution profiles permit classified ordinary mature works unless a known minor or pending device verification restricts them. The retired edition flag is rejected for releases. Adult opt-in controls adult-designated results. AniList also checks the current viewer preference. A platform-confirmed adult band can supply the age signal for AniList or incomplete MAL gray. TMDB requires MiruShin ID. Eligible here means a live, confirmed account with an 18-or-older self-declaration and an active connection. The declaration is self-attested.

## Provider matrix

| Fixture | Guest | Tracker account only | MiruShin under 18 | Eligible independent builds and Official Web | Eligible Marketplace or notarized build |
| --- | --- | --- | --- | --- | --- |
| TMDB `adult: false`, no mature certification supplied | Show | Show | Show | Show | Show |
| TMDB `adult: false` with a recognized R or TV-MA certification | Show | Show | Hide | Show | Show |
| TMDB `adult: true`, no independent explicit classification | Hide | Hide | Hide | Catalog facts and eligible manually selected video with opt-in | Bibliographic record with the session opt-in |
| AniList `isAdult: false`, no restrictive genre | Show | Show | Show | Show | Show |
| AniList `isAdult: true`, no independent explicit classification | Hide | Hide | Hide | Catalog facts and eligible manually selected video with opt-in and the viewer preference | Bibliographic record with session opt-in and the viewer preference |
| MAL `nsfw: white`, no mature classification | Show | Show | Show | Show | Show |
| MAL gray with recognized mature classification, such as R+ | Show | Show | Hide | Show | Show |
| MAL gray with an absent or ambiguous classification | Hide | Hide | Hide | Catalog facts and eligible manually selected video with opt-in | Bibliographic record with session opt-in |
| Shikimori PG-13 vs. R+ | Both | Both | PG-13 only | Both | Both |
| Confirmed explicit metadata, such as Hentai, MAL black or a recognized Rx | Hide | Hide | Hide | Hide | Hide |
| No usable metadata classification or an unclassified addon catalog card | Hide | Hide | Hide | Hide | Hide |

## Where enforcement happens

- TMDB search and discovery send `include_adult=false` by default. The parameter is omitted on trending, detail, videos and unsupported endpoints. No dedicated TMDB Recommendations or Similar catalog is wired to the client. Curated results, Calendar and direct detail payloads are also checked. Detailed movie and TV responses request regional release certifications or content ratings. List payloads usually carry only the adult designation, which classifies the result for that API's adult filter.
- AniList browse requests apply `isAdult=false` whenever adult display is ineligible, including advanced queries. Favorites, recommendations, relations, list activities, schedules and direct details check returned media. The display preference comes from the current viewer identified by AniList. A restored local preference cannot grant access. [AniList media query](https://docs.anilist.co/guide/graphql/queries/media) · [AniList viewer options](https://docs.anilist.co/reference/object/useroptions)
- MAL catalog requests use `nsfw=false` in restricted sessions and validate `nsfw`, anime age classifications, and restrictive genres in the response. Authenticated list ingestion retains the full list so presentation filtering cannot erase entries. [MyAnimeList API v2 reference](https://myanimelist.net/apiconfig/references/api/v2)
- Shikimori anime and franchise enrichment request the age rating and genre labels. Shikimori manga has no equivalent age rating field. A manga entry needs classification from an exact linked record before display if its own data is inconclusive. The app avoids using Shikimori's broad censorship switch when importing a library because it also excludes genres that convey no age classification. [Shikimori anime schema](https://github.com/shikimori/shikimori/blob/master/app/graphql/types/anime_type.rb) · [Shikimori manga query](https://github.com/shikimori/shikimori/blob/master/app/graphql/queries/mangas_query.rb)
- The catalog and current display policy cover addon catalog titles and source selection. Third-party claims are declarative. A stream source can supplement a title already classified by a metadata provider. Legacy Sora module packages are installed sources and do not determine MiruShin account eligibility.

MiruShin keeps library entries and progress intact. Older records with no usable classification stay saved and can be shown once a provider supplies classification. Saving or reconciling metadata for an exact canonical identity preserves stronger known labels. Web and native builds use the existing metadata clients and local storage. MiruShin Cloud continues to hold only the existing account and settings records.

A build without a TMDB credential can open an exact saved Local Library record when the current policy permits it. Live TMDB catalog browsing and enrichment require a user-provided or provider-approved public credential.

Provider flags, certifications, genres and artwork coverage vary. Adult results retain a plain title and ordinary catalog facts when those fields pass the policy. Official Web and independent builds can show more facts without treating a provider's adult flag as a description or image rating. Approved sensitive artwork can be blurred in supported views across named profiles. Unknown source classifications cannot unlock an adult-designated record. The selected independent video source must return a non-explicit rating for the exact stream. The app still depends on correct provider identities and source claims. The local reachability signal and verification errors suspend eligibility. While an eligible account stays in the foreground, its age record expires after fifteen minutes without successful revalidation.

See the [current verification matrix](content-safety-verification.md) for observed runtime and fixture evidence.

## Earlier metadata audit

- The regression fixtures cover missing and conflicting classifications, cache round-trips, TMDB request flags and returned results, AniList viewer changes, MyAnimeList catalog requests, and Shikimori franchise fallback. An application widget test shows an adult-designated title on Board and confirms it disappears when eligibility ends while the same rails are still loaded.
- The full Flutter suite passed 1,183 tests with eight skips. Flutter analysis passed. Local Full and Store Edition Web builds passed the release checks and secret scans. Safari rendered the Full Edition guest Connections screen without exposing the TMDB opt-in. Account and provider behavior in the matrix was tested with controlled fixtures.
