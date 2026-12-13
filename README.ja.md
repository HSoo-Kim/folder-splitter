# <img src="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/app-64.png" width="32" height="32" align="absmiddle" alt=""> Folder Splitter

[English](README.md) · [한국어](README.ko.md) · **日本語** · [简体中文](README.zh-CN.md) · [Windows 版ガイド](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ja.md)

1 つのウィンドウに**最大 4 つのフォルダー**を並べ、ペインごとにタブを開けます。アドレスバーに名前やパスの一部を入力すると、ファイルやフォルダーを探せます。

| ダウンロード | 動作環境 | 起動方法 |
| --- | --- | --- |
| **[Windows 0.9.0 (ZIP)](https://github.com/HSoo-Kim/folder-splitter/releases/download/v0.9.0/folder-splitter-win-x64.zip)** | Windows 11 または Windows 10 バージョン 2004 以降、x64 | ZIP を展開して `FolderSplitter.exe` を実行します（.NET ランタイム同梱）。 |
| **[macOS (ZIP)](https://github.com/HSoo-Kim/folder-splitter/releases/download/mac-v0.1.5/folder-splitter-mac.zip)** | macOS 15 以降、Apple シリコンまたは Intel | 展開したアプリを「アプリケーション」に移動します。[Mac 版ガイド（英語）](https://github.com/HSoo-Kim/folder-splitter/blob/main/mac/README.md) |

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/folder-splitter-ja-v0.9.0-dark.png">
  <img src="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/folder-splitter-ja-v0.9.0-light.png" alt="Folder Splitter 0.9.0 で仕事と旅行のタブグループ、書類、保管庫を開いた 4 ペイン表示">
</picture>

## Windows で使ってみる

右上の地球儀の横で言語を選べます。`F1` でショートカットの一覧が開きます。

1. **フォルダーを 2 つ開く**　`Ctrl+2` で 2 分割し、各ペインをクリックしてサイドバーからフォルダーを選びます。`Ctrl+1` で 1 ペインに戻しても、非表示のペインのタブは残ります。
2. **隣のペインへコピーする**　先にコピー先のペインをクリックします。もう一方のペインでファイルを選んで `Ctrl+Alt+C` を押すと、直前に使っていたペインにコピーされます。
3. **配置を保存する**　「作業セット → 現在の作業セットを保存...」で名前を付けると、同じ配置とタブをまとめて開き直せます。

初期設定では Windows へのサインイン時に起動し、最後のウィンドウを閉じても通知領域に残ります。完全に終了するには「設定 → 終了」を選びます。

## ファイルを探す

`Ctrl+L` でアドレスバーに移動し、ローカルドライブのインデックスから名前やパスを検索できます。現在のフォルダーだけを絞り込むには `Ctrl+F` を押します。

| アドレスバーへの入力 | 一致する項目 |
| --- | --- |
| `2026 予算` | `予算 2026.csv` のように、両方の語を順不同で含む名前 |
| `"予算 2026"` | 空白も含めて `予算 2026` が連続する名前 |
| `請求書/5月` | `請求書` フォルダーの中で名前が `5月` から始まる項目 |

`↑` と `↓` で 1 行ずつ、`Page Up` と `Page Down` で 1 画面ずつ移動します。ファイルを選んで `Enter` を押すと、保存先のフォルダーが開き、そのファイルが選択されます。`Alt+P` で写真や PDF をプレビューできます。

## Windows 版 0.9.0 の変更点

ファイル名やパスの検索が速くなりました。ペインのサイズ変更時の再描画を減らし、写真のプレビュー用サムネイルをバックグラウンドで読み込みます。

Windows x64 の PC 1 台で、2,418,216 件のインデックスに対して 900 回検索しました。検索 API が最大 51 件を返すまでの時間の中央値は **4.42 ミリ秒** でした。インデックス作成と画面描画の時間は含みません。[測定方法](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ja.md#performance)

[ショートカット](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ja.md#shortcuts) · [設定とバックアップ](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ja.md#settings) · [ビルド手順](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ja.md#build) · [リリースノート（韓国語）](https://github.com/HSoo-Kim/folder-splitter/releases/tag/v0.9.0) · [MIT ライセンス](LICENSE)
