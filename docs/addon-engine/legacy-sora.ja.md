# Legacy Sora で読む

[English](legacy-sora.md) · [Русский](legacy-sora.ru.md) · **日本語**

Legacy エンジンを有効にし、信頼できるアドオンだけに実行を許可します。マンガの詳細で **読む → ソースを探す** を選ぶと、有効で許可済みのリーダーに言語の優先順で作品名を送信します。検索語はソースごとに変更できます。版を選ぶと **チャプターを選択** が開きます。章がない場合は再試行するか、検索結果に戻って別の版を選びます。**アドオン → ⋯ → 閲覧** では一つのリーダーを手動で検索できます。「続きを読む」で、この端末で同じアドオンと作品を最後に読んだページに戻ります。**自動進捗** が有効な場合、マンガの詳細から選んだ版で次の整数番号の章を85%読むと、接続中のトラッカーに進捗を送信します。アドオンの **閲覧** から直接開いた作品はページ位置のみを保存します。Legacy では章のダウンロードはできません。

## マニフェストとスクリプト

`type` に `manga`、`manhwa`、`manhua`、`comic`、`novel` のいずれかを指定します。複数の種類は `/` で区切ります。動画の汎用タイプだけではリーダーは有効になりません。動画も扱う場合は `extractDetails`、`extractEpisodes`、`extractStreamUrl` を追加できます。マニフェストとスクリプトを UTF-8 で用意し、例のホストを実際の公開 HTTPS ホストに置き換えてください。

```json
{
  "sourceName": "Example Reader",
  "author": {"name": "Example"},
  "version": "1.0.0",
  "type": "manga/manhwa/manhua",
  "baseUrl": "https://api.example.org/api/manga",
  "pageHosts": ["img.example.org"],
  "scriptUrl": "reader.js",
  "asyncJS": true
}
```

```js
async function searchResults(query) {
  if (!query.trim()) return []
  return [{title: "Demo", href: "book-7", classification: "general"}]
}
async function extractChapters(title) {
  return [{number: "0.5", title: "Prologue", href: title + "/intro"}]
}
async function extractPages(chapter) {
  return {pages: ["https://img.example.org/manga/" + chapter + "/01.jpg"]}
}
```

各関数はオブジェクトまたは JSON 文字列を返します。公開データは `await fetchv2(url)` と `await response.json()` で取得します。章を読む順に並べ、同じ章番号でも翻訳ごとに固有で変化しない `href` を指定します。MiruShin はこの文字列をそのまま次の関数に渡します。年齢区分が分かる場合はマニフェストや各項目に `classification` を指定します。端末と配布版の制限は引き続き適用されます。

章数の上限は 5,000 です。各章には基本ホストまたは `pageHosts` のホスト（完全一致で最大 20 件）から HTTPS で取得する画像を 1～500 枚指定します。JPEG、PNG、WebP、GIF、AVIF に対応し、各画像は最大 12 MiB です。右から左に読む場合は `readingDirection: "rtl"` を指定します。小説は `pages` の代わりに `{"paragraphs":["最初の段落。","次の段落。"]}` を返します。空でないプレーンテキストを最大 5,000 段落、各 64,000 文字、合計 500,000 文字まで指定できます。

章には `volume`、`language`、`translation` を追加できます。同じ章の翻訳は続けて並べてください。ページには `{"url":"https://img.example.org/01.jpg","width":690,"height":14300}` も使用できます。サイズはヒントとして扱い、読み込み時に確認します。相対パスは `baseUrl` を基準に解決し、同じ HTTPS とホストの制限を適用します。

書式付きテキストには `html` を追加し、旧バージョン用に `paragraphs` も残してください。リーダーはテキスト、見出し、強調、挿絵、内部リンク、脚注を抽出します。HTML をブラウザで実行しません。脚注には `<a href="#note">1</a>` と `<aside id="note">本文</aside>` を使います。挿絵も許可されたホストに限定されます。

## Sora Web

Legacy 対応のネイティブ版はページを直接取得します。Web 版では [個人用 Worker](../../sora-web-worker/README.ja.md) を更新し、両方のホスト名を `ALLOWED_HOSTS` に追加します。`READER_RULES` を JSON 形式のテキスト変数として保存し、再デプロイして再接続します。下の例では `site_id[]` を 1 つだけ指定し、`sites` の値と一致させます。このヘッダーが不要な API では `sites` を省略します。

```json
{
  "documents": {"api.example.org": {"path": "/api/manga", "sites": ["1", "3"]}},
  "images": {"img.example.org": {"path": "/manga/"}}
}
```

画像の取得には署名付きリクエストと、ホストおよびパスの一致が必要です。ドキュメントの条件に一致する GET には固定の Referer と、必要に応じて `Site-Id` が付きます。通常のテキスト GET には引き続き `ALLOWED_HOSTS` が適用されます。Web 版では 1 回の操作で最大 12 件、各 2 MiB まで取得できます。リダイレクトのない URL を使用し、接続キー、Cookie、トークンをモジュールに含めないでください。
