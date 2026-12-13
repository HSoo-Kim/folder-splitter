# <img src="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/app-64.png" width="32" height="32" align="absmiddle" alt=""> Folder Splitter

**English** · [한국어](README.ko.md) · [日本語](README.ja.md) · [简体中文](README.zh-CN.md) · [Windows guide](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.md)

View **up to four folders** side by side, each with its own tabs. Type part of a name or path in the address bar to find a file or folder.

| Download | Requirements | First launch |
| --- | --- | --- |
| **[Windows 0.9.0 (ZIP)](https://github.com/HSoo-Kim/folder-splitter/releases/download/v0.9.0/folder-splitter-win-x64.zip)** | Windows 11 or Windows 10 version 2004 or later, x64 | Extract the ZIP and run `FolderSplitter.exe`. The .NET runtime is included. |
| **[macOS (ZIP)](https://github.com/HSoo-Kim/folder-splitter/releases/download/mac-v0.1.5/folder-splitter-mac.zip)** | macOS 15 or later, Apple silicon or Intel | Unzip and move the app to Applications. [Mac guide](https://github.com/HSoo-Kim/folder-splitter/blob/main/mac/README.md) |

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/folder-splitter-en-v0.9.0-dark.png">
  <img src="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/folder-splitter-en-v0.9.0-light.png" alt="Folder Splitter 0.9.0 with four panes, a Work tab group and a Travel tab group">
</picture>

## Get started on Windows

Choose your language next to the globe at the top right. Press `F1` for shortcuts.

1. **Open two folders.** Press `Ctrl+2`, click each pane in turn and choose a folder from the sidebar. Switch back with `Ctrl+1` to hide the other pane and keep its tabs.
2. **Copy files across panes.** Click the destination pane first. In the other pane, select files and press `Ctrl+Alt+C` to copy them to the pane you just left.
3. **Save your layout.** Choose **Workspaces → Save current workspace...** and give it a name. Open it later to bring back the same panes and tabs.

By default, the app starts when you sign in to Windows and stays in the notification area when you close the last window. Choose **Settings → Exit** to quit.

## Find a file

Press `Ctrl+L` to search the names and paths indexed on local drives. Use `Ctrl+F` to filter just the current folder.

| Type in the address bar | What matches |
| --- | --- |
| `2026 budget` | Both fragments in any order, as in `Budget 2026.csv` |
| `"meeting notes"` | The phrase with its space, as in `Meeting notes.txt` |
| `Invoices/May` | Names starting with `May` inside an `Invoices` folder |

Move one row with `↑` or `↓`, or one screen with `Page Up` or `Page Down`. Select a file and press `Enter` to open its folder with the file selected. Press `Alt+P` to preview a photo or PDF.

## What's new in Windows 0.9.0

The address bar skips folders that cannot contain a matching name or path. Resizing a pane takes fewer redraws, and photo thumbnails load in the background.

On one Windows x64 PC with 2,418,216 indexed items, the search API returned up to 51 results in a median of **4.42 ms** across 900 requests. This excludes indexing and drawing the results. [How we measured](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.md#performance)

[Shortcuts](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.md#shortcuts) · [Settings and backups](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.md#settings) · [Build from source](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.md#build) · [Release notes (Korean)](https://github.com/HSoo-Kim/folder-splitter/releases/tag/v0.9.0) · [MIT license](LICENSE)
