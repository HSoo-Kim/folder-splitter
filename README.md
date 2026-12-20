# <img src="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/app-64.png" width="32" height="32" align="absmiddle" alt=""> Folder Splitter

**English** · [한국어](README.ko.md) · [日本語](README.ja.md) · [简体中文](README.zh-CN.md) · [Windows guide](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.md)

View **up to four folders** side by side, each with its own tabs. Type part of a name or path in the address bar to find a file or folder.

> **3.00 ms for path searches** in our [Windows benchmark](#search-speed) — about one tenth of the 30.76 ms median via Everything IPC.

| Download | Requirements | First launch |
| --- | --- | --- |
| **[Windows 0.10.0 (ZIP)](https://github.com/HSoo-Kim/folder-splitter/releases/download/v0.10.0/folder-splitter-win-x64.zip)** | Windows 11 or Windows 10 version 2004 or later, x64 | Extract the ZIP and run `FolderSplitter.exe`. The .NET runtime is included. |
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

<a name="search-speed"></a>

## Search speed on Windows

We ran 30 queries against the same 2,418,216 files and folders on one Windows x64 PC. The table shows median response times for up to 51 results across 900 paired requests.

| Query type | Folder Splitter 0.9.0 | Everything 1.4.1.1032 (IPC) |
| --- | ---: | ---: |
| Paths (9) | **3.00 ms** | 30.76 ms |
| Names only (21) | 4.35 ms | **4.23 ms** |
| All queries (30) | **4.23 ms** | 4.62 ms |

Folder Splitter ranked results in the app. Everything searched an EFU file list and returned results by name over IPC. These times exclude indexing and screen rendering. [Test method and additional results](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.md#performance)

## What's new in Windows 0.10.0

Press `Ctrl+K` to connect to an SFTP server. Browse local and remote folders side by side, drag files between panes, and search by name. Double-click a supported document or code file to edit it locally. Save to the same file to send changes back to the server. If the original has changed, Auto Save pauses and keeps your local copy.

[Shortcuts](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.md#shortcuts) · [Settings and backups](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.md#settings) · [Build from source](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.md#build) · [Release notes (Korean)](https://github.com/HSoo-Kim/folder-splitter/releases/tag/v0.10.0) · [MIT license](LICENSE)
