# ローカルで試せるサンプル

[English](README.md) · [Русский](README.ru.md) · **日本語** · [ドキュメント](../../README.ja.md)

> 機械翻訳を併用しています。[英語の原文](README.md)

Python 3 標準ライブラリサーバーを実行してください。各サービスは個別にホストできます。ビデオ再生については、まずFFmpegで短い合成MP4を作成するか、独自の認証済みMP4を提供し、例のリリースIDと期間を更新してください。

```sh
ffmpeg -f lavfi -i 'color=c=teal:s=640x360:d=12:r=24' -c:v libx264 -pix_fmt yuv420p -movflags +faststart /tmp/mirushin-mock.mp4
python3 mock_addon.py --video /tmp/mirushin-mock.mp4
```

インストールダイアログでローカルネットワークへのアクセスを許可し、その後、これらのマニフェストの1つ以上をインストールします。

- `http://127.0.0.1:8787/video/manifest.json`でのビデオおよびソース固有のセグメント
- Mangaカタログとページは`http://127.0.0.1:8787/manga/manifest.json`にあります。
- `http://127.0.0.1:8787/timing/manifest.json`での独立したタイミング

フィクチャアートワークとキャプションは合成されています。リファレンスサーバーはループバックのみでリスニングします。公開デプロイメントインフラストラクチャとアカウント処理は省略されています。そのバイト配信は小さなフィクチャファイル用です。本番環境では、Rangeサポートを備えた独自のHTTPサーバーを通じて実際のアセットを配信してください。

このディレクトリから`python3 -m unittest test_mock_addon`を実行してください。スキーマ定義もテストするには、環境に`jsonschema`をインストールして再実行してください。作成されたプロトコルスキーマと参照サーバーはMITの下で準備されています。

バリダはエンドポイントの名前を取り、レスポンスファイルまたはstdinを読み取ります。

```sh
curl -fsS http://127.0.0.1:8787/manga/mirushin/v1/capabilities.json |
  python3 validate_response.py capabilities
```
