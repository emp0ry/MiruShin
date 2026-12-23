# Third-party notices

**English** · [Русский](docs/translations/THIRD_PARTY_NOTICES.ru.md) · [日本語](docs/translations/THIRD_PARTY_NOTICES.ja.md) · [Documentation](docs/README.md)

MiruShin is licensed under [GPL-3.0](LICENSE) with [an additional permission](LICENSE-EXCEPTIONS.md) for the Discord Social SDK. Android and iOS builds with that SDK also include [its open source notices](assets/licenses/Discord-Social-SDK.txt). MiruShin's Flutter dependencies are listed in [pubspec.lock](pubspec.lock), and Worker dependencies are listed in their npm lockfiles. Preserve dependency notices and bundled asset licenses when distributing an application build.

MiruShin ID's client uses the [Supabase Dart SDK](https://github.com/supabase/supabase-flutter), published under the MIT license. The hosted service is operated separately under [Supabase's terms](https://supabase.com/terms). The optional browser challenge uses [Cloudflare Turnstile](https://developers.cloudflare.com/turnstile/) when an operator configures it. Google and Apple sign-in are subject to their provider terms.

Third-party metadata and imagery belong to their providers or rights holders. The API terms and branding requirements for TMDB, AniList, MyAnimeList and Shikimori apply to their respective integrations. Independent addons are distributed by their authors and may carry separate license terms.

This notice supplements the notices included with bundled dependencies and assets. A release owner should review the exact dependency and asset set included in each platform package.

## Typography and controls

The application bundles [Rubik](assets/fonts/licenses/Rubik-OFL.txt) under the SIL Open Font License. The regional, Japanese and emoji faces retain their own notices in [assets/fonts/licenses](assets/fonts/licenses).

## Web playback

The browser player uses [hls.js](https://github.com/video-dev/hls.js) and [MP4Box.js](https://github.com/gpac/mp4box.js) to stream video through Media Source Extensions. The [Web distribution](https://mirushin.emp0ry.com/app/player-libs/LICENSE.txt) includes both dependency notices.

## Legacy Web

The browser sandbox bundles [QuickJS](https://bellard.org/quickjs/) and [quickjs-emscripten](https://github.com/justjake/quickjs-emscripten) under the MIT license. The build copies the complete engine and binding notices into [the Web distribution](https://mirushin.emp0ry.com/app/legacy-web/LICENSE.txt).
