# MiruShin redesign

## Working copy

The independent `redesign` branch starts at `ec3c3fb`, the newest local original revision available when the copy was made. Source changes are local and uncommitted. The original Projects/Flutter checkout is a read-only reference.

## Design decisions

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

### Remaining API opportunities

1. Calendar currently fetches a single page of up to 50 airing events, and the AniList mapper sets every release's Library flag to false. Load only the visible date range with real pagination and derive Library membership from local saved IDs.
2. Combine initial Board rankings into one lean GraphQL query with aliases where possible. Keep lazy fetching for secondary shelves and heavy fields. Board currently probes once and can issue eight more AniList collection reads.
3. Add a paginated notifications inbox with the unread count, airing and new-related-title events, and merge/deletion notices that can help users repair old links.
4. Put per-title recommendations and official watch links on the title page. The current recommendations query is global and not surfaced there, and episode enrichment uses the AniList title and thumbnail fields.
5. Replace the dormant public Jikan dependency in the addon title resolver. The official MAL integration remains the supported catalog fallback.

Primary API references: [AniList media](https://docs.anilist.co/reference/object/media), [AniList notification union](https://docs.anilist.co/reference/union/notificationunion), [AniList rate limits](https://docs.anilist.co/guide/rate-limiting), [Jikan shutdown](https://github.com/jikan-me/jikan-rest/issues/613).
