<div align="center">
  <a href="#download">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/readme/folder-splitter-ja-dark.webp">
      <img width="100%" src="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/readme/folder-splitter-ja-light.webp" alt="Folder Splitter：PC とサーバーをひとつの画面に。Windows と macOS で最大 4 分割・SFTP に対応。">
    </picture>
  </a>
  <p><strong>Windows と macOS で、ローカルと SFTP サーバーのフォルダーを並べて</strong>ファイルの転送・検索・編集ができます。<br>Folder Splitter は最大 4 つのフォルダーを同時に表示できるオープンソースのファイルマネージャーです。</p>
  <p>
    <a href="#download"><strong>ダウンロード</strong></a> ·
    <a href="#sftp"><strong>サーバーに接続</strong></a> ·
    <a href="https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ja.md">Windows 版ガイド</a> ·
    <a href="https://github.com/HSoo-Kim/folder-splitter/blob/main/mac/README.md">Mac 版ガイド（英語）</a> ·
    <a href="https://github.com/HSoo-Kim/folder-splitter/issues">不具合の報告</a><br>
    <a href="README.md">English</a> · <a href="README.ko.md">한국어</a> · <strong>日本語</strong> · <a href="README.zh-CN.md">简体中文</a>
  </p>
  <p>
    <a href="https://github.com/HSoo-Kim/folder-splitter/releases/latest"><img alt="Windows 最新版" src="https://img.shields.io/github/v/release/HSoo-Kim/folder-splitter?style=flat-square&amp;logo=github&amp;color=0969da"></a>
    <a href="https://github.com/HSoo-Kim/folder-splitter/releases/tag/mac-v0.2.0"><img alt="macOS 最新版" src="https://img.shields.io/badge/macOS-v0.2.0-0969da?style=flat-square&amp;logo=apple"></a>
    <a href="https://github.com/HSoo-Kim/folder-splitter/releases"><img alt="累計ダウンロード数" src="https://img.shields.io/github/downloads/HSoo-Kim/folder-splitter/total?style=flat-square&amp;color=07837e"></a>
    <a href="https://github.com/HSoo-Kim/folder-splitter/stargazers"><img alt="GitHub スター" src="https://img.shields.io/github/stars/HSoo-Kim/folder-splitter?style=flat-square&amp;color=b8790c"></a>
    <a href="LICENSE"><img alt="MIT ライセンス" src="https://img.shields.io/badge/license-MIT-388641?style=flat-square"></a>
  </p>
</div>

## 主な機能

- **[サーバー上のファイル管理](#sftp)。** `F2` で名前を変更し、`Ctrl+Shift+N` / `⇧⌘N` でフォルダーを作成できます。`Ctrl+Shift+.` / `⌃⇧.` でサーバー上のドットファイルの表示を切り替えます。
- **フォルダーを並べて表示。** 境界線をドラッグして幅を調整し、9 色のタブグループでタブを整理できます。1 ペインに戻しても他のタブは閉じません。
- **作業セットを保存。** プロジェクトごとにフォルダー、タブ、グループと配置をまとめて開き直せます。15 種類の内蔵テーマとカスタムテーマにも対応しています。
- **名前やパスで検索。** アドレスバーに `請求書/5月` と入力して探すほか、表示中のフォルダーだけを絞り込めます。[Windows での検索速度の比較](#search-speed)
- **写真や PDF をプレビュー。** フォルダーを離れずに内容を確認できます。

**[Windows 版 0.10.4 の変更点](https://github.com/HSoo-Kim/folder-splitter/releases/tag/v0.10.4)** · `Ctrl+Shift+F` で拡張子ごとのファイル数を確認し、表示する形式や除外する形式を選べます。よく使う組み合わせはプリセットに保存できます。`Ctrl+F` で `報告書 ext:pdf,pptx` のように検索することもできます。ローカルでも SFTP でも、タブごとに別のフィルターを使えます。

**[Mac 版 0.2.0 の変更点](https://github.com/HSoo-Kim/folder-splitter/releases/tag/mac-v0.2.0)** · SFTP ブラウジング、ペイン間転送、サーバー自動保存、リアルタイムのサーバー検索に対応しました。9 色のタブグループと保存済みグループ、15 種類の内蔵テーマと OKLCH カスタムテーマ、4 言語表示、アーカイブ内ブラウジング、最近の項目を追加しています。

<a id="download"></a>

## ダウンロードとインストール

| ダウンロード | 動作環境 | 起動方法 |
| --- | --- | --- |
| **[Windows 0.10.4 (ZIP)](https://github.com/HSoo-Kim/folder-splitter/releases/download/v0.10.4/folder-splitter-win-x64.zip)** | Windows 11 または Windows 10 バージョン 2004 以降、x64 | ZIP を展開して `FolderSplitter.exe` を実行します（.NET ランタイム同梱）。 |
| **[macOS 0.2.0 (ZIP)](https://github.com/HSoo-Kim/folder-splitter/releases/download/mac-v0.2.0/folder-splitter-mac.zip)** | macOS 15 以降、Apple シリコンまたは Intel | 展開したアプリを「アプリケーション」に移動します。[Mac 版ガイド（英語）](https://github.com/HSoo-Kim/folder-splitter/blob/main/mac/README.md) · [リリースノート](https://github.com/HSoo-Kim/folder-splitter/releases/tag/mac-v0.2.0) |

## 使ってみる

右上の地球儀の横で言語を選べます。`F1` / `⌘?` でショートカットの一覧が開きます。

1. **フォルダーを 2 つ開く**　`Ctrl+2` / `⌥⌘2` で 2 分割し、各ペインをクリックしてサイドバーからフォルダーを選びます。`Ctrl+1` / `⌥⌘1` で 1 ペインに戻しても、非表示のペインのタブは残ります。
2. **隣のペインへコピーする**　先にコピー先のペインをクリックします。もう一方のペインでファイルを選んで `Ctrl+Alt+C` / `⌃⌥C` を押すと、直前に使っていたペインにコピーされます。
3. **配置を保存する**　「作業セット → 現在の作業セットを保存...」で名前を付けると、同じ配置とタブをまとめて開き直せます。

Windows 版では初期設定でサインイン時に起動し、最後のウィンドウを閉じても通知領域に残ります（完全に終了するには「設定 → 終了」）。macOS 版では、メニューバーに常駐させる動作を **設定** から任意で有効にできます。

<a id="sftp"></a>

## PC とサーバーのフォルダーを並べて開く（Windows & macOS · SFTP）

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/readme/sftp-ja-dark.png">
  <img width="100%" src="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/readme/sftp-ja-light.png" alt="サイドバーに Lab が接続済みと表示され、右のサーバーで選択した train.py を左のローカルフォルダー Work に保存できる状態">
</picture>

左は **PC の `Work` フォルダー**、右は **接続中の SFTP テストサーバー `Lab` の `/data/Research`** です。右側のダウンロードボタンを押すと、選択した `train.py` が左のフォルダーにコピーされます。

1. **接続。** `Ctrl+2` / `⌥⌘2` で画面を分割し、右のペインをクリックして `Ctrl+K` / `⌘K` を押します。接続するとタブにサーバーのアイコンと別名が表示されます。
2. **アップロードとダウンロード。** ファイルやフォルダーを反対側のペインにドラッグします。転送前にコピー元とコピー先を確認できます。
3. **サーバーに保存。** サーバー上の文書やコードをダブルクリックし、ローカルアプリで編集します（`F4` で内蔵エディターも開けます）。**サーバーに自動保存** ウィンドウを開いたまま `Ctrl+S` / `⌘S` で上書き保存すると、サーバーの元ファイルに反映されます。別名で保存したファイルは転送されません。

## ファイルを探す

`Ctrl+L` / `⌘L` でアドレスバーに移動し、ローカルドライブと検索を有効にした接続中のサーバーを検索できます。現在のフォルダーだけを絞り込むには `Ctrl+F` / `⌘F` を押します。

| アドレスバーへの入力 | 一致する項目 |
| --- | --- |
| `2026 予算` | `予算 2026.csv` のように、両方の語を順不同で含む名前 |
| `"予算 2026"` | 空白も含めて `予算 2026` が連続する名前 |
| `請求書/5月` | `請求書` フォルダーの中で名前が `5月` から始まる項目 |
| `Lab:train.py` | 別名が `Lab` のサーバーにある `train.py` |

`↑` と `↓` で 1 行ずつ、`Page Up` と `Page Down` で 1 画面ずつ移動します。ファイルを選んで `Enter` を押すと、保存先のフォルダーが開き、そのファイルが選択されます。`Alt+P` / `⇧⌘P` で写真や PDF をプレビューできます。

<details>
<summary><strong>開始フォルダー以外のサーバーファイルを探すには？</strong></summary>

`Ctrl+K` / `⌘K` でサーバーに接続し、フォルダーの余白を右クリックして **現在のフォルダーを検索に追加** を選びます。複数の場所を指定する場合は、サーバー設定の **検索フォルダー** に絶対パスを 1 行ずつ入力します。空欄なら開始フォルダーを検索します。リアルタイムで監視できないフォルダーは順番に確認します。

</details>

<a id="search-speed"></a>

## Windows での検索速度の比較

パス検索の応答時間の中央値は、Folder Splitter が **3.00 ミリ秒**、Everything IPC が **30.76 ミリ秒** でした。名前だけの検索では Everything がわずかに高速でした。

<details>
<summary><strong>検索の種類別の結果と測定方法</strong></summary>

Windows x64 の PC 1 台で、同じ 2,418,216 件のファイルとフォルダーを対象に 30 種類の検索語を各 30 回試しました。表は最大 51 件の結果を取得するまでの時間の中央値です。

| 検索語の種類 | Folder Splitter 0.9.0 | Everything 1.4.1.1032 (IPC) |
| --- | ---: | ---: |
| パスを含む 9 種類 | **3.00 ms** | 30.76 ms |
| 名前のみ 21 種類 | 4.35 ms | **4.23 ms** |
| 全 30 種類 | **4.23 ms** | 4.62 ms |

Folder Splitter はアプリ内で関連度順に並べます。Everything は EFU ファイルリストを検索し、名前順の結果を IPC で返す時間も含みます。インデックス作成と画面描画の時間は除いています。 [測定方法と追加の検証結果](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ja.md#performance)

</details>

## 開発とサポート

[Windows 版のビルド](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ja.md#build) · [macOS 版のビルド](https://github.com/HSoo-Kim/folder-splitter/blob/main/mac/README.md) · [ショートカット](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ja.md#shortcuts) · [設定とバックアップ](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ja.md#settings)

[不具合を報告する際](https://github.com/HSoo-Kim/folder-splitter/issues)は、OS、アプリのバージョン、再現手順をお知らせください。Folder Splitter は [MIT ライセンス](LICENSE) で配布しています。
