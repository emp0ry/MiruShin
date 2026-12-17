# MiruShin 認証用 Worker

[English](README.md) · [Русский](README.ru.md) · **日本語** · [ドキュメント](../docs/README.ja.md)

> 機械翻訳を併用しています。[英語の原文](README.md)

Cloudflare WorkerはMiruShinがGoogle Drive、MyAnimeList、Shikimori OAuthで使用しています。

Workerは、FlutterリポジトリのGitHub Actionsおよびリリースバイナリから共有されたOAuthアプリの認証情報を保持しています。プロバイダー認証URLを構築し、トークン交換/更新を処理し、共有されたShikimoriコールバックページを`https://auth.emp0ry.com/callback`で提供します。

## ルート

- `GET /mal/authorize`
- `POST /mal/token`
- `GET /shikimori/authorize`
- `POST /token`
- `GET /callback`
- `POST /token`と`provider=google` — デスクトップ/TVトークン交換、リフレッシュ、およびAndroid TV限られた入力デバイスの承認

### Watch with Friends のシグナリング

「Watch with Friends」の WebRTC 接続を確立する際、Worker は KV に短時間だけ保存されるホストのオファーとゲストのアンサーを仲介します。接続後、動画、ストリーム URL、再生イベント、権限は **Worker を経由しません**。これらは WebRTC のデータチャネルを使って端末間で直接やり取りされます。

- `POST /watch-party/rooms` — ホストオファーから部屋を作成する → `{ code }`
- `GET /watch-party/rooms/:code` — ホストオファーを取得する
- `POST /watch-party/rooms/:code/answer` — ゲストは答えを保存します。
- `GET /watch-party/rooms/:code/answer?wait=1` — ホストは回答を待っています（ロングポーリングタイムアウト前に誰も参加しない場合、204を返します）
- `DELETE /watch-party/rooms/:code` — レガシークリーンアップルート; 現在のクライアントはルームをTTLで期限切れにさせることを許可しています。

このアプリは非トリクルICEを使用しています：各デバイスは、STUNの候補者がSDPに埋め込まれるのを短時間待機し、その後、オファーと回答のみを送信します。レガシーなトリクル候補者のルートは、ライブドメインのワーカーに到達する前にエッジセキュリティルールによってブロックされます。

<a id="self-hosting"></a>

## セルフホスティング

`mirushin-auth` で次のコマンドを実行します。リポジトリの設定はローカルテスト用のテンプレートです。デプロイ設定は Git の追跡対象外のコピーに保存します。

```bash
npm ci
cp wrangler.jsonc wrangler.local.jsonc
```

Worker 名を指定して Cloudflare で独自ドメインを関連付けます。ローカルファイルにコールバック URL、Google クライアント ID、KV 名前空間を設定し、シークレットの設定にも同じファイルを使います。リダイレクト先を登録するときは `auth.example.org` を自分のドメインに置き換えます。アプリ、`src/index.ts`、`src/tracker-login-page.ts` のホスト名も合わせて変更します。許可するルートとレート制限を確認してから `npm run deploy` を実行します。

## アプリの認証と 401 エラー対策

`OPTIONS`と`GET /callback`を除くすべてのルートには、軽量なMiruShinアプリの証明が必要です。それがないリクエストは、KVへのアクセスまたはOAuthアップストリームコール前に`401 Unauthorized`が返されます。

- ネイティブ/API呼び出しは `x-mirushin-timestamp` と `x-mirushin-signature` ヘッダーを送信します。
- ブラウザの認証リダイレクトは、`ms_ts`と`ms_sig`のクエリパラメータと同じ証明書を送信します。
- 署名は`HMAC-SHA256(secret, unix_timestamp_seconds)`で、5分間有効です。

アプリ自体に署名用のシークレットが含まれるため、この仕組みは汎用スクリプトの実行を多少難しくするだけです。これだけでは **Worker の呼び出し枠の消費を防げません**。枠を保護するのは、Worker の実行前に適用されるCloudflare エッジルールです。

WorkerにはFlutterアプリに一致するデフォルトの証明秘密が組み込まれています。Cloudflareの秘密でそれをオーバーライドすると、アプリの定数も同時に変更する必要があります：

```bash
npx wrangler secret put APP_PROOF_SECRET --config wrangler.local.jsonc
```

## Shikimori のコールバック

Shikimoriは単一のリダイレクトURLを登録しているため、モバイルとデスクトップの両方が`GET /callback`にリダイレクトされます。

- **携帯電話**: アプリ内のWebViewがリダイレクトを検知し、ページがロードされる前に`code`を読み取ります。
- **デスクトップ**: コールバックページはブラウザをアプリのローカルリスナーである`http://localhost:28374/?code=…&state=…`に転送するため、コードが自動的にキャプチャされます（MAL/AniListと同じ体験です）。ページでは、依然としてコードを読み取り専用ボックスとして表示し、マニュアルコピーのフォールバックとして機能します。

Shikimoriで登録されたリダイレクトURLは変更されず、デスクトップではコールバックページからlocalhostへのクライアント側ホップが1つ追加されるだけです。デスクトップのポートを変更する場合は、Flutterアプリの`src/index.ts`と`AppConstants.shikimoriDesktopCallbackPort`の`SHIKIMORI_DESKTOP_CALLBACK`を同時に更新してください。

## Cloudflare のシークレット

これらを `wrangler secret put` で設定してください。`wrangler.local.jsonc` に追加しないでください。

```bash
npx wrangler secret put SHIKIMORI_CLIENT_ID --config wrangler.local.jsonc
npx wrangler secret put SHIKIMORI_CLIENT_SECRET --config wrangler.local.jsonc
npx wrangler secret put MAL_CLIENT_ID_DESKTOP --config wrangler.local.jsonc
npx wrangler secret put MAL_CLIENT_ID_MOBILE --config wrangler.local.jsonc
npx wrangler secret put MAL_CLIENT_ID_WEB --config wrangler.local.jsonc
npx wrangler secret put MAL_CLIENT_SECRET_WEB --config wrangler.local.jsonc
npx wrangler secret put GOOGLE_DESKTOP_CLIENT_SECRET --config wrangler.local.jsonc
npx wrangler secret put GOOGLE_WEB_CLIENT_SECRET --config wrangler.local.jsonc
```

MALアプリにクライアントシークレットがある場合は、それも設定してください：

```bash
npx wrangler secret put MAL_CLIENT_SECRET_DESKTOP --config wrangler.local.jsonc
npx wrangler secret put MAL_CLIENT_SECRET_MOBILE --config wrangler.local.jsonc
```

## 通常の変数

`wrangler.local.jsonc` は意図的に非秘密設定のみを保持しています：

```jsonc
"vars": {
  "SHIKIMORI_REDIRECT_URI": "https://auth.example.org/callback",
  "SHIKIMORI_USER_AGENT": "MiruShin",
  "GOOGLE_DESKTOP_CLIENT_ID": "<public desktop client id>",
  "GOOGLE_WEB_CLIENT_ID": "<public Web client id>"
}
```

Google DesktopとWebの秘密情報はCloudflareにのみ保存されます。Workerは、呼び出し元から送信されたクライアントID/秘密を無視し、Driveへのアクセスを`drive.appdata`に修正し、MiruShinが使用した正確なグランティングとリダイレクトのみを受け入れます。Android TV は一時的なWebクライアント認可セッションを開始し、そのGoogle URLをQRコードとして表示します。`/callback` は認可コードをKVに最大5分間保存します。Workerがそれを交換する前に、TVは元のPKCE検証器の所有権を証明する必要があります。リフレッシュ/アクセストークンはTLSを通過しますが、ワーカーによってログ記録または永続化されません。

## Watch with Friends の KV 名前空間

ウォッチパーティーのルートには、`WATCH_PARTY`としてバインドされたKV名前空間が必要です。一度作成し、返されたIDを`wrangler.local.jsonc`に貼り付けてください（プレースホルダーを置き換えてください）：

```bash
npx wrangler kv namespace create WATCH_PARTY --config wrangler.local.jsonc
```

```jsonc
"kv_namespaces": [{ "binding": "WATCH_PARTY", "id": "<paste-id-here>" }]
```

## サービスごとのリダイレクト先

これらのリダイレクトURLを使用してOAuthアプリを構成します：

- Shikimori は `https://auth.example.org/callback`
- AniListブラウザクライアント：`https://auth.example.org/anilist/callback`
- Google Webクライアント（ウェブブラウザおよびAndroid TV QRハンドオフ）：`https://auth.example.org/callback`
- MALデスクトップアプリ：`http://localhost:28373/token`
- MALモバイルアプリ：`app://mirushin/auth`
- MAL Webアプリ（localhost上のブラウザビルドでも使用されます）：`https://auth.example.org/callback`。MyAnimeListでWebクライアントとして登録してください。

既存のネイティブおよびデスクトップのリダイレクトが引き続き利用できるようにするため、AniListブラウザクライアントを別途登録してください。リリース時にブラウザサインインを有効にする前に、このワークアワーで`ANILIST_CLIENT_ID`と`ANILIST_CLIENT_SECRET`を設定してください。AniList のコールバックを許可してください。Flutterアプリはシステムブラウザを開き、セッションごとに検証者とポーリングを行います。AniListはブラウザクライアントに登録されたコールバックを使用します。承認リクエストは `redirect_uri` を省略します。これは、AniList が暗黙的な付与のためにそれを拒否するためです。コールバックは、フラグメントからトークンを読み取り、同じオリジンに送信する前にフラグメントをクリアします。ワーカーは、クライアントシークレットを使用してトークンを暗号化してから Durable Object に保存します。トークンは取得時に削除されるか、5分後にセッションが期限切れになったときに削除されます。ブラウザのみのCookieは、サインインを開始したブラウザにコールバックをバインドします。

Shikimoriトークンエンドポイントは、欠落したワーカー設定とアップストリームのエラーを区別します。クライアントが報告した障害ステージ、HTTPステータス、リクエストIDを使用して、障害しているサービスを特定します。ワーカーが無効なクライアント設定を報告したときに、登録されたリダイレクトURLと対応するクライアントIDと秘密を確認してください。

## コマンド

```bash
npm ci
npm test
npm run deploy
```

`npm run cf-typegen` を実行したら、コミットの前に `worker-configuration.d.ts` を確認してください。含めてよいのはバインディング名と型だけです。OAuth クライアント ID やシークレットの値を含めないでください。
