# MiruShin Extended プロトコル v1

[English](protocol-v1.md) · [Русский](protocol-v1.ru.md) · **日本語** · [ドキュメント](../README.ja.md)

> 機械翻訳を併用しています。[英語の原文](protocol-v1.md)

標準のStremioマニフェストとそのベースリソースを公開します。拡張リソースは、構成されたパスプレフィックスの後、およびマニフェストクエリの前で、同じトランスポートの下に配置されます。ベースマニフェストとすべてのベースリソースの表現をStremioと互換性のあるものにしてください。リーダー専用またはタイミング専用のサーバーは、空の標準カタログを広告して発見し、この名前空間で追加のリソースを提供することができます。

## 機能の検出

`GET /mirushin/v1/capabilities.json`

```json
{
  "namespace": "org.mirushin.addon",
  "version": 1,
  "capabilities": {"reader": 1, "streamDetails": 1, "timing": 1},
  "classification": "general",
  "catalogs": [
    {"type": "manga", "id": "shorts", "name": "Short comics", "extra": [{"name": "search"}]}
  ]
}
```

クライアントは、ディスカバリーが不足している場合、または使用できない主要なバージョンを宣伝している場合、ベースアドオンを使用します。各機能には独自のバージョンがあります。クライアントは宣言されたバージョンで認識できる機能を使用し、不明なキーは無視します。互換性の高いマイナーな追加については、フィールドをオプションにし、既存のフィールドの意味を維持してください。変更点については、新しい機能バージョンと/または新しい名前空間のメジャーバージョンを導入してください。移行中はv1を継続して提供してください。

## HTTP リソース

すべてのv1パスは、マニフェストが含まれるパスに対して相対的です。各リソースは個別のパーセントエンコードされたタイプと識別子コンポーネントを受け取り、Stremioの`key=value&key=value`エンコーディングを使用して追加のパスコンポーネントを受け取ることができます。標準のリクエストは`/catalog/…`、`/meta/…`、`/stream/…`、`/subtitles/…`のままです。欠落したリソースの場合はHTTP 404を使用し、一致するリソースがない有効なリソースの場合は空のリストを使用します。

| `/mirushin/v1/` の後のパス | 能力 | 反応 |
| --- | --- | --- |
| `catalog/{type}/{catalogId}.json` | 宣言されたカタログ | `{"metas":[…]}` |
| `meta/{type}/{mediaId}.json` | 宣言されたカタログ | `{"meta":{…}}` |
| `chapters/{type}/{mediaId}.json` | `reader:1` | `{"chapters":[…]}` |
| `pages/{type}/{chapterId}.json` | `reader:1` | `{"chapterId":"…","pages":[…]}` |
| `stream-details/{type}/{videoId}.json` | `streamDetails:1` | `{"streams":[…]}` |
| `segments/{type}/{videoId}/release={id}&durationMs={ms}.json` | `timing:1` | `{"videoId":"…","releaseId":"…","durationMs":24000,"segments":[…]}` |

拡張メタデータは、Stremio形状と`classification`、`contentDescriptors`、`ageRatings`、`externalIds`、`alternateTitles`、`readingDirection`を受け入れます。コミックの場合はメディアタイプ`manga`、`manhwa`、または`manhua`を使用してください。読み取り方向を`ltr`または`rtl`に設定してください。チャプターIDはアドオンおよびタイプ内で安定しており、一意です。ページリストの順序は読み取り順です。絶対的なラスター画像URLを送信してください。オプションの`format`ヒントは、デコーダーを選択するクライアントにとって役立ちます。現在のクライアントはHTTP MIMEタイプを検証します。

```json
{
  "meta": {
    "id": "mock:comic",
    "type": "manga",
    "name": "The Mock Comic",
    "readingDirection": "rtl",
    "classification": "general",
    "externalIds": {"anilist": "1000", "mock": "mock:comic"}
  }
}
```

```json
{"chapters":[{"id":"mock:comic:1","name":"Chapter 1","number":1,"classification":"general"}]}
```

```json
{
  "chapterId": "mock:comic:1",
  "classification": "general",
  "pages": [{"url":"https://example.net/pages/1.png","format":"png"}]
}
```

## 配信元のメタデータと動画区間

標準ストリームの詳細については、`url`の対応する`/stream`レスポンスから正確なURLを繰り返してください。重複したURLの一致は曖昧です。一致するアドオンは、ビデオ編集を識別するための安定した`releaseId`を使用する必要があります。実行時間が同じ2つのカットには、依然として異なるリリースIDが必要です。共有リリースID（例：`org.example.films:mock-cut-a`）で名前空間を使用します。正確に知られているリリースまたは検証されたコンテンツフィンガープリントからリリースIDを作成します。リリースIDに個人トークンを埋め込まないでください。

```json
{
  "streams": [{
    "url":"https://example.net/media/mock.mp4",
    "releaseId":"org.example.films:mock-cut-a",
    "durationMs":24000,
    "resolution":"1080p",
    "width":1920,
    "height":1080,
    "hdr":"hdr10",
    "videoCodec":"hevc",
    "audio":[{"language":"ja","codec":"aac"},{"language":"en","codec":"aac","dubbed":true}],
    "classification":"general",
    "segments":[{"type":"opening","startMs":1000,"endMs":4000}]
  }]
}
```

独立したタイミングアドオンは、正確なビデオIDとリリースIDを反映し、測定された再生時間を報告します。MiruShinは、2秒の許容誤差で再生時間と比較します。タイムスタンプは開始点から整数ミリ秒単位で、終了点は排他的です。標準的な名前は `opening`、`ending`、`recap`、`preview`、`credits`、`intro` です。追加の名前は小文字のASCII文字、数字、アンダースコア、ハイフンを使用します。異なるソースからの矛盾する範囲や、より優先度の高い範囲と重複する範囲は除外されます。選択したソースの修正が優先され、その後、インストールされたアドオンの優先度に応じて、ソース固有のタイミング、埋め込みられた章、および独立したタイミングが続きます。プレイヤーはスキップボタンやユーザー設定の自動スキップに使用するオープニングとエンディングを使用します。

## 識別子とポリシー

安定した不透明なアドオン識別子を維持し、`externalIds`の下にプロバイダー固有の識別子を文字列として保持します。既知の名前空間は`anilist`、`mal`、`shikimori`、`tmdb`、`imdb`、`kitsu`です。ローカライズされた代替タイトルは表示と検索をサポートします。タイトルの一致だけでは2つのレコードをマージするには不十分です。アドオンが定めた動画 ID を維持します。明示的なエピソード対応には `season`、`episode`、`absolute`、`cour` と `kind`（`regular`、`special`、`ova`、`ona`）を指定できます。分割クールの作品に第 1 話が 2 つあっても正当な場合があります。

評価は `general`、`teen`、`mature`、`explicit`、`unknown`、`prohibited` です。省略されたまたは不明な値は `unknown` になります。コンテンツ記述子は `strong-language` のような小文字の文字列であり、年齢評価には `{"system":"…","value":"…","region":"…"}` が使用される場合があります。制限された祖先は、その子孫を制限したままにします。現在のフルポリシーは `prohibited` を拒否します。ストアポリシーのプロトタイプでは `general` と `teen` のみが許可されています。信頼できないアドオンによって報告された評価は、そのオペレーターの主張です。
