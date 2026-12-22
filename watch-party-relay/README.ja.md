# MiruShin の Watch with Friends リレー

[English](README.md) · [Русский](README.ru.md) · **日本語** · [ドキュメント](../docs/README.ja.md)

> 機械翻訳を併用しています。[英語の原文](README.md)

[![Deploy to Cloudflare](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/emp0ry/MiruShin/tree/main/watch-party-relay)

MiruShin で任意に利用できる自前の Watch with Friends リレーの公式参照実装です。Cloudflare Worker、ルームごとに 1 つの Durable Object、WebSocket、WebSocket Hibernation API を使います。Durable Object が各ゲストに配信するため、ホストの接続は 1 本で済みます。

> 独自のリレーは第三者が運営します。MiruShin の管理下にはなく、可用性、プライバシー、安全性を保証できません。

## リレーの機能

- 再生、エピソード、論理サーバーや画質、権限、参加者に関するイベントと、定期的な同期ずれ補正を中継します。
- 初期設定はホスト 1 人とゲスト最大 49 人です。上限は変更できます。
- 最終的な状態を決めるのはホストです。リレーは権限を確認してゲストの操作をホストに送り、ホストが確定したイベントを配信します。
- 参加直後のゲストが同期できるよう、確定済みの状態を一時保持します。ホストの再接続猶予は初期設定で 60 秒です。
- 一度のデプロイで独立した複数のルームに対応します。
- 15 秒以内に認証されなかった接続を閉じます。

## リレーが行わないこと

- 映像や音声の中継、ダウンロード、配信は行いません。
- 配信サービスのストリーム URL は取得しません。
- AniList トークン、OAuth 認証情報、配信元の Cookie やログイン情報、ローカルファイル、MiruShin の認証用シークレットは受け取りません。
- MiruShin が運営する公開サービスではなく、予備の MiruShin リレー URL も組み込まれていません。

運営者はルーム ID、参加者の接続、選択された作品や配信元の識別情報、再生操作、権限、時刻を確認できます。プロトコルを拡張する際に実際のストリーム URL や認証情報を含めないでください。

## 必要な環境

1. Workers と Durable Objects が利用できる Cloudflare アカウント。
2. デプロイボタンを使わない場合は Node.js 20 以降と npm。

## デプロイ

### ワンクリックで導入する

ページ上部の **Cloudflare にデプロイ** を押し、Cloudflare で認可してデプロイ手順に従います。表示された `https://...workers.dev` の URL をコピーします。

### Wrangler

```sh
cd watch-party-relay
npm install
npx wrangler login
npm test
npm run deploy
```

`openssl rand -hex 32` で新しいキーを生成し、パスワードマネージャーに保存します。Cloudflare で Worker のシークレット **PAIRING_KEY** を設定するか、このディレクトリで `npx wrangler secret put PAIRING_KEY` を実行して入力してください。Legacy Web には別のキーを使います。シークレットが未設定の間はルームを作成できません。ストレージは自動で作成されます。

## MiruShin の設定

1. **設定 → 再生 → 友達と見る** を開きます。
2. **接続モード** で **セルフホスト型リレー** を選びます。
3. HTTPS アドレスとキーを入力するか、**接続ファイルを読み込む** を選びます。アドレスを確認して **確認して接続** を押します。Worker、署名、WebSocket の確認後に保存されます。ゲストに必要なのは招待リンクだけです。
4. 接続のテストには保存済みのキーが使われます。交換するには **接続を変更** を選びます。標準モードに戻しても接続情報は残ります。**切断** を選ぶとこの端末から削除されます。
5. 別の端末に移すには **MiruShin ID → 接続情報の暗号化** で **友達と見る** または **すべて選択** を選びます。復元キーはアプリの外に保管してください。接続ファイルやキーをゲストと共有しないでください。

既存のインストールでは Watch with Friends の標準の P2P 接続が引き続き選択されます。MiruShin が自動的に公開リレーに切り替えることはありません。

## 招待

招待には、設定した中継サーバーへの通常の HTTPS リンクを使用します。ベースパスを設定している場合はそのパスも含まれます。

```text
https://relay.example/base/join?room=ROOM_ID&token=GUEST_JOIN_TOKEN
```

リンクに含まれるのはルーム ID とゲストの参加用トークンだけです。ホスト用トークン、通信方式の名前、別の中継サーバーの URL は含まれません。`GET /join` はキャッシュされない単独のページを返します。ページの **MiruShin を開く** ボタンは `mirushin://watch-party/join?invite=...` を使ってこの HTTPS 招待リンクをそのままアプリに渡します。このページは外部のリソースを読み込みません。ゲストが手動で中継サーバーを設定する必要はありません。まだ信頼していない接続先には、接続前に正確なオリジンと第三者の中継サーバーに関する注意が表示されます。信頼する設定は、指定のスキーム、ホスト、ポートの組み合わせにだけ適用されます。

**Open on the web** を選ぶと、URL のフラグメントを通じてゲスト用の招待が MiruShin ウェブ版に渡されます。参加する前に中継サーバーのアドレスを確認してください。

招待を持っていれば一時ルームに参加できます。招待は秘密にし、参加してほしい人だけに送ってください。

## 設定項目

デプロイする前に `wrangler.jsonc` の `vars` を編集します。

| 変数 | 既定値 | 説明 |
| --- | ---: | --- |
| `MAX_PARTICIPANTS_PER_ROOM` | 50 | ホストとゲストを合わせた参加人数の上限 |
| `MAX_MESSAGE_BYTES` | 65536 | UTF-8 での WebSocket メッセージの最大バイト数 |
| `MAX_MESSAGES_PER_MINUTE` | 180 | 接続ごとの 1 分あたりのイベント数の上限 |
| `ROOM_IDLE_TIMEOUT_SECONDS` | 21600 | 使用されていないルームを保持する時間（6 時間） |
| `HOST_RECONNECT_TIMEOUT_SECONDS` | 60 | ホストが再接続するまでの猶予時間 |

誤って安全でない設定にしないよう、コードで値の範囲を制限しています。

## プロトコルの互換性

この実装は `mirushin-watch-party` プロトコルのバージョン `1` に対応しています。

- `GET /health` はサービスの識別情報とプロトコルのバージョンを返します。
- `GET /capabilities` は機密情報を含めずに利用可能な機能を返します。
- `GET /probe` は WebSocket に切り替えられるかを確認します。
- `GET /join?room=...&token=...` は招待用の安全なページを表示します。
- `POST /rooms` は一時的なルームを作成し、`roomId`、`hostToken`、`joinToken` を返します。
- `GET /rooms/{roomId}/connect` でルームの WebSocket 接続に切り替えます。認証は最初の WebSocket メッセージで行うため、URL や通常のアクセスログにトークンは含まれません。

通信方式に依存しないメッセージ形式は [PROTOCOL.md](PROTOCOL.ja.md) を参照してください。

## 更新

```sh
git pull
cd watch-party-relay
npm install
npm test
npm run deploy
```

更新後に MiruShin で **接続をテスト** を実行します。未対応のプロトコルでは、安全でない不完全なセッションを開始せず接続を拒否します。

## トラブルシューティング

- **リレーに接続できない場合**。ブラウザで Worker の URL と `/health` を確認し、次に `npx wrangler tail` を確認します。
- **MiruShin リレーとして認識されない場合**。サイトや管理画面の URL が入力されていないか確認し、Worker 自体の URL を指定します。
- **プロトコルが未対応の場合**。MiruShin またはリレーを更新し、プロトコルのバージョンをそろえます。
- **WebSocket を利用できない場合**。Cloudflare 以外の実装では、前段のリバースプロキシや CDN が WebSocket へのアップグレードを許可しているか確認します。
- **ルームが満員の場合**。アカウントの上限に余裕があれば `MAX_PARTICIPANTS_PER_ROOM` を増やして再デプロイします。
- **ホストが切断された場合**。`HOST_RECONNECT_TIMEOUT_SECONDS` 以内に再接続するか、新しいルームを作成します。バージョン 1 はホストの引き継ぎに対応していません。
