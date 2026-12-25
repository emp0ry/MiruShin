# MiruShin Watch Party リレープロトコル v1

[English](PROTOCOL.md) · [Русский](PROTOCOL.ru.md) · **日本語** · [ドキュメント](../docs/README.ja.md)

> 機械翻訳を併用しています。[英語の原文](PROTOCOL.md)

プロトコルはWebSocketsを介したトランスポートニュートラルなコンパクトJSONです。Cloudflareは参照ホストのみであり、互換性のあるNode.js、Bun、Deno、Go、Rust、その他のサーバーは同じHTTPおよびWebSocketの契約を実装することができます。

すべてのWebSocketメッセージにはこのエンベロープがあります：

```json
{"v":1,"type":"event","data":{}}
```

不明なバージョンは`protocol_mismatch`で拒否する必要があります。不明または無効なメッセージ形状はルーティングしないでください。

## ルームの作成と認証情報

`POST /rooms`は以下を受け入れます：

`POST /pair` と `POST /rooms` には所有者の署名が必要です。UTC ミリ秒とランダムな 16 バイトの小文字 16 進 nonce を使用します。プロトコル、バージョン、POST、完全な送信先 URL、10 進の時刻、nonce の順に LF で連結し、末尾には改行を付けません。64 文字の UTF-8 キーで HMAC-SHA256 を計算し、小文字の 16 進表記で `X-Party-Signature` に設定します。確認用の値は `paired\n` と署名を連結した文字列の HMAC です。許容時間差は 90 秒で、ルームの作成は各 nonce につき一度だけです。招待や WebSocket にキーを含めないでください。

新しいゲストは認証時に `freshSnapshot: true` を指定し、`helloRequest` で最新の状態を取得します。`epoch` はセッション、`sequence` はメッセージの順序、`advancing` は再生位置の進行を示します。個別の応答では最後の配信番号を使います。以前のゲストも参加できます。

```json
{"protocol":"mirushin-watch-party","version":1,"time":1700000000000,"nonce":"0123456789abcdef0123456789abcdef"}
```

サーバーはランダムなルーム ID と、暗号学的に安全な乱数で個別に生成したホスト用トークンと参加用トークンを返します。サーバーはトークンをハッシュ化して保存し、シークレットをログに記録したり、WebSocket の URL にトークンを含めたりしてはいけません。招待にはホスト用トークンを含めません。

クライアントは `/rooms/{roomId}/connect` に接続し、すぐに以下を送信します。

```json
{
  "v": 1,
  "type": "authenticate",
  "data": {
    "role": "guest",
    "token": "invite join token",
    "sessionId": "stable random session id for this connection"
  }
}
```

同じセッションIDは再接続時に古いソケットを置き換え、参加者IDを保持します。権威あるホストは正確に1つだけです。

## リレーのメッセージ

- `welcome`: 自分の参加者IDと現在の参加者リスト。
- `participantJoined`、`participantLeft`、`participantUpdated`、`participants`：ルームメンバーシップの変更。
- `hostDisconnected`、`hostReconnected`、`roomClosed`：ホスト選定なしで決定論的なホストライフサイクル。
- `event`: 既存のMiruShin `WatchPartyEvent` と送信者ID。ホストはオプションでスナップショットを1人の参加者にターゲットにすることができます。
- `error`: 安定した`code`、ユーザーに安全な`message`、そしてオプションの`fatal`フラグ。

ホストの再生イベントはすべてのゲストに放送されます。ゲストの制御リクエストはホストにのみ送信されます。リレーは最新のホスト権限を確認し、その後、ホストが独立してリクエストを検証し、正規の結果を放送します。

## 同期するデータ

バージョン1では、再生、停止、再生速度、エピソード/ソースの変更、論理的なサーバー/ボイスオーバー/品質識別子、権限、スナップショット、および定期的な位置修正機能が備わっています。ホストは状態変更に関する即時イベントを送信し、約10秒ごとに1回の定期的な修正を行います。

中継サーバーは映像や音声のデータを転送しません。各クライアントが直接ストリームを取得して再生します。プロバイダーの認証情報、Cookie、OAuth トークン、ローカルファイル、トークンを含むストリーム URL はこのプロトコルの対象外です。

任意の `source.streamKey` は、画質やURL、インストールIDに依存せず、エピソード内のサーバー名と音声を識別します。
ホストはスナップショットで `sourceRevision` を送ります。ゲストは操作がロック中でも、同じ版に対する読み込み状態を
`helloRequest` の `buffering` で報告できます。ホストは接続元のIDで集計し、`positionSync` と `stateSnapshot` の
`waiting` で待機状態を伝えます。報告によって操作権限は付与されません。旧クライアントは報告なしで参加できます。

ゲストは `play` または `pause` の各リクエストに新しい `playbackRequestId`（UUID）を付けることができます。
ホストは同じ ID を含む `positionSync` を全ゲストにすぐに送信します。最新のリクエストに対する応答を待つ間は、
古い通知がゲストの操作を取り消すことはありません。3 秒以内に応答が届かなければ、ゲストは最新のスナップショットを要求します。このフィールドは任意です。

## エラー

安定したエラーコードには、`room_not_found`、`room_full`、`authentication_failed`、`permission_denied`、`host_unavailable`、`invalid_message`、`rate_limited`、`protocol_mismatch`が含まれます。

サーバーはメッセージサイズ、イベントレート、参加者、ロール、ルーム、トークン、ペイロード形状、プロトコルバージョンのチェックを強制する必要があります。イベントは決してルームの境界を越えてはなりません。
