# Legacy Sora readers

**English** · [Русский](legacy-sora.ru.md) · [日本語](legacy-sora.ja.md)

Enable the Legacy engine and approve only trusted addons. Open **Read → Find Sources** on a manga to search enabled, approved readers in your language order. Use **Custom Search** to change the query for one source, then choose an edition and open **Choose Chapter**. If it has no available chapters, retry or return to **Find Sources** to choose a different edition. **Addons → ⋯ → Browse** searches a single reader manually. **Continue reading** reopens the last page saved on this device for that addon and title. With **Auto Progress** on, reading 85% of the next whole numbered chapter updates connected trackers for the manga you selected in MiruShin. Standalone **Browse** saves your page locally. Legacy readers do not download chapters.

## Manifest and script

Declare `manga`, `manhwa`, `manhua`, `comic` or `novel` in `type`. Combine tokens with `/`. Generic video types do not enable reading. A mixed addon can also provide the usual video functions `extractDetails`, `extractEpisodes` and `extractStreamUrl`. Pair a UTF-8 manifest with its script. Replace the example hosts and serve public HTTPS URLs.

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

Return objects or JSON strings. Use `await fetchv2(url)` and `await response.json()` to load public data. Return chapters in reading order. Use unique stable `href` strings for each translation, even for identical chapter numbers. MiruShin passes them back unchanged. Declare `classification` on the manifest or individual records when known. Device and distribution restrictions still apply.

Return up to 5,000 chapters. A chapter contains 1–500 HTTPS images on the base host or up to 20 exact `pageHosts` (JPEG, PNG, WebP, GIF or AVIF, at most 12 MiB each). Use `readingDirection: "rtl"` for right-to-left paging. For novels return `{"paragraphs":["First paragraph.","Next paragraph."]}` instead of `pages`. Supply plain text only, up to 5,000 nonempty paragraphs, 64,000 characters each and 500,000 total.

A chapter can include optional `volume`, `language` and `translation` fields. Keep all variants of a numbered chapter together and use a stable unique `href` per translation. A page may also be an object such as `{"url":"https://img.example.org/01.jpg","width":690,"height":14300}`. Sizes are hints. The reader measures the returned image. Relative paths resolve against `baseUrl` and must pass the same HTTPS host checks.

For rich text, add `html` alongside `paragraphs` for older clients. The reader extracts text, headings, emphasis, illustrations, internal fragment links and notes. It never mounts the HTML in a browser. Use an anchor such as `<a href="#note">1</a>` with `<aside id="note">Text</aside>`. Images must use an allowed host.

## Sora Web

Native builds with Legacy support request pages directly. For Web, update the [personal Worker](../../sora-web-worker/README.md), add both exact hosts to `ALLOWED_HOSTS`, and save `READER_RULES` as a JSON text variable. Redeploy and reconnect. The example API expects one `site_id[]` query parameter matching a value in `sites`. Omit `sites` for an API without that header.

```json
{
  "documents": {"api.example.org": {"path": "/api/manga", "sites": ["1", "3"]}},
  "images": {"img.example.org": {"path": "/manga/"}}
}
```

The image action requires a signed request and a matching image host and path. Document rules supply a fixed referrer and optional `Site-Id` for matching GETs. Ordinary text GETs still follow `ALLOWED_HOSTS`. Each Web operation allows up to 12 document requests of 2 MiB each. Use final URLs. Never include a pairing key, cookies or login tokens in a module.
