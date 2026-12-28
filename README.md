<div align="center">
  <a href="#download">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/readme/folder-splitter-en-dark.webp">
      <img width="100%" src="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/readme/folder-splitter-en-light.webp" alt="Folder Splitter: PC and server in one window. Up to four panes with SFTP support for Windows and macOS.">
    </picture>
  </a>
  <p><strong>Open local and SFTP server folders side by side</strong> to transfer, search and edit files.<br>Folder Splitter is an open-source file manager for Windows and macOS that shows up to four folders in one window.</p>
  <p>
    <a href="#download"><strong>Download</strong></a> ·
    <a href="#sftp"><strong>Connect to a server</strong></a> ·
    <a href="https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.md">Windows guide</a> ·
    <a href="https://github.com/HSoo-Kim/folder-splitter/blob/main/mac/README.md">Mac guide</a> ·
    <a href="https://github.com/HSoo-Kim/folder-splitter/issues">Report an issue</a><br>
    <strong>English</strong> · <a href="README.ko.md">한국어</a> · <a href="README.ja.md">日本語</a> · <a href="README.zh-CN.md">简体中文</a>
  </p>
  <p>
    <a href="https://github.com/HSoo-Kim/folder-splitter/releases/latest"><img alt="Latest Windows release" src="https://img.shields.io/github/v/release/HSoo-Kim/folder-splitter?style=flat-square&amp;logo=github&amp;color=0969da"></a>
    <a href="https://github.com/HSoo-Kim/folder-splitter/releases/tag/mac-v0.2.0"><img alt="Latest macOS release" src="https://img.shields.io/badge/macOS-v0.2.0-0969da?style=flat-square&amp;logo=apple"></a>
    <a href="https://github.com/HSoo-Kim/folder-splitter/releases"><img alt="Total downloads" src="https://img.shields.io/github/downloads/HSoo-Kim/folder-splitter/total?style=flat-square&amp;color=07837e"></a>
    <a href="https://github.com/HSoo-Kim/folder-splitter/stargazers"><img alt="GitHub stars" src="https://img.shields.io/github/stars/HSoo-Kim/folder-splitter?style=flat-square&amp;color=b8790c"></a>
    <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-388641?style=flat-square"></a>
  </p>
</div>

## Features

- **[Manage server files](#sftp).** Use `F2` to rename, `Ctrl+Shift+N` / `⇧⌘N` to create a folder and `Ctrl+Shift+.` / `⌃⇧.` to show or hide server dotfiles.
- **Keep folders in sight.** Drag the divider to give one pane more room, organize tabs into 9-color tab groups, and switch back to a single pane without closing the other tabs.
- **Save a workspace.** Reopen a project with its folders, tabs, groups and layout in place, styled with 15 built-in or custom themes.
- **Find files by name or path.** Type `Invoices/May` in the address bar or filter just the folder you're viewing. [Windows search benchmark](#search-speed)
- **Preview before opening.** Check a photo or PDF without leaving the folder.

**[New in Windows 0.10.3](https://github.com/HSoo-Kim/folder-splitter/releases/tag/v0.10.3)** · When connecting to an SFTP server, select **Remember on this PC** to save your password or SSH key passphrase in Windows Credential Manager. This is off by default. You can remove the saved sign-in in server settings.

**[New in Mac 0.2.0](https://github.com/HSoo-Kim/folder-splitter/releases/tag/mac-v0.2.0)** · Full SFTP browsing, cross-pane transfers, Server Auto Save and live server search; 9-color tab groups and Saved Groups; 15 built-in plus OKLCH custom themes; 4 interface languages; inline archive browsing and browsable Recent items.

<a id="download"></a>

## Download and install

| Download | Requirements | First launch |
| --- | --- | --- |
| **[Windows 0.10.3 (ZIP)](https://github.com/HSoo-Kim/folder-splitter/releases/download/v0.10.3/folder-splitter-win-x64.zip)** | Windows 11 or Windows 10 version 2004 or later, x64 | Extract the ZIP and run `FolderSplitter.exe`. The .NET runtime is included. |
| **[macOS 0.2.0 (ZIP)](https://github.com/HSoo-Kim/folder-splitter/releases/download/mac-v0.2.0/folder-splitter-mac.zip)** | macOS 15 or later, Apple silicon or Intel | Unzip and move the app to Applications. [Mac guide](https://github.com/HSoo-Kim/folder-splitter/blob/main/mac/README.md) · [Release notes](https://github.com/HSoo-Kim/folder-splitter/releases/tag/mac-v0.2.0) |

## Get started

Choose your language next to the globe at the top right. Press `F1` / `⌘?` for shortcuts.

1. **Open two folders.** Press `Ctrl+2` / `⌥⌘2`, click each pane in turn and choose a folder from the sidebar. Switch back with `Ctrl+1` / `⌥⌘1` to hide the other pane and keep its tabs.
2. **Copy files across panes.** Click the destination pane first. In the other pane, select files and press `Ctrl+Alt+C` / `⌃⌥C` to copy them to the pane you just left.
3. **Save your layout.** Choose **Workspaces → Save current workspace...** and give it a name. Open it later to bring back the same panes and tabs.

On Windows, the app starts when you sign in and stays in the notification area when you close the last window by default (choose **Settings → Exit** to quit). On macOS, keeping the app running in the menu bar is optional in **Settings**.

<a id="sftp"></a>

## Open local and server folders side by side (Windows & macOS · SFTP)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/readme/sftp-en-dark.png">
  <img width="100%" src="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/readme/sftp-en-light.png" alt="Lab is connected in the sidebar. The right pane shows train.py selected on the server, ready to download to the local Work folder on the left.">
</picture>

The left pane shows **`Work` on the PC**. The right pane shows **`/data/Research` on a connected SFTP test server named `Lab`**. Click **Download to local · Work** to copy the selected `train.py` to the left pane.

1. **Connect.** Press `Ctrl+2` / `⌥⌘2` to split the window, click the right pane and press `Ctrl+K` / `⌘K`. Once connected, the tab shows a server icon and the server alias.
2. **Upload or download.** Drag files or folders to the opposite pane. Confirm the source and destination before transferring.
3. **Save back to the server.** Double-click a remote document or code file to edit it on your computer (or press `F4` for the built-in editor). Keep **Server Auto Save** open and press `Ctrl+S` / `⌘S` in your local app to update the original. Saving under a different name does not upload the new file.

## Find a file

Press `Ctrl+L` / `⌘L` to search local drives and connected servers with indexing enabled. Use `Ctrl+F` / `⌘F` to filter just the current folder.

| Type in the address bar | What matches |
| --- | --- |
| `2026 budget` | Both fragments in any order, as in `Budget 2026.csv` |
| `"meeting notes"` | The phrase with its space, as in `Meeting notes.txt` |
| `Invoices/May` | Names starting with `May` inside an `Invoices` folder |
| `Lab:train.py` | Files matching `train.py` on the server named `Lab` |

Move one row with `↑` or `↓`, or one screen with `Page Up` or `Page Down`. Select a file and press `Enter` to open its folder with the file selected. Press `Alt+P` / `⇧⌘P` to preview a photo or PDF.

<details>
<summary><strong>How do I include another server folder?</strong></summary>

Connect with `Ctrl+K` / `⌘K`. Right-click empty space in a server folder and choose **Include current folder in search**. To select several locations, enter one absolute path per line under **Search folders** in server settings. Leave it blank to search the start folder. Folders without live notifications are checked in rotation.

</details>

<a id="search-speed"></a>

## Search speed on Windows

For path queries, the median was **3.00 ms** in Folder Splitter and **30.76 ms** via Everything IPC. For name-only queries, Everything was slightly faster.

<details>
<summary><strong>Benchmark results and methodology</strong></summary>

We ran 30 queries against the same 2,418,216 files and folders on one Windows x64 PC. The table shows median response times for up to 51 results across 900 paired requests.

| Query type | Folder Splitter 0.9.0 | Everything 1.4.1.1032 (IPC) |
| --- | ---: | ---: |
| Paths (9) | **3.00 ms** | 30.76 ms |
| Names only (21) | 4.35 ms | **4.23 ms** |
| All queries (30) | **4.23 ms** | 4.62 ms |

Folder Splitter ranked results in the app. Everything searched an EFU file list and returned results by name over IPC. These times exclude indexing and screen rendering. [Test method and additional results](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.md#performance)

</details>

## Development and support

[Build for Windows](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.md#build) · [Build for macOS](https://github.com/HSoo-Kim/folder-splitter/blob/main/mac/README.md) · [Shortcuts](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.md#shortcuts) · [Settings and backups](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.md#settings)

When [reporting an issue](https://github.com/HSoo-Kim/folder-splitter/issues), include your OS, app version and steps to reproduce it. Folder Splitter is available under the [MIT license](LICENSE).
