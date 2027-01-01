# Discord on Android and iOS

Rich Presence on phones uses the official [Discord Social SDK](https://docs.discord.com/developers/discord-social-sdk/core-concepts/mobile). The app talks to Discord directly. No Cloudflare Worker, Supabase or MiruShin ID is involved. Desktop builds keep their connection to the local Discord app and do not use the SDK.

| | Android 7.0+ | iOS 15.1+ |
| - | - | - |
| Without a sign-in | Works when the Discord app is installed and signed in | Not supported by Discord |
| With a Discord account | Works | Works |

Sharing is off by default on computers and phones. MiruShin keeps your saved choice. Connecting a Discord account on a phone turns sharing on. You can change it in Settings → Connections → Discord.

While you read manga, Discord shows the title, chapter number when available, current page and elapsed time. Linked titles also include the cover and a button to open the manga in MiruShin. Turn off **Discord RPC** in reader settings to keep reading private while sharing video playback.

When a catalog or addon marks a title as 18+, MiruShin clears your previous Discord status and skips sharing that title, even if you allow it in your library.

The web app cannot set Rich Presence. Discord offers no official way for a browser page to do it.

## Set up the Discord application

Do this once in the [Developer Portal](https://discord.com/developers/applications) for the application in `AppConstants.discordRpcApplicationId`.

1. Open **Discord Social SDK**, complete the form and accept the terms.
2. In **OAuth2**, add the redirect `discord-1507695411635159110:/authorize/callback`.
3. In **OAuth2**, turn on **Public Client**. MiruShin has no server that could keep a client secret.
4. In **Discord Social SDK → Downloads**, download the C++ SDK.

A fork needs its own application. Replace the ID in `app_constants.dart`, `ios/Runner/Info.plist` and `android/discord_presence/build.gradle.kts`.

## Build with the SDK

Put these two items from the archive in `native/discord_presence/sdk/`:

- `discord_partner_sdk.aar`
- `discord_partner_sdk.xcframework`

Git ignores this folder. The [SDK terms](https://support-dev.discord.com/hc/en-us/articles/30225844245271-Discord-Social-SDK-Terms) do not allow anyone to redistribute the SDK on its own.

Add the define to a normal build:

```bash
flutter build apk --release --split-per-abi --dart-define=MIRUSHIN_DISTRIBUTION=android-independent --dart-define=MIRUSHIN_DISCORD_SDK=true
```

```bash
FLUTTER_XCODE_IPHONEOS_DEPLOYMENT_TARGET=15.1 flutter build ios --release --dart-define=MIRUSHIN_DISTRIBUTION=ios-independent --dart-define=MIRUSHIN_DISCORD_SDK=true
```

If you switch the define for iOS, run `pod install` in `ios` after the first build. A build without the define contains no SDK code and hides the Discord settings on phones.

## Official builds

The GitHub builds for Android and iOS include the SDK. The [discord-sdk action](../.github/actions/discord-sdk/action.yml) reads it from the private repository `MiruShin-Discord-SDK` with the read-only key in the `DISCORD_SDK_DEPLOY_KEY` secret and checks its SHA-256. A fork without the key builds without Discord on phones.

To update the SDK, put `discord_partner_sdk.aar`, `discord_partner_sdk.xcframework` and `License-Notices.txt` in one ZIP file and add it to the private repository. Then change the file name and checksum in the action, and copy the notices to `assets/licenses/Discord-Social-SDK.txt`.

## Licence

MiruShin uses GPL-3.0 and the SDK is proprietary. [An additional permission](../LICENSE-EXCEPTIONS.md) under section 7 of the GPL allows you to distribute builds that combine them. The SDK keeps its own terms.

## Code

- `native/discord_presence/discord_presence.cpp` is the shared client for both systems.
- `native/discord_presence/ios` and `android/discord_presence` connect it to Flutter through the `mirushin/discord` channel.
- `DiscordRpcService` selects the desktop connection or the SDK. `DiscordActivity` describes the activity for both.

## MiruShin ID

The Discord sign-in can move between phones in [encrypted connections](mirushin-id-operations.md). It is optional and has no part in Rich Presence.
