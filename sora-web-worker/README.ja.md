# 自分の Worker で Sora Web を使う

[English](README.md) · [Русский](README.ru.md) · **日本語**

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
- 許可ドメインを変更したら再デプロイし、接続テストを行います。Git から再デプロイする際は自分の `wrangler.jsonc` の設定を確認してください。キーは Git に保存しないでください。

## プライバシーと制限

モジュールはブラウザ内の QuickJS で隔離して実行されます。公開文書は **ブラウザ → 自分の Worker → 許可したサイト** の経路で取得します。MiruShin サーバーによる中継はありません。通常のアプリ配信やカタログ・アカウントの通信は別です。Worker は URL と検索語を受け取ります。モジュールが作品情報を許可先に送る場合があるため、信頼できるものだけ追加してください。Cloudflare の利用量と費用はご自身のアカウントに帰属します。

HTTPS GET で公開された UTF-8 文書のみ利用できます。応答は最大 2 MiB、各操作は最大 12 リクエストです。認証、Cookie、リダイレクト、POST、独自ヘッダー、DOM は非対応です。動画は配信元から直接再生するため、ブラウザで対応する形式と CORS 設定が必要です。

接続できない場合はアドレス、キー、端末の時刻、許可ドメインを確認します。**切断** でこのブラウザの接続情報を削除できます。インストール済みのモジュールは残ります。キーを紛失した場合はアプリで新しいキーを生成し、既存 Worker の Secret を更新して各ブラウザを再接続してください。Worker 自体は Cloudflare で削除できます。

## 検索できない場合

同時に実行されるモジュールは最大 6 件です。残りは順番を待ちます。30 秒の制限時間は実行開始時から計測されます。キューが満杯の場合は、検索が終わってから再試行してください。

エラーにドメイン名が表示された場合は、信頼できることを確認してから正確なホスト名を `ALLOWED_HOSTS` に追加してください。Cloudflare で変更をデプロイし、接続を再確認してください。ドメインを追加しても POST は使えません。検索に POST が必要な場合は GET に対応したモジュールをお使いください。
