<p align="center">
  <img src="assets/icons/logo.png" alt="MiruShin ロゴ" width="180">
</p>

<h1 align="center">MiruShin</h1>
<p align="center"><strong>A New Way to Watch.</strong></p>

<p align="center"><a href="README.md">English</a> · <a href="README.ru.md">Русский</a> · <strong>日本語</strong> · <a href="docs/README.ja.md">ドキュメント</a></p>

<p align="center">アニメ、マンガ、映画、ドラマ向けのプレーヤー、リーダー、ローカルライブラリ。</p>

<p align="center">
  <a href="https://github.com/emp0ry/MiruShin/releases/latest">
    <img alt="最新リリース" src="https://img.shields.io/github/v/release/emp0ry/MiruShin?style=flat-square&logo=github&logoColor=white&label=Release&color=8b5cf6&labelColor=1f2937">
  </a>
  <a href="LICENSE">
    <img alt="ライセンス GPL-3.0" src="https://img.shields.io/badge/License-GPL--3.0-8b5cf6?style=flat-square&labelColor=1f2937">
  </a>
</p>

<p align="center">
<a href="https://mirushin.emp0ry.com/app/">MiruShin Web を開く</a> ·
<a href="https://github.com/emp0ry/MiruShin/releases/latest">お使いの端末向けにダウンロード</a> ·
<a href="https://mirushin.emp0ry.com/">公式サイト</a>
</p>

TMDB と AniList で作品情報や画像を検索し、ゲストのままライブラリに作品を保存して、視聴した話数や読んだ章を記録できます。動画、章の本文、再生用アドオンは同梱していません。視聴や閲覧には、利用する権限のある配信元を接続してください。

## はじめに

1. **カタログ**　左上のロゴから TMDB と AniList を切り替えます。コンパクト表示では **その他** を開きます。TMDB Read Access Token が必要なビルドでは、**設定 → 連携 → API接続** で入力してください。
2. **ライブラリ**　作品の詳細画面から作品を登録し、ステータスと進捗を記録します。AniList にログインすると、プロフィール、アクティビティ、お気に入り、レビューも確認できます。
3. **再生と閲覧**　**アドオン** で信頼できる作者のマニフェスト URL を入力し、内容を確認して有効にします。利用可能な形式、音声、字幕、ダウンロードは配信元と端末によって異なります。
4. **一緒に視聴**　プレーヤーまたは設定からルームを作り、招待コードか QR コードを共有します。参加者は各自の配信元で動画を開き、ルームで再生操作を同期します。

## ライブラリ同期

カタログで AniList を選択すると、**設定 → 連携** から AniList、MyAnimeList、Shikimori を連携できます。**設定 → データとストレージ → ライブラリ同期 → ライブラリ同期元** で読み込むリストを選びます。初期設定は AniList です。端末上の編集内容は、連携中のすべてのトラッカーに送信されることがあります。

- **初回の読み込み**　Web 版でもネイティブ版でも、新しいライブラリで選択した同期元だけを連携している場合、リスト全体の取得が完了すると自動で読み込みます。このときトラッカーへの書き込みは行いません。
- **統合前の確認**　複数のトラッカーを連携している場合、端末に編集や削除の履歴が残っている場合、別のアカウントを承認済みの場合は、確認を求められることがあります。端末の登録件数が 0 件でも、統合によって別のトラッカーのリストが変わる可能性があります。ライブラリのインポート画面で内容を確認してください。
- **更新**　ライブラリを下に引くか、更新ボタンを押します。同期元に接続できない場合も、選択した同期元と未送信の変更は保持されます。
- **アカウント別のワークスペース**。AniList アカウントを切り替えると、ローカルライブラリと MAL、Shikimori の連携先も切り替わります。

<details>
<summary>ファイルの読み込みと書き出し</summary>

- **他サイトのリストを読み込む**には、「ライブラリ → ファイルからリストを読み込む」で MyAnimeList XML（.xml、.xml.gz）または Shikimori JSON（.json）を選びます。作品 ID を AniList で照合し、Shikimori 形式の場合は Shikimori でも確認します。各サービスへのログインは不要です。プレビューで確認した新しい作品だけを追加します。照合できない作品はスキップし、登録済みの進捗は変更しません。
- **設定 → データとストレージ → エクスポート** を開くと、オフラインでも現在のローカルライブラリを MyAnimeList XML または Shikimori JSON で保存できます。

オフラインのエクスポートには、トラッカーへの送信前でも確定したローカル編集が含まれます。送信先 ID が未確認の項目、対応が曖昧な項目、削除済みの項目は除外し、結果を報告します。MAL XML は一部だけ分かっている開始日と終了日、およびマンガの巻数の進捗を保持します。Shikimori JSON は MAL ID から推測せず、実際の Shikimori ID を使用します。インポーターが対応する項目だけを書き出すため、日付は含まれません。

</details>

<details>
<summary>Google ドライブの同期とバックアップ</summary>

- **Google ドライブ同期** を有効にすると、再生位置、配信元の選択、引き継ぎ可能な設定を同期できます。3.2.0 以降、新しく送る設定とアカウント情報には非公開の認証情報を含めません。選択したプロファイルの ID、外観、言語、フィルター、読む方向、プレーヤー設定を含むことがあります。対象となるアドオンの公開ルートリンクはローカルのコードなしで移行できます。ログインと非公開の配信元の設定は端末ごとに行ってください。各同期履歴は 1 つの Google アカウントに紐付きます。
- 「設定 → 連携 → Google Drive 同期」の **ライブラリ全体を同期（試験的）** は、更新後も初期状態でオフです。このスイッチは端末ごとに設定し、ドライブ経由で同期されません。ローカルライブラリ全体の復元や同期にはオンにします。オフの間も既存のバックアップと未送信の変更は保持されます。クラウドにしか残っていない古い再生位置を取り込むには、一時的にこの設定をオンにします。更新した端末は手元の再生位置を自動で軽量形式で送信します。ローカルライブラリのない新しい端末では、選択したカタログが利用可能になり次第使用します。
- 3.1.1 以前のバックアップにはトラッカーのセッション、独自のクライアントシークレット、提供元の認証情報、リレー設定、オフラインのアドオンファイルが残っている場合があります。機密情報として扱い、漏えいした認証情報は発行元で取り消してください。接続を解除してもバックアップは残ります。非公開版 3.2.0 はインポート時に保存済みのトラッカー認証情報と Cookie を無視し、以前のドライブのデータを適用前に絞り込みます。ダウンロード一覧で移行されるのはカタログへの参照と話数または章番号だけです。移行先でメディアを再ダウンロードしてください。
- **接続を解除** はこの端末のドライブ同期だけを解除し、バックアップを残します。**アカウントを削除** はドライブ内の MiruShin 専用データを削除してから端末の連携を解除します。Google アカウントとローカルライブラリは削除しません。

</details>

## スクリーンショット

<div align="center">

<img src="https://mirushin.emp0ry.com/assets/imgs/board.png?v=3.0.0" alt="MiruShin のホーム画面" width="49%">
<img src="https://mirushin.emp0ry.com/assets/imgs/player.png?v=window-rounded" alt="macOS 版 MiruShin で『呪術廻戦』を再生中" width="49%">
<img src="https://mirushin.emp0ry.com/assets/imgs/board-wide.png" alt="サイドバーに項目名を表示したデスクトップ版のホーム画面" width="100%">

</div>

<details><summary><h3>モバイル版</h3></summary>

<div align="center">

<img src="https://mirushin.emp0ry.com/assets/imgs/mobile_tmdb.png?v=3.0.0" alt="モバイル版の作品検索" width="30%">
<img src="https://mirushin.emp0ry.com/assets/imgs/mobile_detail.png?v=3.0.0" alt="モバイル版の作品詳細" width="30%">
<img src="https://mirushin.emp0ry.com/assets/imgs/mobile_player.png" alt="モバイル版のプレーヤー" width="30%">

</div>

</details>

<details>
<summary>プレーヤーと各プラットフォームの機能</summary>

- **プレーヤー** は HLS、MP4、DASH、自動再生に対応し、AniSkip のマーカーがある場合はオープニングとエンディングをスキップできます。
- **表示言語** は英語、ロシア語、日本語です。
- **Android TV** の各画面をリモコンで操作できます。
- **ピクチャ・イン・ピクチャ** と、対応環境でのネイティブプレーヤーへの引き継ぎ。
- **ゲストの操作権限**。再生、一時停止、シーク、速度変更を許可するかはホストが決めます。
- **Discord Rich Presence** を対応デスクトップ環境で利用できます。
- **iPhone のウェブプレーヤー**。「全画面」をタップすると、再生中の動画が iOS 標準プレーヤーで開きます。ブラウザと動画が対応している場合はピクチャ・イン・ピクチャも利用できます。MiruShin の操作ボタンやアプリが重ねて表示する字幕を使うには、元のページに戻ってください。
- **macOS の全画面表示**。プレーヤーの設定でカメラの切り欠きの左右まで使うことができます。[動作と検証方法](docs/macos-fullscreen.ja.md)
- **コンテンツと安全性**。成熟したテーマの作品、任意の成人向け基本情報、対応画面での要配慮画像の表示を設定できます。[コンテンツポリシー](CONTENT_POLICY.ja.md)

</details>

<details>
<summary>再生の診断</summary>

動画が一瞬止まる場合は **設定 → プレイヤー → 再生診断** を有効にします。再生を止めずに **D** キーで発生箇所を記録できます。診断中にテキスト欄以外で、Ctrl、Alt、Cmd、Shift を押さずに使ってください。長押ししても記録は 1 回だけです。プレーヤー設定の末尾にある **診断レポートを保存** で、レポートを手動で保存・共有できます。診断項目は通常の再生操作から離れた場所にあります。直近 10 分間のログだけをメモリに保持します。使用中の MPV/FVP エンジンと再生経路、再生とバッファの状態変化、コマンド、プロキシ処理時間、ローカルのチェックポイント、ドライブの動作、Flutter のフレーム処理時間を記録します。ストリーム URL、トークン、Cookie、認証情報は含みません。レポートをドライブへ自動保存することはありません。診断をオフにすると追加の監視が止まります。デコーダー、同期、シークプレビュー、復旧の設定は変わりません。一時停止の原因を特定するには記録が必要です。

</details>

## ダウンロード

ブラウザで利用するには [MiruShin Web を開く](https://mirushin.emp0ry.com/app/) を選びます。Web クライアントは別途公開しています。ファイル型アドオンでのブラウザ再生には追加ヘッダー不要で CORS に対応し、45 秒以内に取得できる 64 MiB 以下の単体 MP4 が必要です。オフライン再生やデスクトップ版の内蔵 BitTorrent エンジンを使うには対応するネイティブアプリを選んでください。

### ネイティブアプリ

[GitHub の最新リリース](https://github.com/emp0ry/MiruShin/releases/latest) からお使いの端末に合うファイルを選んでください。

| プラットフォーム | ダウンロードするファイル |
| --- | --- |
| **Android / Android TV** | `.apk` |
| **iOS** | 対応インストーラーで署名するための未署名 `.ipa`。下記のソースを追加する方法もあります。 |
| **Windows** | インストーラー `.exe`、`.msi` またはポータブル版 `.zip` |
| **macOS** | `.dmg` |
| **Linux** | `AppImage`、`.tar.gz`、`.deb` のいずれか |

> [!NOTE]
> 独立配布の Windows パッケージは未署名で、macOS アプリはアドホック署名です。このリポジトリからのみダウンロードし、インストール前にリリースページの SHA-256 と照合してください。セキュリティ警告が出たら、原因を確認してから先に進んでください。

Linux の `.deb` パッケージではデスクトップエントリが `mirushin://` リンクを登録します。AppImage のデスクトップ統合でも同じスキームを使います。ポータブル版は `.tar.gz` を展開して `./install-url-handler.sh` を実行し、削除前に `./install-url-handler.sh --remove` を実行してください。ハンドラーがそのポータブル版の実行ファイルを指している場合に限り、登録が解除されます。

Linux の安全なストレージにはロック解除済みの Secret Service セッションが必要です。最小構成の環境では MiruShin を起動する前にキーリングを設定してください。Debian パッケージは GNOME Keyring を推奨しています。Secret Service がすでに利用できる場合は既存のキーリングを使えます。

### iOS 用のインストールソース

iPhone または iPad で対応するインストーラーを設定し、下のボタンから MiruShin のソースを追加します。

<p align="center">
  <a href="https://intradeus.github.io/http-protocol-redirector/?r=altstore%3A%2F%2Fsource%3Furl%3Dhttps%3A%2F%2Fmirushin.emp0ry.com%2Fsource.json">
    <img alt="AltStore に追加" src="https://img.shields.io/badge/AltStore-Add%20Source-7E3FF2?style=for-the-badge&logoColor=white&labelColor=1f2937">
  </a>
  <a href="https://intradeus.github.io/http-protocol-redirector/?r=sidestore%3A%2F%2Fsource%3Furl%3Dhttps%3A%2F%2Fmirushin.emp0ry.com%2Fsource.json">
    <img alt="SideStore に追加" src="https://img.shields.io/badge/SideStore-Add%20Source-2D7CF0?style=for-the-badge&logoColor=white&labelColor=1f2937">
  </a>
  <a href="https://intradeus.github.io/http-protocol-redirector/?r=feather%3A%2F%2Fsource%2Fhttps%3A%2F%2Fmirushin.emp0ry.com%2Fsource.json">
    <img alt="Feather に追加" src="https://img.shields.io/badge/Feather-Add%20Source-15B8A6?style=for-the-badge&logoColor=white&labelColor=1f2937">
  </a>
  <a href="https://intradeus.github.io/http-protocol-redirector/?r=livecontainer%3A%2F%2Fsource%3Furl%3Dhttps%3A%2F%2Fmirushin.emp0ry.com%2Fsource.json">
    <img alt="LiveContainer に追加" src="https://img.shields.io/badge/LiveContainer-Add%20Source-FF6A00?style=for-the-badge&logoColor=white&labelColor=1f2937">
  </a>
</p>

手動で追加する場合は、インストーラーの **Sources → Add** に次の URL を貼り付けます。

```text
https://mirushin.emp0ry.com/source.json
```

## アドオン

Universal Addon Engine は利用者がインストールした Stremio 互換マニフェストと MiruShin Extended リソースに対応しています。独立配布のネイティブ版では Legacy Sora モジュールも有効にできます。[Sora Web](sora-web-worker/README.ja.md) では、対応モジュールをブラウザ内の隔離環境で実行し、ご自身の Cloudflare Worker を使用します。利用できるリソースと再生機能はアドオン、プラットフォーム、エディションによって異なります。[Universal Addon Engine 開発者ガイド](docs/addon-engine/README.ja.md)

### Sora Web

Worker は許可したドメインから公開ドキュメントを取得します。動画はブラウザが配信元から直接取得するため、対応形式と CORS の要件を満たす必要があります。ドメインを許可する前にサービスの利用規約を確認してください。

[アドオンを開く](https://mirushin.emp0ry.com/app/#/addons) → **Sora Web** → **Cloudflare にデプロイ**。新しいペアリングキーがコピーされます。ご自身の Cloudflare アカウントでデプロイを確定し、MiruShin に Worker のアドレスを貼り付けて **確認して接続** を押します。信頼できるモジュールを HTTPS リンクまたはクリップボードから追加します。動画サービスが Worker のリクエストを拒否した場合、**このタブで許可** を選ぶと、そのアドオンはタブを再読み込みするまで表示されたドメインから公開動画リンクを直接取得できます。サービスには利用者の IP アドレスが伝わります。

**すべてのタブで常に許可** を選ぶと、このブラウザでは再読み込み後も同じアドオンとドメインの組み合わせに対して許可が有効です。**アドオン → Sora Web → 直接接続の許可** から取り消せます。MiruShin は Sora 用の中継サーバーを運営していません。

[English guide](sora-web-worker/README.md) · [Инструкция на русском](sora-web-worker/README.ru.md) · [日本語ガイド](sora-web-worker/README.ja.md)

[![Deploy to Cloudflare](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/emp0ry/MiruShin/tree/main/sora-web-worker)

## 免責事項

MiruShin は外部サービスから作品情報や画像を取得し、動画や章の本文はホスティングしていません。配信元とアドオンは利用者が選択します。オフライン用のファイルは端末に保存されます。ビルドには公開用の API クライアント設定が含まれる場合があります。個人の認証情報は共有しないでください。

- アドオンはネットワーク通信を行う場合があります。Legacy Sora モジュールは第三者の JavaScript を実行します。信頼できる作者のアドオンだけをインストールし、各サービスの利用規約に従ってください。
- MiruShin を利用する方は、アクセスするコンテンツ、および著作権、ライセンス条件、そのほかの知的財産権を含む地域、国内、国際の適用法令の遵守について単独で責任を負います。閲覧や利用に必要な権利を必ず確認してください。
- ソフトウェアは **現状のまま**、**提供可能な範囲で** 提供し、一切の保証をしません。法律の許す最大限の範囲で、開発者は利用者の行為や提供するコンテンツ、第三者のサービスやモジュールについて責任を負いません。
- 本製品は TMDB API を利用していますが、TMDB による推奨や認定を受けていません。
- 作品詳細のギャラリー背景は [Fanart.tv](https://fanart.tv/) が提供しています。保守担当者は `FANART_TV_PUBLIC_API_KEY` で登録済みプロジェクトキーを設定できます。新着画像を早く利用したい場合は、API 連携で個人の Fanart.tv キーを追加できます。

## 法的情報

- [ライセンス](LICENSE)
- [プライバシーポリシー](PRIVACY_POLICY.ja.md)
- [法的事項](LEGAL.ja.md)

## 開発者向け情報

<details>
<summary>ソースからのビルドとプロジェクトの詳細</summary>

### 必要な環境

- Flutter の安定版。Android CI では現在の Gradle と AGP に合わせて 3.47.9 に固定しています。
- `sdk: ^3.11.4` と互換性のある Dart SDK

### ローカルで実行する

```bash
git clone https://github.com/emp0ry/MiruShin.git
cd MiruShin
flutter pub get --enforce-lockfile
cp -n .env.example .env
dart run build_runner build
flutter run
```

コード生成前に `.env` でサービスの公開設定を指定します。個人の認証情報はアプリの設定に保存してください。実行先を指定するには `flutter run -d macos`、`-d windows`、`-d linux`、`-d android` のいずれかを使います。

リリースプロファイルの選択と公開クライアントの設定については [配布と年齢確認](docs/distribution-readiness.ja.md) を参照してください。

### AniList クライアントの既定値

- モバイル版のクライアント ID は `40342`、リダイレクト先は `app://mirushin/auth`
- デスクトップ版のクライアント ID は `40343`、リダイレクト先は `http://localhost:28372/`

モバイル版では埋め込み WebView で OAuth コールバックを受け取ります。デスクトップ版では localhost で待ち受けます。

標準の AniList クライアントはリクエストキューを共有します。一定期間内のリクエスト数を余裕のある上限に抑え、サーバーが指定する待機時間（`Retry-After` / `X-RateLimit-Reset`）に従います。キャッシュの更新時は現在のアカウントで取得済みの設定を再利用します。ホーム画面のスナップショットは 5 分間有効です。ライブラリのバックグラウンド更新時も表示中の一覧とスクロール位置は維持されます。

### MyAnimeList と Shikimori の OAuth 認証

MyAnimeList と Shikimori の標準ログインには [`mirushin-auth`](mirushin-auth/README.ja.md) の Cloudflare Worker を使用します。同じ Worker が Watch with Friends の一時的な WebRTC ペアリングも処理します。共通の OAuth アプリ認証情報は Cloudflare のシークレットに保存し、リポジトリや Flutter ビルドには含めません。

セルフホストする場合は、[Worker の設定手順](mirushin-auth/README.ja.md#self-hosting)に従って、独自のドメイン、リダイレクト先、KV 名前空間、シークレットを設定します。

### プロジェクトの構成

```text
lib/
  app/        # app shell, routing, theme, localization
  core/       # shared infrastructure, constants, widgets, cache, utilities
  features/   # domain-focused feature modules
  shared/     # app-wide models and shared data structures
```

アプリリンクの公開ルートと各プラットフォームでの登録方法は [`docs/DEEP_LINKS.md`](docs/DEEP_LINKS.ja.md) を参照してください。

### 使用技術

Flutter · Riverpod · GoRouter · Dio · media_kit (mpv) & FVP · WebView Flutter · Flutter Secure Storage

</details>

## 謝辞

- [TMDB](https://www.themoviedb.org/) · メタデータと画像
- [AniList](https://anilist.co/) · プロフィール、進捗管理、交流機能
- [MyAnimeList](https://myanimelist.net/) · トラッカー同期とエクスポート
- [Shikimori](https://shikimori.io/) · トラッカー同期とロシア語の作品名
- [AniSkip](https://aniskip.com/) · オープニングとエンディングのマーカー

## ウェブ版の放送通知

AniList にログインし、**プロフィール → AniList設定** で **放送中アニメの通知** と **この端末で新着エピソードを通知** を順にオンにして通知を許可してください。iOS と iPadOS 16.4 以降では MiruShin をホーム画面に追加して、そこから開きます。最大 64 作品の次回放送を登録できます。定期的にアプリを開くと予定が更新されます。

`airing-push/wrangler.jsonc` を `airing-push/wrangler.local.jsonc` にコピーし、Worker 名とレート制限の名前空間 ID を設定します。セルフホストする場合は `airing-push/index.mjs` にサイトのオリジンを、`web/airing-client.js` に Worker の URL と VAPID 公開鍵を設定します。対応する P-256 秘密鍵は JWK 形式で Worker のシークレット `VAPID_KEY` にのみ保存し、`wrangler deploy --config airing-push/wrangler.local.jsonc` で別途デプロイしてください。

## 試験提供中の MiruShin ID

**検索とライブラリの同期** を有効にすると、検索言語、タブごとの絞り込みと並び順、AniList のタイトル言語、初期タブ、放送通知、進捗の自動更新設定が同期されます。検索語とブラウザの許可はこの端末に残ります。

サイトのストレージが利用できる場合、Web 版はこのブラウザに MiruShin ID のログイン状態を保存します。共有端末では利用後に **設定 → 連携 → MiruShin ID → アカウント管理 → サインアウト** を選んでください。プライベートウィンドウやサイトデータの消去によりログイン状態が失われる場合があります。

MiruShin ID は一部の設定を引き継ぐための任意のアカウントです。ゲストモード、トラッカー連携、Google ドライブ同期も引き続き利用できます。公開プレビュー版は Supabase Auth、Cloudflare Turnstile、メール送信用の Resend を使います。**設定 → 連携 → MiruShin ID → サインイン** を開きます。メールでの登録には **アカウントを作成**、対応ビルドでの Google ログインには **Google で続行** を選びます。新規登録にはサーバーの稼働状況と登録上限が適用されます。Google ログインとドライブへのアクセスは別々に許可します。対応サーバーでは視聴・読書位置を最大 100 件同期できます。個別の公開アドオン情報を保存してほかの端末で確認することもできます。サポートは [support@emp0ry.com](mailto:support@emp0ry.com) までご連絡ください。削除方法は [アカウント削除の手順](https://mirushin.emp0ry.com/account-deletion.html) をご覧ください。

[プレビュー版利用規約](TERMS_OF_SERVICE.ja.md) · [プライバシー](PRIVACY_POLICY.ja.md) · [コンテンツポリシー](CONTENT_POLICY.ja.md) · [脆弱性の報告](SECURITY.ja.md) · [サードパーティーに関する表記](THIRD_PARTY_NOTICES.ja.md)

## 配布プロファイル

MiruShin はトラッカーのアカウント連携と利用者が導入する配信元に対応しています。Stremio 互換アドオンと MiruShin Extended はアプリで定義した機能を使います。対応する独立配布版の Legacy Sora は、利用者の同意を得てダウンロードしたスクリプトを実行します。公式 Web 版は独立した QuickJS サンドボックスと個人の Worker を使用します。試験的なストア配布版でも通常の再生、メタデータ、ローカルライブラリを利用できます。配布経路別の機能と審査項目は [配布の準備状況](docs/distribution-readiness.ja.md) を参照してください。

## 公式サイト

[公式サイト](https://mirushin.emp0ry.com/) は [emp0ry.com/MiruShin/](https://emp0ry.com/MiruShin/) からも利用できます。サイトのソースと公開作業は非公開の emp0ry.com プロジェクトで管理しています。ネイティブ版のリリース時にダウンロード情報と iOS フィードが更新されます。Web 版は `/app/` に個別に公開します。

[プロジェクトを支援する](https://www.buymeacoffee.com/emp0ry)
