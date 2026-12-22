# MiruShin の開発

[English](development.md) · [Русский](development.ru.md) · **日本語** · [ドキュメント](README.ja.md)

## 必要な環境

- Flutter の安定版。Android CI では現在の Gradle と AGP に合わせて 3.47.9 に固定しています。
- `sdk: ^3.11.4` と互換性のある Dart SDK

## ローカルで実行する

```bash
git clone https://github.com/emp0ry/MiruShin.git
cd MiruShin
flutter pub get --enforce-lockfile
cp -n .env.example .env
dart run build_runner build
flutter run
```

コード生成前に `.env` でサービスの公開設定を指定します。個人の認証情報はアプリの設定に保存してください。実行先を指定するには `flutter run -d macos`、`-d windows`、`-d linux`、`-d android` のいずれかを使います。

リリースプロファイルの選択と公開クライアントの設定については [配布と年齢確認](distribution-readiness.ja.md) を参照してください。

## AniList クライアントの既定値

- モバイル版のクライアント ID は `40342`、リダイレクト先は `app://mirushin/auth`
- デスクトップ版のクライアント ID は `40343`、リダイレクト先は `http://localhost:28372/`

モバイル版では埋め込み WebView で OAuth コールバックを受け取ります。デスクトップ版では localhost で待ち受けます。

標準の AniList クライアントはリクエストキューを共有します。一定期間内のリクエスト数を余裕のある上限に抑え、サーバーが指定する待機時間（`Retry-After` / `X-RateLimit-Reset`）に従います。キャッシュの更新時は現在のアカウントで取得済みの設定を再利用します。ホーム画面のスナップショットは 5 分間有効です。ライブラリのバックグラウンド更新時も表示中の一覧とスクロール位置は維持されます。

## MyAnimeList と Shikimori の OAuth 認証

MyAnimeList と Shikimori の標準ログインには [`mirushin-auth`](../mirushin-auth/README.ja.md) の Cloudflare Worker を使用します。同じ Worker が Watch with Friends の一時的な WebRTC ペアリングも処理します。共通の OAuth アプリ認証情報は Cloudflare のシークレットに保存し、リポジトリや Flutter ビルドには含めません。

セルフホストする場合は、[Worker の設定手順](../mirushin-auth/README.ja.md#self-hosting)に従って、独自のドメイン、リダイレクト先、KV 名前空間、シークレットを設定します。

## プロジェクトの構成

```text
lib/
  app/        # app shell, routing, theme, localization
  core/       # shared infrastructure, constants, widgets, cache, utilities
  features/   # domain-focused feature modules
  shared/     # app-wide models and shared data structures
```

アプリリンクの公開ルートと各プラットフォームでの登録方法は [`docs/DEEP_LINKS.md`](DEEP_LINKS.ja.md) を参照してください。

## 使用技術

Flutter · Riverpod · GoRouter · Dio · media_kit (mpv) & FVP · WebView Flutter · Flutter Secure Storage

## アドオン

Universal Addon Engine は利用者がインストールした Stremio 互換マニフェストと MiruShin Extended リソースに対応しています。独立配布のネイティブ版では Legacy Sora モジュールも有効にできます。[Sora Web](../sora-web-worker/README.ja.md) では、対応モジュールをブラウザ内の隔離環境で実行し、ご自身の Cloudflare Worker を使用します。利用できるリソースと再生機能はアドオン、プラットフォーム、エディションによって異なります。[Universal Addon Engine 開発者ガイド](addon-engine/README.ja.md)

作品詳細のギャラリー背景は [Fanart.tv](https://fanart.tv/) が提供しています。保守担当者は `FANART_TV_PUBLIC_API_KEY` で登録済みプロジェクトキーを設定できます。新着画像を早く利用したい場合は、API 連携で個人の Fanart.tv キーを追加できます。

## 配布プロファイル

MiruShin はトラッカーのアカウント連携と利用者が導入する配信元に対応しています。Stremio 互換アドオンと MiruShin Extended はアプリで定義した機能を使います。対応する独立配布版の Legacy Sora は、利用者の同意を得てダウンロードしたスクリプトを実行します。公式 Web 版は独立した QuickJS サンドボックスと個人の Worker を使用します。試験的なストア配布版でも通常の再生、メタデータ、ローカルライブラリを利用できます。配布経路別の機能と審査項目は [配布の準備状況](distribution-readiness.ja.md) を参照してください。

## 公式サイト

[公式サイト](https://mirushin.emp0ry.com/) は [emp0ry.com/MiruShin/](https://emp0ry.com/MiruShin/) からも利用できます。サイトのソースと公開作業は非公開の emp0ry.com プロジェクトで管理しています。ネイティブ版のリリース時にダウンロード情報と iOS フィードが更新されます。Web 版は `/app/` に個別に公開します。
