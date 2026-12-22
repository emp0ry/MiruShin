# デザイン素材の再生成

[English](README.md) · [Русский](README.ru.md) · **日本語** · [ドキュメント](../../docs/README.ja.md)

> 機械翻訳を併用しています。[英語の原文](README.md)

リリースバンドルにはこれらのツールの結果が含まれています。Flutterはこれらのスクリプトを実行せず、実行時にデザインアセットをダウンロードしません。

Python 3を使用してfontTools、Pillow、picosvg、skia-pathopsを使用します。テキストフォントのサブセット設定もHarfBuzzの`hb-subset` CLIを使用します。

以下の入力を含むリソースディレクトリを作成してください。

- [Twemoji 17.0.3](https://github.com/jdecked/twemoji/tree/b6b55fef1e8636b540a6d016a4729ca8cdf2e60b) を `twemoji/` にチェックしてください。
- `ucd/emoji/`からUnicode 17.0.0 `emoji-data.txt`と`emoji-variation-sequences.txt`をコピーしてください。
- [Noto CJK改訂版](https://github.com/notofonts/noto-cjk/tree/f8d157532fbfaeda587e826d4cd5b21a49186f7c)から`CJK.ttc`に`Sans/OTC/NotoSansCJK-Regular.ttc`をコピーします。
- [指定のリビジョンに固定した Google Fonts](https://github.com/google/fonts/tree/2779d0d2643bb91e2cf370f53b7e6a90db3170c9/ofl)から、M PLUS Rounded 1c Regular、Medium、Boldを`mplusrounded1c/`にコピーします。テキストフォントのビルドスクリプト内の各名前について、正立した変数フォントを対応する小文字のディレクトリにコピーします。Noto Sans Symbols 2 Regularを `Symbols.ttf` としてコピーします。

プロジェクトのルートからこれらのコマンドを実行し、生成されたDartソースをフォーマットしてフォント通知を確認してください。

```sh
python3 tool/design_assets/build_twemoji.py /path/to/resources assets/fonts lib/core/widgets/emoji_presentation_data.dart
python3 tool/design_assets/build_typefaces.py /path/to/resources assets/fonts
```

ローカルのTwemojiフォントはCOLR/CPALベクターを使用しています。Unicode cmap、GSUB、バリエーションシーケンスはソース文字を保持します。2つのプレゼンテーションサブセットは、フォントフォールバック時にセレクターを無視した場合に、単一文字スタイルを一貫して提供します。複合CJKフォールバックは、地域ごとの顔で同じ輪郭を共有しています。

直立Rubik変量フォント（ラテン語とキリル文字）とそのSIL OFLはMiruShin 3a418ef4f789722a7b08dea513cca21c9b58d68cから来ています。

Webビルドは最初の画面の前に主要フォントだけを読み込みます。`flutter build web` の後に
`python3 tool/web_fonts.py build/web` を実行してください。ほかのフォントはバックグラウンドで
読み込まれます。`build_web_start.py` は最初の画面用の小さな文字セットを再作成します。
