# 自分の Worker で Sora Web を使う

[English](README.md) · [Русский](README.ru.md) · **日本語** · [ドキュメント](../docs/README.ja.md)

[MiruShin Web のアドオン](https://mirushin.emp0ry.com/app/#/addons)で **Sora Web → Cloudflare にデプロイ** を選択します。キーが生成・コピーされ、Cloudflare の設定画面が開きます。MiruShin のタブも開いたままにしてください。

1. 自分の Cloudflare アカウントにログインします。案内が表示されたら GitHub を接続し、自分のプロジェクトを作成します。初回は workers.dev サブドメインを選択してください。
2. **PAIRING_KEY** にコピーした 64 文字のキーを貼り付けます。コピーが失敗した場合はアプリのキー欄にあるコピーアイコンを使ってください。Cloudflare の API トークンは不要です。
3. デモでは **ALLOWED_HOSTS** を `raw.githubusercontent.com` に設定します。実際のアドオンでは JSON、スクリプト、API に必要な信頼できるホスト名を `raw.githubusercontent.com,api.example.org` のようにカンマで区切って追加します。パス、ポート、ワイルドカードは使えません。
4. **Deploy** を確定します。入力欄がなかった場合、**Workers & Pages → 自分の Worker → Settings → Variables and Secrets** で `PAIRING_KEY` を **Secret**、`ALLOWED_HOSTS` を **Text** として保存し、変更をデプロイします。
5. `https://mirushin-sora.your-name.workers.dev` の形式のアドレスを MiruShin の **Worker のアドレス** に貼り付け、**確認して接続** を押します。許可したドメインが表示されます。

設定画面が開かない場合はアプリでキーを生成してから次のボタンを使います。

[![Cloudflare にデプロイ](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/emp0ry/MiruShin/tree/main/sora-web-worker)

## インストールの確認

アドオンの追加画面に次のリンクを貼り付けてプレビューします。

```text
https://raw.githubusercontent.com/emp0ry/MiruShin/main/sora-web-worker/example/demo.json
```

**Sora Web Demo** と表示されたらマニフェストとスクリプトの取得に成功しています。キャンセルするか、警告を確認して追加してください。デモは検索結果や動画を提供しません。

- 自分のモジュールは HTTPS の JSON リンクまたは GitHub のファイルリンクで追加できます。`manifest.json` の場合は Legacy Sora 形式を選びます。
- UTF-8 の `.json` と `.js` を一緒にコピーし、追加画面で ⌘V または Ctrl+V を押します。ブラウザがテキストしか渡せない場合は **.json と .js を選択** で両方を選びます。

## アドオンが要求したドメインを許可する

1. エラーが出たタブで **アドオン → Sora Web → アドオンが要求したドメイン** を開きます。別の配信候補が見つかった場合も、未許可のホスト名を最大 16 件表示します。タブを再読み込みすると消えます。
2. アドオン作者の説明と照合し、必要なホスト名だけをコピーします。許可したホストには有効なアドオンすべてが接続できます。
3. Cloudflare で **Workers & Pages → 自分の Worker → Settings → Variables and Secrets** を開きます。テキスト変数 `ALLOWED_HOSTS` の既存の値を残し、カンマで区切って正確なホスト名を追加します。架空の例は `api.example.org,player.example.org` です。スキーム、パス、ポート、ワイルドカード、トークンは含めません。
4. **Deploy** で反映し、**Sora Web → 接続をテスト** で許可リストを確認してから再試行します。キーの変更は不要です。Git からデプロイする場合は自分の `wrangler.jsonc` にもリストを保存します。キーは Git に保存しません。

POST には個別の許可が必要です。読み取り専用の正確な URL とフォームの種類をアドオン作者に確認し、下の **カタログの POST** を参照してください。MiruShin が自動で許可を追加することはありません。許可済みでも配信元が HTTP 403 を返すことがあります。

## プライバシーと制限

モジュールはブラウザ内の QuickJS で隔離して実行されます。公開文書は **ブラウザ → 自分の Worker → 許可したサイト** の経路で取得します。MiruShin サーバーによる中継はありません。通常のアプリ配信やカタログ・アカウントの通信は別です。Worker は URL と検索語を受け取ります。モジュールが作品情報を許可先に送る場合があるため、信頼できるものだけ追加してください。Cloudflare の利用量と費用はご自身のアカウントに帰属します。

HTTPS GET で公開された UTF-8 文書のみ利用できます。応答は最大 2 MiB、各操作は最大 12 リクエストです。認証、Cookie、リダイレクト、独自ヘッダー、DOM は非対応です。動画は配信元から直接再生するため、ブラウザで対応する形式と CORS 設定が必要です。

動画サービスが Worker からの取得を拒否し、アドオンが他の候補を返さなかった場合、**このタブで許可** を選ぶと、表示されたアドオンがそのドメインから動画リンクを直接取得できます。サイトには IP アドレスが伝わります。ブラウザは CORS を確認し、HTTPS GET で公開 JSON のみを読み込みます。Cookie、ペアリングキー、リファラー、アドオン指定のヘッダーは送信しません。POST は引き続き Worker を経由します。タブの再読み込みで許可を解除できます。拒否するにはキャンセルを選んでください。

MiruShin はアドオンが返す別の候補も試します。タブ内で最大 30 分間、同じアドオンのエピソード一覧にあった元の動画 URL と照合できます。再生できない場合は **再試行** または **ソースを探す** から別の候補を選べます。

接続できない場合はアドレス、キー、端末の時刻、許可ドメインを確認します。**切断** でこのブラウザの接続情報を削除できます。インストール済みのモジュールは残ります。キーを紛失した場合はアプリで新しいキーを生成し、既存 Worker の Secret を更新して各ブラウザを再接続してください。Worker 自体は Cloudflare で削除できます。

## 検索できない場合

同時に実行されるモジュールは最大 6 件です。残りは順番を待ちます。30 秒の制限時間は実行開始時から計測されます。キューが満杯の場合は、検索が終わってから再試行してください。

## カタログの POST

Worker を更新し、Cloudflare の `ALLOWED_HOSTS` にホスト名を追加します。テキスト変数 `POST_RULES` に URL ごとの許可設定を保存してデプロイし、接続を再確認します。検索語を `name` で送る場合の例です。

```json
{"https://api.example.org/v1/search":"name"}
```

パスとクエリを含めて URL が完全に一致する必要があります。`search` は `story`、`do=search`、`subaction=search`、`playlist` は数値の `id`、`series` はエピソードや配信元の照会に対応します。GraphQL では `search` または `releaseAllSafe` と、確認したクエリの SHA-256 ハッシュ（改行は LF、前後の空白を削除、UTF-8）をオブジェクトで指定します。アカウント操作や書き込み先を許可しないでください。本文は 4096 文字、署名対象は 8192 バイトまでです。`POST_RULES` を削除すると POST が無効になります。

エピソードの動画リンクを署名付きフォームで取得する場合は、`POST_RULES` で正確な HTTPS URL に `signedPlayer` を指定します。信頼できる読み取り専用の URL に限って許可してください。Worker は項目、ホスト名、署名の形式を確認し、配信元が署名を検証します。通常の 12 件に加え、同じ確認済みの URL に最大 12 件のフォームを送信できます。再生リンクの取得時間は合計 30 秒までです。
