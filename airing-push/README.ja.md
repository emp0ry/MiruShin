# MiruShin Web Push

[English](README.md) · [Русский](README.ru.md) · **日本語**

[MiruShin Web](https://mirushin.emp0ry.com/app/) の放送通知には自分の Cloudflare Worker を使います。1 つの Worker に複数のブラウザを接続できます。購読と予定はブラウザごとに管理されます。以前の共有サービスを使っていた場合は再設定してください。ネイティブアプリの通知とカレンダーは独立して動作します。

## 接続方法

1. **プロフィール → AniList設定 → Web Push → 新しい Worker を設定 → Cloudflare にデプロイ** を開きます。MiruShin が 64 文字のキーを作成してコピーします。タブを開いたままキーをパスワードマネージャーに保存します。サービスごとに別のキーを使ってください。
2. 自分の Cloudflare アカウントにサインインし、必要なら workers.dev のサブドメインを選び、GitHub と連携します。**PAIRING_KEY** にコピーしたキーを貼り付けてデプロイします。入力欄がない場合は Worker の **Settings → Variables and Secrets** で **PAIRING_KEY** をシークレットとして追加し、変更を反映します。Cloudflare の API トークンは MiruShin に入力しないでください。
3. `https://mirushin-web-push.your-name.workers.dev` のようなパスのない Worker アドレスを MiruShin に貼り付け、**確認して接続** を選びます。
4. AniList設定で **放送中アニメの通知** をオンにして保存します。**この端末のプッシュ通知** をオンにして通知を許可します。iOS と iPadOS ではホーム画面に追加したアプリを開きます。定期的に MiruShin を開くと、31 日以内の最大 64 作品の次回放送予定が更新されます。

新しいタブがブロックされた場合は、キーをコピーしてから次のボタンを使います。

[![Deploy to Cloudflare](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/emp0ry/MiruShin/tree/main/airing-push)

## iPhone・iPadアプリの通知

**プロフィール → AniList設定 → 通知** で **通知を許可** をタップし、**テスト通知を送信** で確認します。MiruShinだけで設定できます。以前に通知を拒否した場合は **iOSの設定を開く** をタップしてください。

**放送中アニメの通知** をオンにすると、アプリを閉じていても予定されているエピソードの通知はiOSから届きます。その他のAniList通知は **イベントを選択** で指定します。アプリ使用中は5分ごと、再開時とiOSがバックグラウンド更新を許可したときにも確認するため、通知が遅れる場合があります。既存のWeb Push接続は同名の項目を展開して管理できます。重複するイベントは解除してください。

## Android、macOS アプリから接続する

1. **プロフィール → AniList設定 → 通知 → Web Push** で個人用の Web Push 接続ファイルを読み込むか、Worker のアドレスとペアリングキーを入力して接続を確認します。古い Worker は先に更新してください。
2. **通知ページを開く** を選び、ブラウザで通知を許可します。
3. MiruShin に戻って接続を確認します。**テスト通知を送信** は AniList トークンなしで使えます。アプリが閉じていてもブラウザが新着通知を表示します。通知をタップし **MiruShin を開く** を選ぶと通知一覧が表示されます。アイコンとサイトデータを保持してください。
4. 下記の手順で **ANILIST_TOKEN** を設定し、アプリでイベントを選びます。接続中の通知一覧は Worker が確認し、放送通知は引き続き端末が管理します。登録を更新するため31日以内にアプリを開いてください。

ブラウザのプロファイルごとに、同じ Worker で利用できるアプリの接続は1件です。置き換えると前の購読は解除されます。停止するにはアプリで接続を解除し、ブラウザの通知許可を取り消してください。

## 任意の AniList イベント

1. 個人用 Worker をこのバージョンに更新します。放送通知のみならこの手順は不要です。自分が管理する Worker とペアリングキーだけを使ってください。
2. 同じアカウントで専用の [AniList OAuth アクセストークン](https://docs.anilist.co/guide/auth/) を取得します。アカウントへの広範なアクセス権があるため、Worker の **Settings → Variables and Secrets** で **ANILIST_TOKEN** というシークレットとして追加し、デプロイしてください。コードやペアリングキーには含めないでください。MiruShin はログイン用トークンを Worker に送信しません。
3. **この端末のプッシュ通知** をオンにし、通知設定の **イベントを選択** で必要な項目を選び、適用します。Worker はアプリを閉じた後も10分ごとに確認し、新着を1件にまとめて通知します。対象は設定後に AniList の通知一覧に届いたイベントだけです。

放送通知を残して確認を停止するには、すべて解除して適用します。不要になった場合は Cloudflare からシークレットを削除し、AniList でトークンを取り消してください。期限切れの場合は新しいトークンに更新します。

## 他の端末と接続解除

接続を移すには **設定 → 接続 → MiruShin ID → 接続情報の暗号化 → Web Push** を選び、暗号化して保存するか自動同期を有効にします。別のブラウザでサインインして復旧キーを入力し、Web Push を復元します。移行するのは Worker のアドレスとペアリングキーのみです。確定する前にアドレスを確認し、ブラウザごとに放送通知を有効にしてください。

他の端末でも同じアドレスとキーを使います。UTF-8 の TXT ファイルからも読み込めます。`MiruShin Web Push`、`Worker address`、URL、`Pairing key`、キーを順に 1 行ずつ書き、ファイルを公開しないでください。端末ごとに接続を確認し、通知を許可します。キーを変更するにはシークレットを更新して各端末の接続設定を変更します。

通知をオフにしても接続は残ります。接続を解除すると、この端末の設定を消去し、Worker に予定と署名鍵の削除を求めます。全端末での利用を終了するには Cloudflare で Web Push Worker を削除します。

## 仕組み

ブラウザはペアリングキーでリクエストに署名します。Worker は署名を検証し、通知の送信先を受け取る前に同じキーを持つことを証明します。SQLite を使う Durable Object がブラウザ別の VAPID 鍵を生成し、予定時刻に空のプッシュ信号を送信します。作品名と話数、ポスター URL はブラウザに保存します。ブラウザが AniList から画像を取得する場合があります。[プライバシーポリシー](../docs/translations/PRIVACY_POLICY.ja.md) もご覧ください。

手動でデプロイする場合は MiruShin または `openssl rand -hex 32` で新しいキーを作成し、シークレットの入力時に貼り付けます。ウェブアプリを自分でホストする場合は、デプロイ前に `index.mjs` の `origin` をサイトの HTTPS オリジンに変更してください。

```sh
cd airing-push
npm ci
npx wrangler login
npm run deploy
npx wrangler secret put PAIRING_KEY
```

## Node.js 22 以降でローカルコピーを確認する

```sh
cd airing-push
npm ci
npm test
npx wrangler deploy --dry-run
```
