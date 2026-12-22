# MiruShin redesign

**English** · [Русский](docs/translations/REDESIGN.ru.md) · [日本語](docs/translations/REDESIGN.ja.md) · [Documentation](docs/README.md)

## Working copy

The independent `redesign` branch starts at `ec3c3fb`, the newest local original revision available when the copy was made. The first redesign checkpoint was published on the redesign branch at 3a418ef. The original Projects/Flutter checkout is a read-only reference.

## First redesign pass

Compared the original built Board with the first redesign at desktop and phone sizes. The original blue-black canvas, slate surfaces, violet accent, and quiet secondary text gave the catalog a recognizable identity. The first redesign obscured artwork under text and metadata badges and gave navigation, filters, and settings shortcuts similar visual weight. Retained its direct search entry, compact catalog access, independent Library scroll positions, retry states, and separate playback theme.

- Restored the original dark, light, and OLED color foundations. The interface uses bundled Rubik, with Source Serif 4 for featured titles. Font licenses ship in the application.
- The Board presents panoramic art above its caption, or a portrait beside the caption when only a cover is available. Desktop captions place the synopsis alongside the title. Phone captions read vertically. Tapping the image opens the title.
- Board and Discovery posters have unobscured covers and independently laid-out captions, status and progress overlays, and keyboard and pointer interaction. Card height accounts for text scaling. Discovery puts search, media type, sorting, and advanced filters into a compact toolbar.
- Desktop navigation groups content destinations above account and settings. The wordmark shows and switches the catalog. Tablets have a narrow icon rail. Phones keep the three primary destinations and More.
- Settings uses a desktop topic index and a phone topic menu. Visited topics preserve their pane and scroll state. Short controls stay beside their labels. All four theme choices fit at ordinary phone widths.
- Calendar Month and Week select dates and show releases from the existing three-month provider window. List retains the full filtered agenda. The presentation uses the existing repository, account scope, and library filters.
- The player route retains its original theme, rendering, timeline, shortcuts and gestures. Player source edits in this checkout are confined to the shared auxiliary menu sheet and its theme import.

## Verification

Use Flutter 3.41.6. Run `flutter analyze --no-pub`, `flutter test --no-pub`, and `flutter build web --release --no-pub --no-web-resources-cdn`. For arm64 macOS, Xcode 27.2 requires a command-local override of the original deployment target:

```sh
xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner -configuration Debug -derivedDataPath build/macos -destination platform=macOS,arch=arm64 MACOSX_DEPLOYMENT_TARGET=12.0 COMPILER_INDEX_STORE_ENABLE=NO build
```

Final verification passed static analysis and 1,060 Flutter tests, with 8 skipped. Both release web and debug arm64 macOS built successfully. Regression coverage includes Calendar day selection, wide grids, poster captions, Settings navigation, and player auxiliary sheets with a standard host theme.

Reference captures, review renders, and build logs are local under `build/design-review/`. Inspected the original and first-pass builds, the revised web app at 390, 780, and 1250 pixels, and the native macOS preview. Reviewed dark and light modes, live artwork, empty and offline states, Settings, and Calendar. A live AniList search also exercised the service’s rate-limit state. Subsequent refinements adjusted poster captions, phone preferences, and the maximum grid width.

The separate macOS preview lives in `build/redesign-preview/MiruShin Redesign.app` and uses bundle identifier `com.emp0ry.mirushin.redesign`. Production accounts and playback sources were not used during this pass. Native devices beyond macOS remain unverified.

## AniList catalog audit

- The public catalog falls back to the official MyAnimeList API for Board, basic anime and manga Discovery, and details with a known MAL ID. It uses the connected MAL session or a platform-specific MAL client ID from Settings → Connections. Signed-out installs require that application ID. This is a catalog read path. AniList account actions still use their own tracker queue.
- The catalog checks AniList's shared rate budget before starting an extra request. Discovery gives cached MAL pages a short lifetime, and Board retries AniList while the open screen is using MAL. MAL rankings approximate some AniList browse categories. Calendar keeps its own saved AniList schedule. AniList-specific advanced filters are not substituted with unrelated MAL rankings.
- Russian (Shikimori) uses public Shikimori metadata. Settings → Preferences → Language exposes the title choice while signed out. Signed-in users keep the AniList profile setting. Anime and manga have separate Shikimori routes and title caches. Cyrillic Discovery searches Shikimori and resolves the current result page back to AniList through MAL IDs. Media Details uses localized titles and descriptions for saved as well as fresh items, retaining the source text on a miss.
- Live public checks returned Russian titles and descriptions for anime MAL 5114 and manga MAL 2. The batch manga endpoint returned the same title for MAL 2, and AniList returned manga ID 30002 for MAL 2. MAL public access without either credential returned Forbidden. OAuth sessions and live failover with a configured MAL client ID were not used in the isolated verification. Flutter analysis passed, all 1,065 executed tests passed (8 skipped), and Web release and macOS debug builds succeeded.

## Reassessment and catalog implementation

The redesign base matches upstream revision ec3c3fb. Rechecked GitHub and confirmed that the older local original checkout is its ancestor. All changes and app builds were made in this independent checkout.

- Calendar requests the selected week or month. The list pages by seven days. AniList pages are read until the API reports the end, duplicate episodes are removed and the Library filter joins release identities with the local account's saved entries. Range and account changes clear the previous screen snapshot.
- Board fetches Trending, Popular and Top Rated with one aliased query. Opening a secondary shelf loads its first page. Existing cached shelves and MAL rankings remain visible. Continue Watching shows the last logged episode and Continue Reading uses the current manga list already present in the local library.
- Signed-in Profile opens the paginated AniList inbox. Opening a page preserves the remote unread count. Mark all as read is explicit. Merge events link to the surviving title and deletion events lead to Library for review. The client does not automatically rewrite user bindings.
- Title Details offers recommendations and official services on demand. Returned platform links prefer the title page and use episode links as a fallback. Recommendations obey the adult-content setting. The addon title resolver now uses AniList's MAL-ID lookup and Shikimori, removing its Jikan HTTP dependency.
- Reworked the wide Board feature into adjacent artwork and copy. Compact screens keep the title below panoramic artwork. Removed the repeated hero synopsis, reduced action heights, simplified source and episode sections, compressed library rows and replaced profile dashboard tiles with a responsive directory.
- Switched display text to Rubik and used a neutral charcoal surface family for standard Dark. OLED preserves black and Light keeps its own surfaces. Thin type, spacing and artwork carry the hierarchy. Narrow Discovery fits two covers at 320 logical pixels.

### Verification and remaining manual checks

Flutter analysis passed and 1,068 tests passed with 8 skipped. Web release and arm64 macOS debug builds succeeded. The refreshed isolated macOS preview was launched.

Review captures and logs are under build/design-review/reassessment-*. The public Board query returned 24 items for each of its three aliases. Cowboy Bebop returned 12 recommendations and four official services. The inbox query reached AniList authentication and correctly returned 401 anonymously. Fixture tests exercise token use, explicit mark-as-read, pagination and duplicate airing events, mature recommendations and URL filtering.

Compared the prior and revised desktop Board and reviewed running web layouts at 320, 390, 780, 960, 980 and 1250 logical pixels. Followed the Watch action from Cowboy Bebop to the source picker. The isolated account has no installed addon. The preview uses its own macOS bundle identity. Live account notifications, playback with a real addon, library sync with real credentials, and native mobile/TV input still require device/account validation. The protected player controls and engine have no changes from this pass.

Primary API references: [AniList media](https://docs.anilist.co/reference/object/media), [AniList notification union](https://docs.anilist.co/reference/union/notificationunion), [AniList rate limits](https://docs.anilist.co/guide/rate-limiting), [Jikan shutdown](https://github.com/jikan-me/jikan-rest/issues/613).

## Visual and interaction review, 3 December 2026

Reviewed the original reference and the prior redesign alongside rendered Flutter screens. The first comparison exposed a 358-pixel statistics overflow, 138-pixel Library rows with a nearly full-window progress bar, repeated rules in Settings, and excessive space around the profile identity. The next visual pass exposed duplicate duration metrics, a banner-sized gap on profiles without artwork, and a Russian chart heading that broke mid-word at larger text sizes. The final browser pass caught a duplicate Add Source action, a misleading empty message when filtering the sync log, an English featured synopsis alongside a Russian title, and raw connection diagnostics in the outage banner. The featured title now uses the same Shikimori lookup as Details. Remote error details open on demand.

- Board pairs featured artwork and text on wide windows and retains portrait and narrow layouts. Settings groups related preferences, previews all four theme choices, and adapts the selector to larger text. The Library keeps progress, score, play and edit within reach while retaining swipe and long-press actions.
- The profile links up to three recent anime or manga list updates to their titles. Statistics shows available totals and breakdowns for the selected media type. A permanent regression test opens the Russian screen at 358 logical pixels and 160% text scale, then switches from anime to manga.
- Title Details uses compact actions, a readable synopsis and a retry path. Calendar shows local release times. The sync log distinguishes an empty history from an empty filter, and AniList outage messages distinguish the cache, MyAnimeList fallback and local sync failures in all three interface languages.

### Verified locally

Flutter analysis was clean. The full suite finished with 1,069 passes and 8 skips. Eleven additional visual fixture cases exercised populated profiles, libraries and statistics, missing posters, long titles, larger text, OLED, manga selection, and fallback and sync messages. The Web release and the arm64 macOS debug build succeeded. The independently signed com.emp0ry.mirushin.redesign preview was launched and its window inspected. The player routes still select the existing playback theme.

Live Web captures covered Board, Discovery, Calendar, Settings, the library log, addon sources, and the route from Cowboy Bebop to the source picker. Delaying the AniList response in an isolated browser showed the hero loading layout before timeout and the outage notice afterwards. Opened the Add Source form without installing an addon. Selected OLED and compact density through Settings. With Russian display preferences, Fullmetal Alchemist: Brotherhood and Berserk displayed their Shikimori titles and descriptions in the running Web client. The MAL fallback was exercised with controlled responses for anime and manga. Public MAL data requires an authorized MAL session or a configured client ID.

The captures, fixture runner and validation logs are local under `build/design-review/`. Compare `v4-before.jpg` with `v4-final-web-contact.jpg`, open `captures/final/` for the account and accessibility cases, and use `verified-sources-final.png`, `verified-sync-final.png`, `ru-title-delivery.png` and `ru-manga-delivery.png` for individual results. The final native window, Russian Board, loading layout and outage state are collected in `verified-delivery.jpg`.

### Remaining release checks

1. Use a test account with MAL access, interrupt just the AniList connection, open Board, Discovery and a saved title with a MAL ID, then restore AniList. Verify the source message and that an existing library edit still syncs to the intended account.
2. With a test account and an installed addon, check recent profile activity against AniList, follow a source through episode selection, and inspect offline downloads and the auxiliary menus on a device. The isolated Web profile ended at the empty source picker.
3. Check native touch and screen reader behavior on iOS and Android, and traverse navigation, shelves, Settings and dialogs with an Android TV remote. Browser viewport, text-scaling and widget coverage do not exercise the hardware input paths.

## 3.2 private build 133

Rubik leads English and Russian text. Japanese uses M PLUS Rounded 1c with regional fallback for other scripts. Navigation, player and reader controls retain the 3.1.1 icons. Library uses compact, scrollable labels with accent underlines. The custom accent picker accepts six-digit RGB input with an optional hash. The stored selection stays distinct from the contrast-adjusted color used for each surface. A system theme follows platform brightness.
