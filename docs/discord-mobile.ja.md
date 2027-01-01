# Android と iOS の Discord

> 英語からの翻訳です。[英語の原文](discord-mobile.md)

スマートフォンの Rich Presence は公式の [Discord Social SDK](https://docs.discord.com/developers/discord-social-sdk/core-concepts/mobile) を使用します。アプリは Discord と直接通信し、Cloudflare Worker、Supabase、MiruShin ID は使用しません。デスクトップ版は従来どおりローカルの Discord アプリに接続し、SDK は使用しません。

| | Android 7.0 以降 | iOS 15.1 以降 |
| - | - | - |
| ログインなし | Discord アプリがインストール済みでログイン中なら動作 | Discord が非対応 |
| Discord アカウントあり | 動作 | 動作 |

パソコンでもスマートフォンでも、共有は初期設定でオフです。保存済みの設定は維持されます。スマートフォンで Discord アカウントを接続すると共有がオンになります。「設定 → 接続 → Discord」で変更できます。

マンガを読んでいる間は、作品名、話数（わかる場合）、現在のページ、読書時間が Discord に表示されます。カタログと連携した作品では、表紙や MiruShin で作品を開くボタンも表示されます。動画の視聴状況だけを共有するには、リーダー設定の **Discord RPC** をオフにしてください。

カタログやアドオンで 18 歳以上向けと判定された作品は、ライブラリで表示を許可していても Discord には共有されません。再生を始めると、MiruShin は直前の視聴ステータスを消去します。

Web 版では Rich Presence を設定できません。ブラウザのページから設定する公式の方法を Discord は提供していません。

## Discord アプリケーションの設定

`AppConstants.discordRpcApplicationId` のアプリケーションについて、[Developer Portal](https://discord.com/developers/applications) で一度だけ設定します。

1. **Discord Social SDK** を開き、フォームに入力して規約に同意します。
2. **OAuth2** にリダイレクト `discord-1507695411635159110:/authorize/callback` を追加します。
3. **OAuth2** で **Public Client** をオンにします。MiruShin にはクライアントシークレットを保管するサーバーがありません。
4. **Discord Social SDK → Downloads** から C++ 版 SDK をダウンロードします。

フォークには専用のアプリケーションが必要です。`app_constants.dart`、`ios/Runner/Info.plist`、`android/discord_presence/build.gradle.kts` の ID を置き換えてください。

## SDK を含むビルド

アーカイブから次の 2 つを `native/discord_presence/sdk/` に置きます。

- `discord_partner_sdk.aar`
- `discord_partner_sdk.xcframework`

このフォルダーは Git の対象外です。[SDK の規約](https://support-dev.discord.com/hc/en-us/articles/30225844245271-Discord-Social-SDK-Terms)は SDK 単体の再配布を認めていません。

通常のビルドに次の定義を追加します。

```bash
flutter build apk --release --split-per-abi --dart-define=MIRUSHIN_DISTRIBUTION=android-independent --dart-define=MIRUSHIN_DISCORD_SDK=true
```

```bash
FLUTTER_XCODE_IPHONEOS_DEPLOYMENT_TARGET=15.1 flutter build ios --release --dart-define=MIRUSHIN_DISTRIBUTION=ios-independent --dart-define=MIRUSHIN_DISCORD_SDK=true
```

iOS で定義を切り替えた場合は、最初のビルド後に `ios` で `pod install` を実行してください。定義のないビルドには SDK のコードが含まれず、スマートフォンでは Discord の設定も表示されません。

## 公式ビルド

GitHub の Android / iOS ビルドには SDK が含まれます。[discord-sdk アクション](../.github/actions/discord-sdk/action.yml)が、シークレット `DISCORD_SDK_DEPLOY_KEY` の読み取り専用キーで非公開リポジトリ `MiruShin-Discord-SDK` から取得し、SHA-256 を検証します。キーのないフォークでは、スマートフォン向け Discord 機能なしでビルドされます。

SDK を更新するには、`discord_partner_sdk.aar`、`discord_partner_sdk.xcframework`、`License-Notices.txt` を 1 つの ZIP にまとめて非公開リポジトリに追加します。続いてアクション内のファイル名とチェックサムを変更し、通知を `assets/licenses/Discord-Social-SDK.txt` にコピーします。

## ライセンス

MiruShin は GPL-3.0、SDK はプロプライエタリです。GPL 第 7 条に基づく[追加許可](../LICENSE-EXCEPTIONS.md)により、両者を組み合わせたビルドを配布できます。SDK 自体には SDK の規約が適用されます。

## コード

- `native/discord_presence/discord_presence.cpp` は両 OS 共通のクライアントです。
- `native/discord_presence/ios` と `android/discord_presence` が `mirushin/discord` チャネルで Flutter に接続します。
- `DiscordRpcService` がデスクトップ接続と SDK を切り替えます。`DiscordActivity` は両方の表示内容を定義します。

## MiruShin ID

Discord のログイン情報は[暗号化された接続情報](mirushin-id-operations.ja.md)でスマートフォン間を移動できます。任意の機能で、Rich Presence の動作には関与しません。
