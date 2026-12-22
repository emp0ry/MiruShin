<p align="center">
  <img src="assets/icons/logo.png" alt="MiruShin ロゴ" width="180">
</p>

<h1 align="center">MiruShin</h1>
<p align="center"><strong>A New Way to Watch.</strong></p>

<p align="center"><a href="README.md">English</a> · <a href="README.ru.md">Русский</a> · <strong>日本語</strong> · <a href="docs/README.ja.md">ドキュメント</a></p>

<p align="center">
  <b>アニメ、映画、ドラマを探して、ライブラリと視聴記録をひとつに。</b>
</p>

<p align="center">
  <a href="https://github.com/emp0ry/MiruShin/releases/latest">
    <img alt="最新リリース" src="https://shieldcn.dev/github/release/emp0ry/MiruShin/stable.svg?size=xs&amp;label=Release&amp;color=8b5cf6&amp;split=true&amp;labelColor=1f2937">
  </a>
  <a href="https://github.com/emp0ry/MiruShin/releases/latest">
    <img alt="累計ダウンロード数" src="https://shieldcn.dev/github/downloads/emp0ry/MiruShin.svg?size=xs&amp;label=Downloads&amp;color=ff6d00&amp;split=true&amp;labelColor=1f2937">
  </a>
  <img alt="閲覧数" src="https://shieldcn.dev/views/repo/emp0ry/MiruShin.svg?size=xs&amp;label=Views&amp;color=2563eb&amp;split=true&amp;labelColor=1f2937">
  <a href="https://github.com/emp0ry/MiruShin/actions/workflows/verify.yml?query=branch%3Amain">
    <img alt="CI ステータス" src="https://shieldcn.dev/github/ci/emp0ry/MiruShin.svg?workflow=verify.yml&amp;branch=main&amp;size=xs&amp;color=1f2937">
  </a>
  <a href="https://www.buymeacoffee.com/emp0ry">
    <img alt="Buy Me a Coffee" src="https://shieldcn.dev/badge/Buy_Me_a_Coffee-emp0ry-FFDD00.svg?size=xs&amp;logo=buymeacoffee&amp;logoColor=111827">
  </a>
  <br>
  <img alt="対応プラットフォーム" src="https://shieldcn.dev/badge/Platforms-Android_%7C_Android_TV_%7C_iOS_%7C_Windows_%7C_macOS_%7C_Linux-111827.svg?size=xs">
  <img alt="トラッカー" src="https://shieldcn.dev/badge/Trackers-AniList_%7C_MAL_%7C_Shikimori-16A34A.svg?size=xs&amp;split=true&amp;labelColor=1f2937">
  <a href="LICENSE">
    <img alt="ライセンス GPL-3.0" src="https://shieldcn.dev/badge/License-GPL--3.0-8b5cf6.svg?size=xs&amp;split=true&amp;labelColor=1f2937">
  </a>
</p>

<p align="center">
<a href="https://mirushin.emp0ry.com/app/">MiruShin Web を開く</a> ·
<a href="https://github.com/emp0ry/MiruShin/releases/latest">お使いの端末向けにダウンロード</a> ·
<a href="https://mirushin.emp0ry.com/">公式サイト</a>
</p>

Universal Addon Engine は利用者がインストールした Stremio 互換マニフェストと MiruShin Extended リソースに対応しています。独立配布のネイティブ版では Legacy Sora モジュールも有効にできます。[Sora Web](sora-web-worker/README.ja.md) では、対応モジュールをブラウザ内の隔離環境で実行し、ご自身の Cloudflare Worker を使用します。利用できるリソースと再生機能はアドオン、プラットフォーム、エディションによって異なります。[Universal Addon Engine 開発者ガイド](docs/addon-engine/README.ja.md)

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

## 主な機能

| | |
| --- | --- |
| 🔥 **作品を探す** | 話題作、人気作、条件で絞り込んだ作品を閲覧できます。TMDB と AniList のカタログはいつでも切り替えられます。 |
| 📚 **ライブラリ** | 自分のライブラリを作り、AniList、MyAnimeList、Shikimori と同期できます。進捗をまとめて確認し、前回の続きから視聴できます。 |
| ☁️ **Google ドライブ同期** | 引き継ぎ可能な設定、進捗、対応するアドオンのリンクをバックアップできます。ライブラリ全体の同期は任意です。 |
| ▶️ **視聴** | HLS、MP4、DASH に対応。画質、音声、字幕を選択でき、次のエピソードも自動再生できます。 |
| 👥 **一緒に視聴** | Watch with Friends でルームを作り、招待コードや QR コードを使って端末間で再生を直接同期できます。 |
| 📥 **オフライン** | 視聴画面でエピソードをダウンロードし、後でライブラリのダウンロード済みタブから再生できます。 |
| ⏭️ **自動スキップ** | AniSkip のマーカーに合わせてオープニングとエンディングを自動でスキップできます。 |
| 👤 **プロフィール** | AniList のアクティビティ、お気に入り、フィード、統計、レビューを確認できます。「設定 → エクスポート」では、選択中のローカルライブラリからオフラインで MAL XML と Shikimori JSON を書き出せます。 |
| 🎨 **カスタマイズ** | 英語、ロシア語、日本語の表示に対応。テーマやアクセントカラーを選べ、スマートフォン、パソコン、テレビに合った画面で使えます。 |

### 再生の診断

動画が一瞬止まる場合は **設定 → プレイヤー → 再生診断** を有効にします。再生を止めずに **D** キーで発生箇所を記録できます。診断中にテキスト欄以外で、Ctrl、Alt、Cmd、Shift を押さずに使ってください。長押ししても記録は 1 回だけです。プレーヤー設定の末尾にある **診断レポートを保存** で、レポートを手動で保存・共有できます。診断項目は通常の再生操作から離れた場所にあります。直近 10 分間のログだけをメモリに保持します。使用中の MPV/FVP エンジンと再生経路、再生とバッファの状態変化、コマンド、プロキシ処理時間、ローカルのチェックポイント、ドライブの動作、Flutter のフレーム処理時間を記録します。ストリーム URL、トークン、Cookie、認証情報は含みません。レポートをドライブへ自動保存することはありません。診断をオフにすると追加の監視が止まります。デコーダー、同期、シークプレビュー、復旧の設定は変わりません。一時停止の原因を特定するには記録が必要です。

オフラインのエクスポートには、トラッカーへの送信前でも確定したローカル編集が含まれます。送信先 ID が未確認の項目、対応が曖昧な項目、削除済みの項目は除外し、結果を報告します。MAL XML は一部だけ分かっている開始日と終了日、およびマンガの巻数の進捗を保持します。Shikimori JSON は MAL ID から推測せず、実際の Shikimori ID を使用します。インポーターが対応する項目だけを書き出すため、日付は含まれません。

**そのほかの機能**

- 📺 **Android TV** の各画面をリモコンで操作できます。
- 🖼️ **ピクチャ・イン・ピクチャ** と、対応環境でのネイティブプレーヤーへの引き継ぎ。
- 🔐 **ゲストの操作権限**。再生、一時停止、シーク、速度変更を許可するかはホストが決めます。
- 🎮 **Discord Rich Presence** を対応デスクトップ環境で利用できます。
- 📱 **iPhone のウェブプレーヤー**。「全画面」をタップすると、再生中の動画が iOS 標準プレーヤーで開きます。ブラウザと動画が対応している場合はピクチャ・イン・ピクチャも利用できます。MiruShin の操作ボタンやアプリが重ねて表示する字幕を使うには、元のページに戻ってください。
- 🖥️ **macOS の全画面表示**。プレーヤーの設定でカメラの切り欠きの左右まで使うことができます。[動作と検証方法](docs/macos-fullscreen.ja.md)
- 🔄 **トラッカー同期** は AniList、MyAnimeList、Shikimori に対応しています。
- 🔐 **アカウント別のワークスペース**。AniList アカウントを切り替えると、ローカルライブラリと MAL、Shikimori の連携先も切り替わります。
- 📥 **他サイトのリストを読み込む**には、「ライブラリ → ファイルからリストを読み込む」で MyAnimeList XML（.xml、.xml.gz）または Shikimori JSON（.json）を選びます。作品 ID を AniList で照合し、Shikimori 形式の場合は Shikimori でも確認します。各サービスへのログインは不要です。プレビューで確認した新しい作品だけを追加します。照合できない作品はスキップし、登録済みの進捗は変更しません。
- 📤 **エクスポート** は MyAnimeList XML と Shikimori JSON に対応しています。
- 🧩 **アドオン** をマニフェスト URL から追加して配信元を検索できます。
- **コンテンツと安全性**。成熟したテーマの作品、任意の成人向け基本情報、対応画面での要配慮画像の表示を設定できます。[コンテンツポリシー](CONTENT_POLICY.ja.md)

## ダウンロード

ブラウザで利用するには [MiruShin Web を開く](https://mirushin.emp0ry.com/app/) を選びます。Web クライアントは別途公開しています。ファイル型アドオンでのブラウザ再生には追加ヘッダー不要で CORS に対応し、45 秒以内に取得できる 64 MiB 以下の単体 MP4 が必要です。オフライン再生やデスクトップ版の内蔵 BitTorrent エンジンを使うには対応するネイティブアプリを選んでください。

### Sora Web

[アドオンを開く](https://mirushin.emp0ry.com/app/#/addons) → **⋯** → **Sora Web** → **Cloudflare にデプロイ**。新しいペアリングキーがコピーされます。ご自身の Cloudflare アカウントでデプロイを確定し、MiruShin に Worker のアドレスを貼り付けて **確認して接続** を押します。信頼できるモジュールを HTTPS リンクまたはクリップボードから追加します。Worker は許可したドメインから公開文書を取得します。動画サービスが Worker のリクエストを拒否した場合、**このタブで許可** を選ぶと、そのアドオンはタブを再読み込みするまで表示されたドメインから公開動画リンクを直接取得できます。サービスには利用者の IP アドレスが伝わります。

**すべてのタブで常に許可** を選ぶと、このブラウザでは再読み込み後も同じアドオンとドメインの組み合わせに対して許可が有効です。**アドオン → Sora Web → 直接接続の許可** から取り消せます。動画は対応する配信元から直接再生します。MiruShin は Sora 用の中継サーバーを運営していません。

[English guide](sora-web-worker/README.md) · [Инструкция на русском](sora-web-worker/README.ru.md) · [日本語ガイド](sora-web-worker/README.ja.md)

[![Deploy to Cloudflare](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/emp0ry/MiruShin/tree/main/sora-web-worker)

### ネイティブアプリ

[GitHub リリース](https://github.com/emp0ry/MiruShin/releases/latest) には 5 つのプラットフォーム向けに 9 個のファイルがあります。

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

### iOS でのワンタップインストール

MiruShin は **AltStore**、**SideStore**、**Feather**、**LiveContainer** に対応しています。`.ipa` をインストールすると今後の更新を自動で受け取れます。**iPhone または iPad** でインストーラーを設定してから、対応するボタンをタップしてください。

<p align="center">
  <a href="https://intradeus.github.io/http-protocol-redirector/?r=altstore%3A%2F%2Fsource%3Furl%3Dhttps%3A%2F%2Fmirushin.emp0ry.com%2Fsource.json">
    <img alt="AltStore に追加" src="https://shieldcn.dev/badge/AltStore-Add_Source-7E3FF2.svg?size=sm&amp;split=true&amp;labelColor=1f2937">
  </a>
  <a href="https://intradeus.github.io/http-protocol-redirector/?r=sidestore%3A%2F%2Fsource%3Furl%3Dhttps%3A%2F%2Fmirushin.emp0ry.com%2Fsource.json">
    <img alt="SideStore に追加" src="https://shieldcn.dev/badge/SideStore-Add_Source-2D7CF0.svg?size=sm&amp;split=true&amp;labelColor=1f2937">
  </a>
  <a href="https://intradeus.github.io/http-protocol-redirector/?r=feather%3A%2F%2Fsource%2Fhttps%3A%2F%2Fmirushin.emp0ry.com%2Fsource.json">
    <img alt="Feather に追加" src="https://shieldcn.dev/badge/Feather-Add_Source-15B8A6.svg?size=sm&amp;split=true&amp;labelColor=1f2937">
  </a>
  <a href="https://intradeus.github.io/http-protocol-redirector/?r=livecontainer%3A%2F%2Fsource%3Furl%3Dhttps%3A%2F%2Fmirushin.emp0ry.com%2Fsource.json">
    <img alt="LiveContainer に追加" src="https://shieldcn.dev/badge/LiveContainer-Add_Source-FF6A00.svg?size=sm&amp;split=true&amp;labelColor=1f2937">
  </a>
</p>

手動で追加する場合は、インストーラーの **Sources → Add** に次の URL を貼り付けます。

```text
https://mirushin.emp0ry.com/source.json
```

## はじめに

アプリをインストールして起動すると、利用できるカタログを閲覧できます。ビルドに TMDB の公開認証情報が含まれない場合は、「設定 → API 連携」でご自身の TMDB Read Access Token を入力してください。

任意の連携と機能

- **AniList、MyAnimeList、Shikimori へのログイン** でライブラリの状態と進捗を同期できます。AniList にログインするとプロフィール、交流機能、エクスポート、AniList カタログも使えます。
- 「設定 → ライブラリログ」で **ライブラリの同期元を選択** します。初期設定は AniList です。変更は選択したカタログからだけ取り込み、端末での編集は接続中の全カタログに送信します。障害が起きても同期元は自動で切り替わりません。ドライブでライブラリ全体を同期していない場合は、選択したカタログの変更を自動で反映し、未送信の新しいローカル編集は保持します。一覧を更新するにはライブラリで下に引くか、更新ボタンを押します。
- **視聴用モジュールの追加**。**アドオン** を開き、信頼できるモジュールのマニフェスト URL を貼り付け、インストールして有効にします。
- 設定またはプレーヤーから **一緒に視聴** を開始します。ホストが有効期限の短いルームコードまたは QR コードを作成し、ゲストが各自の端末で参加すると再生操作が同期されます。
- **Google ドライブ同期** を有効にすると、再生位置、配信元の選択、引き継ぎ可能な設定を同期できます。3.2.0 以降、新しく送る設定とアカウント情報には非公開の認証情報を含めません。選択したプロファイルの ID、外観、言語、フィルター、読む方向、プレーヤー設定を含むことがあります。対象となるアドオンの公開ルートリンクはローカルのコードなしで移行できます。ログインと非公開の配信元の設定は端末ごとに行ってください。各同期履歴は 1 つの Google アカウントに紐付きます。
- 「設定 → Google ドライブ同期」の **ライブラリ全体の同期** は、更新後も初期状態でオフです。このスイッチは端末ごとに設定し、ドライブ経由で同期されません。ローカルライブラリ全体の復元や同期にはオンにします。オフの間も既存のバックアップと未送信の変更は保持されます。クラウドにしか残っていない古い再生位置を取り込むには、一時的にこの設定をオンにします。更新した端末は手元の再生位置を自動で軽量形式で送信します。ローカルライブラリのない新しい端末では、選択したカタログが利用可能になり次第使用します。
- 3.1.1 以前のバックアップにはトラッカーのセッション、独自のクライアントシークレット、提供元の認証情報、リレー設定、オフラインのアドオンファイルが残っている場合があります。機密情報として扱い、漏えいした認証情報は発行元で取り消してください。接続を解除してもバックアップは残ります。非公開版 3.2.0 はインポート時に保存済みのトラッカー認証情報と Cookie を無視し、以前のドライブのデータを適用前に絞り込みます。ダウンロード一覧で移行されるのはカタログへの参照と話数または章番号だけです。移行先でメディアを再ダウンロードしてください。
- **接続を解除** はこの端末のドライブ同期だけを解除し、バックアップを残します。**アカウントを削除** はドライブ内の MiruShin 専用データを削除してから端末の連携を解除します。Google アカウントとローカルライブラリは削除しません。

> [!TIP]
> 左上のロゴを押すと TMDB と AniList を切り替えられます。コンパクト表示では **その他** から切り替えます。

## プロジェクトを支援する

MiruShin を気に入っていただけたら、コーヒー 1 杯分の支援をお願いします。☕

<a href="https://www.buymeacoffee.com/emp0ry" target="_blank">
  <img src="https://shieldcn.dev/badge/Buy_Me_A_Coffee-FFDD00.svg?size=sm&amp;logo=buymeacoffee&amp;logoColor=111827" alt="Buy Me A Coffee" />
</a>

## 免責事項

> [!IMPORTANT]
> **MiruShin はメディアプレーヤーと操作画面を提供します。コンテンツのホスティング、アップロード、配信、提供は行わず、配信元、カタログ、モジュールも内蔵していません。オフライン用ファイルは利用者が自分で設定した配信元からダウンロードを選んだ場合のみ端末に保存します。**

- MiruShin にはメディアファイル、配信元へのリンク、アドオンのマニフェスト、非公開の API 認証情報は付属しません。メタデータは外部カタログから取得します。アドオンと配信元は利用者が用意します。提供元が承認した公開クライアント設定をビルドに含める場合があります。
- 視聴には **利用者** が選んだコンテンツ、サービス、モジュールのみを使用します。開発者（`emp0ry`）はこれらの配信元を提供・推奨しません。
- アドオンは第三者が作成・保守するコードで、通信を行う場合があります。**信頼できる作者のモジュールだけをインストールしてください。** 内容や動作の責任は作者にあり、MiruShin と `emp0ry` は責任を負いません。
- MiruShin を利用する方は、アクセスするコンテンツ、および著作権、ライセンス条件、そのほかの知的財産権を含む地域、国内、国際の適用法令の遵守について単独で責任を負います。閲覧や利用に必要な権利を必ず確認してください。
- ソフトウェアは **現状のまま**、**提供可能な範囲で** 提供し、一切の保証をしません。法律の許す最大限の範囲で、開発者は利用者の行為や提供するコンテンツ、第三者のサービスやモジュールについて責任を負いません。
- 本製品は TMDB API を利用していますが、TMDB による推奨や認定を受けていません。
- 作品詳細のギャラリー背景は [Fanart.tv](https://fanart.tv/) が提供しています。保守担当者は `FANART_TV_PUBLIC_API_KEY` で登録済みプロジェクトキーを設定できます。新着画像を早く利用したい場合は、API 連携で個人の Fanart.tv キーを追加できます。

詳しくは [法的事項](LEGAL.ja.md) をご覧ください。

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

- [TMDB](https://www.themoviedb.org/) — メタデータと画像
- [AniList](https://anilist.co/) — プロフィール、進捗管理、交流機能
- [MyAnimeList](https://myanimelist.net/) — トラッカー同期とエクスポート
- [Shikimori](https://shikimori.io/) — トラッカー同期とロシア語の作品名
- [AniSkip](https://aniskip.com/) — オープニングとエンディングのマーカー

## AniList 通知と放送通知

**プロフィール → AniList設定 → 通知** で端末ごとにイベントを選択できます。放送通知は別に設定できます。未接続の Android、iOS、macOS ではアプリに戻ったときと使用中の5分ごとに確認します。バックグラウンドで受信する場合は **通知 → Web Push** でブラウザ通知を許可します。iPhone と iPad では通知ページをホーム画面に追加し、そこから開いてください。その他のイベントの[バックグラウンド Web Push](airing-push/README.ja.md) には個人用 Worker と専用の AniList シークレットが必要です。通知一覧のフィルターは表示だけを変更します。

ウェブ通知には[自分の Cloudflare Worker](airing-push/README.ja.md) が必要です。**プロフィール → AniList設定 → Web Push → 新しい Worker を設定 → Cloudflare にデプロイ** を開き、コピーされたキーを Cloudflare の **PAIRING_KEY** に貼り付けます。デプロイした Worker のアドレスを MiruShin に入力して **確認して接続** を選びます。

接続を移すには **設定 → 接続 → MiruShin ID → 接続情報の暗号化 → Web Push** を選び、暗号化して保存するか自動同期を有効にします。別のブラウザでサインインして復旧キーを入力し、Web Push を復元します。移行するのは Worker のアドレスとペアリングキーのみです。確定する前にアドレスを確認し、ブラウザごとに放送通知を有効にしてください。

AniList にログインし、**プロフィール → AniList設定** で **放送中アニメの通知** と **この端末のプッシュ通知** を順にオンにして通知を許可してください。iOS と iPadOS 16.4 以降では MiruShin をホーム画面に追加して、そこから開きます。最大 64 作品の次回放送を登録できます。定期的にアプリを開くと予定が更新されます。

Windows、Android、Linux では、Web Push 対応ブラウザやインストールしたウェブアプリで通知を有効にできます。単独の通知では MiruShin のアイコンと一緒にポスターが表示されることがあります。複数の作品をまとめた通知ではアイコンのみを使います。表示はブラウザと OS によって異なります。

## 試験提供中の MiruShin ID

**検索とライブラリの同期** を有効にすると、検索言語、タブごとの絞り込みと並び順、AniList のタイトル言語、初期タブ、放送通知、進捗の自動更新設定が同期されます。検索語とブラウザの許可はこの端末に残ります。

サイトのストレージが利用できる場合、Web 版はこのブラウザに MiruShin ID のログイン状態を保存します。共有端末では利用後に **設定 → 連携 → MiruShin ID → アカウント管理 → サインアウト** を選んでください。プライベートウィンドウやサイトデータの消去によりログイン状態が失われる場合があります。

MiruShin ID は一部の設定を引き継ぐための任意のアカウントです。ゲストモード、トラッカー連携、Google ドライブ同期も引き続き利用できます。公開プレビュー版は Supabase Auth、Cloudflare Turnstile、メール送信用の Resend を使います。**設定 → 連携 → MiruShin ID → サインイン** を開きます。メールでの登録には **アカウントを作成**、対応ビルドでの Google ログインには **Google で続行** を選びます。新規登録にはサーバーの稼働状況と登録上限が適用されます。Google ログインとドライブへのアクセスは別々に許可します。対応サーバーでは視聴・読書位置を最大 100 件同期できます。個別の公開アドオン情報を保存してほかの端末で確認することもできます。サポートは [support@emp0ry.com](mailto:support@emp0ry.com) までご連絡ください。削除方法は [アカウント削除の手順](https://mirushin.emp0ry.com/account-deletion.html) をご覧ください。

[プレビュー版利用規約](TERMS_OF_SERVICE.ja.md) · [プライバシー](PRIVACY_POLICY.ja.md) · [コンテンツポリシー](CONTENT_POLICY.ja.md) · [脆弱性の報告](SECURITY.ja.md) · [サードパーティーに関する表記](THIRD_PARTY_NOTICES.ja.md)

## 配布プロファイル

MiruShin はトラッカーのアカウント連携と利用者が導入する配信元に対応しています。Stremio 互換アドオンと MiruShin Extended はアプリで定義した機能を使います。対応する独立配布版の Legacy Sora は、利用者の同意を得てダウンロードしたスクリプトを実行します。公式 Web 版は独立した QuickJS サンドボックスと個人の Worker を使用します。試験的なストア配布版でも通常の再生、メタデータ、ローカルライブラリを利用できます。配布経路別の機能と審査項目は [配布の準備状況](docs/distribution-readiness.ja.md) を参照してください。

## 公式サイト

[公式サイト](https://mirushin.emp0ry.com/) は [emp0ry.com/MiruShin/](https://emp0ry.com/MiruShin/) からも利用できます。サイトのソースと公開作業は非公開の emp0ry.com プロジェクトで管理しています。ネイティブ版のリリース時にダウンロード情報と iOS フィードが更新されます。Web 版は `/app/` に個別に公開します。
