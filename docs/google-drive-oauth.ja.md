# Google ドライブの OAuth 設定

[English](google-drive-oauth.md) · [Русский](google-drive-oauth.ru.md) · **日本語** · [ドキュメント](README.ja.md)

> 機械翻訳を併用しています。[英語の原文](google-drive-oauth.md)

MiruShin が要求するのは、アプリ専用の非公開フォルダにアクセスするための Drive の `appDataFolder` スコープだけです。

```text
https://www.googleapis.com/auth/drive.appdata
```

Google Drive APIを有効にしてから、Google Auth Platform → データアクセスを開き、その正確なスコープを追加します。

Android携帯電話/タブレットとiPhone/iPadは、GoogleのネイティブサインインSDKを通常のパスとして使用します。Android TVとモバイルフォールバックは`auth.emp0ry.com`を介してブラウザハンドオフを使用し、デスクトップはWorkerを介してPKCEコードを交換します。WebはGoogleのブラウザSDKを使用します。MiruShinにGoogleのクライアントシークレットはコンパイルされません。

## プラットフォーム別のクライアント

| プラットフォーム | Googleクライアントタイプ | 認証フロー | ビルド時の設定 |
| --- | --- | --- | --- |
| Android携帯電話/タブレット | Android とサーバー用の Web クライアント ID | 通常はネイティブの Google ログイン。利用できない場合は Worker 経由でブラウザ認証 | 公開クライアント ID のみ。シークレットは不要 |
| Android TV | ウェブ | QR コードによる認証。Worker と PKCE を使って認可コードを受け渡す | ビルド時のシークレットは不要 |
| iOS | iOS | 通常はネイティブの Google ログイン。再署名したアプリやコンテナ内のアプリでは Worker 経由のブラウザ認証も利用可能 | 公開クライアント ID と逆順の URL スキームのみ。シークレットは不要 |
| macOS, Windows, Linux | デスクトップ | システムブラウザ、PKCE、ループバック。Worker 経由でコードをトークンに交換 | ビルド時のシークレットは不要 |
| ウェブ | ウェブアプリケーション | Google Identity Services のトークンモデル | Google Cloud で承認済みの JavaScript 生成元 |

OAuthクライアントIDは公開識別子であり、アプリケーションに存在します。デスクトップおよびWebクライアントシークレットは、暗号化されたCloudflare Workerシークレットとしてのみ存在します。PKCEとOAuth `state`は、各デスクトップ/ブラウザフォールバック認証試行を保護しますが、Workerは許可されたクライアント、付与タイプ、スコープ、コールバックをハードコードします。

Google のドキュメントでは `drive.appdata` を使用できますが、実際の TV/Limited Input エンドポイントは `invalid_scope` を返します。そのため、MiruShin は Android TV で Web クライアントを使い、一時的な QR コードで認証を引き継ぎます。スマートフォンのブラウザで同意すると、`/callback` がワンタイムコードを Worker KV に一時保存します。対応する PKCE 検証コードを持つテレビだけがこの認可コードを交換できます。交換後、または有効期限が切れると、認可コードは削除されます。

## Cloudflare Worker のシークレット

これらを `mirushin-auth` ワーカーに設定してください。`wrangler.jsonc`、Flutter `--dart-define`、GitHub Actions、またはソースコントロールには決して配置しないでください。

```bash
npx wrangler secret put GOOGLE_DESKTOP_CLIENT_SECRET --config wrangler.local.jsonc
npx wrangler secret put GOOGLE_WEB_CLIENT_SECRET --config wrangler.local.jsonc
```

公開クライアントIDは`GOOGLE_DESKTOP_CLIENT_ID`と`GOOGLE_WEB_CLIENT_ID`変数が`mirushin-auth/wrangler.local.jsonc`にあります。

## Android アプリの署名

Android OAuthクライアントは、パッケージ名 `com.emp0ry.mirushin` と、配布されたAPKを署名するキーの証明書のフィンガープリントを使用する必要があります。

現在のリリース証明書：

```text
SHA-1   67:4C:EC:B6:08:70:37:FC:C2:04:63:92:4D:51:BC:9E:04:A1:32:F5
SHA-256 F0:9A:3E:1D:E4:74:2A:E8:92:F1:D1:5D:06:52:66:EE:98:4C:A7:8F:6D:79:DD:68:1C:43:8C:6B:A9:BF:7F:BB
```

別々に署名されたデバッグAPKを使用する場合は、同じパッケージとそのデバッグ証明書のSHA-1値に対して別のAndroid OAuthクライアントを作成します。

## Web 版の許可オリジン

Webクライアントは、MiruShinが提供される実際のすべてのオリジン（スキーム、ホスト、ポート）をリストアップする必要があります。少なくともプロダクションオリジンを構成してください。ローカル開発では、固定されたポートでFlutterを実行し、その正確なlocalhostオリジンを追加してください。Googleはワイルドカードポートを受け入れません。

現在の展開については、以下を構成してください：

```text
Authorized JavaScript origins
https://mirushin.emp0ry.com
http://localhost
http://localhost:7357

Authorized redirect URIs
https://auth.emp0ry.com/callback
```

リダイレクト URI は Android TV とモバイルブラウザを利用する代替手段で使います。通常の iOS/Android ネイティブログインでは使用しません。MiruShin Web も引き続き Google Identity Services のポップアップとトークンを使用し、この URI にはリダイレクトしません。

Originsには、スキーム、ホスト、オプションのポートのみが含まれています。パスや末尾のスラッシュはありません。一致する固定ポートでローカルWebビルドを実行します：

```bash
flutter run -d chrome --web-hostname localhost --web-port 7357
```

Webでは短命のアクセストークンを使用し、ブラウザにリフレッシュトークンを保持することはできません。Googleが不正アクセスを静かに復旧できなくなった場合、MiruShinはDriveを切断状態とマークし、ユーザーに再度接続するように求めます。これはローカルライブラリやトラッカー同期には影響しません。

## 同期するデータ

Google Drive Syncはこれらのアプリ固有のクロスプラットフォームレコードを保存します：

- 高速で原子的な復元のために、完全なチェックサム付きのアニメとマンガライブラリのチェックポイントを完了する;
- 各チェックポイントの後に適用される正規ライブラリ操作と墓石;
- それらのライブラリレコードに必要なメタデータとメディア/プロバイダーのバインディングをレンダリング/フィルタリングする。
- エピソードの再生位置、時間、完了、視聴サイクル；
- 好みのアドオン/ソース、サーバー、ボイスオーバー、品質；
- トラッカーの配達台帳と短期間のクロスデバイス配達リース；
- オンラインのアドオンURL/構成、有効状態、および注文;
- オフラインのアドオンマニフェストとJavaScriptコンテンツ、有効な状態、および順序；
- ユーザーが追加したアドオンカタログソースとアドオン/ソース削除のタキツボ。
- AniListアカウントが保存され、各アカウントごとに個別のローカルライブラリワークスペースが用意されています。
- 各AniListアカウントに割り当てられたMyAnimeListおよびShikimoriの接続；
- AniList、MyAnimeList、Shikimoriは、それらの接続を復旧するためにアクセス/リフレッシュトークンが必要です。
- カスタム認証情報が有効になっている場合、ユーザーが提供するトラッカーOAuthクライアントIDとユーザーが提供するShikimoriクライアントシークレット。

オフラインのアドオンの絶対パスはコピーされません。各受信プラットフォームは、埋め込まれたファイルを独自のアプリケーションサポートストレージに書き込みます。アドオンレコードは変更不可能なハッシュチェックされたドライブセグメントを使用するため、繰り返しの同期は非反復的であり、破損したセグメントはローカルレジストリを変更する前に拒否されます。

Google Drive OAuthアクセス/リフレッシュトークン、MiruShinが運用するOAuthクライアントシークレット、ソースクッキー、ダウンロードされたビデオファイル、および一時キャッシュはデバイスローカルのままです。トラッカートークンは、ユーザーがGoogle Drive同期を有効にした後、そのユーザーのプライベートな`appDataFolder`内でのみ同期されます。選択されたアプリとパーワックススペースのライブラリ設定が含まれていますが、レガシーTMDBライブラリは含まれていません。

ライブラリセグメントは決定論的なAniListアカウント名空間を使用します。アクティブなAniListアカウントを切り替えることで、別のアカウントの記録を読み取ったり上書きしたりすることなく、ローカルライブラリ、プロバイダーのスナップショット、アウトボックス、再生状態、およびMAL/Shikimori接続を切り替えることができます。

設定には 2 種類の操作があります。**接続を解除** はこの端末だけでドライブとの同期を停止し、非公開のバックアップは残します。**アカウントを削除** は `appDataFolder` から MiruShin のデータだけを削除して端末の接続を解除します。端末内のライブラリは残ります。それはユーザーのGoogleアカウントを決して削除しません。
