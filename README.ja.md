# <img src="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/app-64.png" width="32" height="32" align="absmiddle" alt=""> Folder Splitter

[English](README.md) · [한국어](README.ko.md) · **日本語** · [简体中文](README.zh-CN.md) · [Windows 版ガイド](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ja.md)

1 つのウィンドウに**最大 4 つのフォルダー**を並べ、ペインごとにタブを開けます。アドレスバーに名前やパスの一部を入力すると、ファイルやフォルダーを探せます。

> [Windows での比較](#search-speed)で、**パス検索の応答時間の中央値は 3.00 ミリ秒**でした。Everything の IPC 経由での 30.76 ミリ秒の約 10 分の 1 です。

| ダウンロード | 動作環境 | 起動方法 |
| --- | --- | --- |
| **[Windows 0.10.0 (ZIP)](https://github.com/HSoo-Kim/folder-splitter/releases/download/v0.10.0/folder-splitter-win-x64.zip)** | Windows 11 または Windows 10 バージョン 2004 以降、x64 | ZIP を展開して `FolderSplitter.exe` を実行します（.NET ランタイム同梱）。 |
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

<a name="search-speed"></a>

## Windows での検索速度の比較

Windows x64 の PC 1 台で、同じ 2,418,216 件のファイルとフォルダーを対象に 30 種類の検索語を各 30 回試しました。表は最大 51 件の結果を取得するまでの時間の中央値です。

| 検索語の種類 | Folder Splitter 0.9.0 | Everything 1.4.1.1032 (IPC) |
| --- | ---: | ---: |
| パスを含む 9 種類 | **3.00 ms** | 30.76 ms |
| 名前のみ 21 種類 | 4.35 ms | **4.23 ms** |
| 全 30 種類 | **4.23 ms** | 4.62 ms |

Folder Splitter はアプリ内で関連度順に並べます。Everything は EFU ファイルリストを検索し、名前順の結果を IPC で返す時間も含みます。インデックス作成と画面描画の時間は除いています。 [測定方法と追加の検証結果](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ja.md#performance)

## Windows 版 0.10.0 の変更点

`Ctrl+K` で SFTP サーバーに接続できます。ローカルとサーバーのフォルダーを並べて開き、ファイルをドラッグして転送したり、名前で検索したりできます。対応する文書やコードをダブルクリックしてローカルのアプリで編集し、同じファイルに保存すると、サーバーにも反映されます。サーバーの原本が変更された場合は自動保存を中断し、手元の編集内容を保持します。

[ショートカット](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ja.md#shortcuts) · [設定とバックアップ](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ja.md#settings) · [ビルド手順](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ja.md#build) · [リリースノート（韓国語）](https://github.com/HSoo-Kim/folder-splitter/releases/tag/v0.10.0) · [MIT ライセンス](LICENSE)
