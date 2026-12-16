# MiruShin のディープリンク仕様

[English](DEEP_LINKS.md) · [Русский](DEEP_LINKS.ru.md) · **日本語** · [ドキュメント](README.ja.md)

`mirushin://` は MiruShin 固有の恒久的な URL スキームです。画面遷移の前に共通の型付きサービスがリンクの長さを制限して解析します。未知のルート、未対応の提供元と種別の組み合わせ、正の値でない ID、重複または余分なパラメーター、不正なエンコードは無視します。

## メディア

作品を共有する公開 HTTPS ルートは次のとおりです。

```text
https://mirushin.emp0ry.com/anilist/anime/<positive-id>
https://mirushin.emp0ry.com/anilist/manga/<positive-id>
https://mirushin.emp0ry.com/tmdb/movie/<positive-id>
https://mirushin.emp0ry.com/tmdb/tv/<positive-id>
```

対応するアプリ内のルートは次のとおりです。

```text
mirushin://anilist/anime/<positive-id>
mirushin://anilist/manga/<positive-id>
mirushin://tmdb/movie/<positive-id>
mirushin://tmdb/tv/<positive-id>
```

リンク内の提供元に応じて詳細情報の取得先が決まります。MiruShin は詳細画面を開く前に AniList のリンクなら AniList、TMDB のリンクなら TMDB にカタログを切り替え、選択を保存します。

作品の共有と Discord Rich Presence では簡潔な HTTPS ルートを使います。GitHub Pages の静的サイトでは `404.html` が作品パスを検証し、既存の `open.html` に転送します。このページはアプリ URL を開き、手動操作用の **MiruShin を開く** ボタンも表示します。

以前の形式も引き続き利用できます。

```text
https://mirushin.emp0ry.com/open.html?target=mirushin%3A%2F%2Fanilist%2Fanime%2F21
```

静的ページに掲載する SNS 用メタデータは MiruShin 共通です。作品別のタイトル、説明、ポスターは生成しません。

## Watch with Friends

標準は従来の P2P シグナリングと WebRTC です。共有する招待には作品リンクと同じ公開 HTTPS ページを使います。

```text
https://mirushin.emp0ry.com/open.html?target=mirushin%3A%2F%2Fwatch-party%2Fjoin%3Fcode%3DABC123
```

後方互換性のため、エンコードした `mirushin://watch-party/join?code=ABC123` も直接受け付けます。

自前のリレーで作成したルームには、設定したリレー上にアクセス用トークンを含む HTTPS 招待リンクのみを発行します。設定済みのベースパスは維持します。

```text
https://relay.example[/base]/join?room=<room-id>&token=<guest-join-token>
```

リレーの独立したページは次の内部リンクでアプリを開きます。入力としては受け付けますが、相手に送る招待は HTTPS リンクです。

```text
mirushin://watch-party/join?invite=<percent-encoded-canonical-https-invite>
```

新しい招待には `relay`、`transport`、ホストトークンのパラメーターを含めません。従来の `mirushin:///watch-party/join?...transport=relay...` リンクも読み込めます。ゲストトークンは一時的なアクセス権を与える秘密情報です。ログ、キャッシュ、リファラーに含めないでください。

## プラットフォームごとの起動方法

- Android と iOS/macOS はアプリのマニフェストで独自スキームを登録します。Flutter 標準の iOS/Android 用ハンドラーを無効にし、共通の `app_links` リスナーが起動イベントを一度だけ受け取るようにしています。
- Windows では手動起動のたびにユーザーごとの `HKCU\Software\Classes\mirushin` 登録を修復します。二重起動時は同じ実行ファイルの起動中のプロセスへリンクを送り、ウィンドウを前面に表示します。
- Linux のデスクトップエントリでは `x-scheme-handler/mirushin` を宣言し、`%u` で URI を 1 件渡します。GTK アプリは以降の起動引数を実行中のインスタンスへ送ります。`.deb` と統合済みの AppImage は同梱のデスクトップエントリを使います。ポータブル tar アーカイブには `install-url-handler.sh` が含まれます。

コールドスタート時はタイマーを使わず、ルーターの最初のフレームまでイベントをキューに入れます。起動中も同じキューとディスパッチャーを使い、プラットフォームから 2 秒以内に届く重複イベントを除外します。
