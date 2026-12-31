# Folder Splitter 0.10.4 for Windows

[← Overview and downloads](../README.md) · **English** · [한국어](GUIDE.ko.md) · [日本語](GUIDE.ja.md) · [简体中文](GUIDE.zh-CN.md)

Choose a language next to the globe at the top right. Press `F1` for the in-app shortcut list.

[Panes and tabs](#panes) · [Search](#search) · [Files](#files) · [Shortcuts](#shortcuts) · [Settings and backups](#settings) · [Build](#build)

<a name="panes"></a>

## Panes, tabs and windows

Press `Ctrl+1` through `Ctrl+4` to change the layout. The arrow beside the three-pane button offers layouts with one large pane and two smaller ones. Drag a divider to resize a pane or choose `Equal size` to reset the dividers.

| To do this | Try this |
| --- | --- |
| Look inside another folder without leaving your tab | Middle-click a folder or use `Ctrl+Enter` to open it in a background tab. `Ctrl+Shift+Enter` switches to the new tab. |
| Open the same folder twice | Right-click the tab and choose `Duplicate tab`. `Ctrl+T` creates a blank tab ready for an address. |
| Split a pane with a tab | Drag the tab to the edge of a file list. Drop it in the center to move it to that pane. Follow the blue preview or press `Esc` to cancel. |
| Move several tabs to another window | In the tab strip or the all-tabs list, `Ctrl+click` individual tabs or `Shift+click` a range, then drag the selection to the other window. Drag a group label to move the whole group. |
| Return to a folder often | Press `Ctrl+D` to add it to Favorites. Drag to reorder. On first launch, the app imports folders pinned in File Explorer. Use `Manage...` to import again or export favorites. |

### Pins, groups and workspaces

- **Pin a tab** to move it out of its group and to the front of the tab strip. Click the pin to unpin it. `Ctrl+W` can still close a pinned tab.
- **Group tabs** from a tab's context menu. Choose a name and color, then click the label to collapse or expand the group. Choose `Save group` on the group menu to add it to `Saved groups` in the sidebar. While the group is open, its saved copy tracks the name, color, order and folder in each tab.
- **Save a workspace** to remember the current window's layout and tabs together. All windows share the workspace list. Opening one changes only the window where you selected it.

`Close group` keeps the saved copy. `Delete group` in the group editor closes the tabs and deletes the saved copy. In that case `Ctrl+Shift+T` restores the tabs only. Removing a saved copy from the sidebar leaves open tabs in place.

A pane holds up to 32 tabs and a group holds up to 12. You can save 30 groups, 20 workspaces and 100 favorites.

<a name="search"></a>

## Address bar and folder filter

- **Search across folders.** Press `Ctrl+L` and type part of a name. Every space-separated term must occur in the name, in any order and case. Quotes preserve spaces, as in `"meeting notes"`.
- **Narrow by path.** `Invoices/May` joins the end of a folder name to the beginning of an item name inside it. Type a full folder path to go there directly.
- **See more results.** The list starts with up to 50 matches. Choose `Show more results` to see up to 200, then 500. Choosing a file opens the containing folder and selects the file. Middle-click a result to open it in a new tab.
- **Filter this folder.** In `Ctrl+F`, try `ext:pdf`, `ext:pdf,ppt,pptx`, `report ext:pdf,pptx`, `-ext:csv` (exclude CSV) or `ext:.` (no extension). All name fragments must match. Extensions are alternatives, matched exactly after the last dot, ignoring case.
- **Filter by extension.** Click the funnel beside search or press `Ctrl+Shift+F`. Check one or more extensions to include or exclude them immediately. Counts cover the whole folder, not just matches. Click × on a filter to remove it, or **Clear extensions** to keep only the name query. Right-click selected files to show or exclude their extensions.
- **Presets and tabs.** Choose documents, presentations, data, code, images or archives, or save the current include or exclude list under a name. Saved presets are shared across windows. Each tab and pane keeps its own filter, even for the same folder. SFTP filters the loaded listing without another request. Both shortcuts work with the command bar hidden. Press `Esc` in the file list or navigate to another folder to clear the filter.

### Open a server folder (SFTP)

Double-click or press **Enter** to open a supported server file in its associated local app (including legacy PPT, DOC and XLS). Code opens as text, never as a program. Open only files you trust. Keep **Server Auto Save** open. **Ctrl+S** in the local app updates the original; **Save As** to a different file does not. Close the document in the app, check the saved time, then choose **Finish editing**.

Choose **Reconnect** after a disconnect. Auto Save stops on a conflict. Choose **Open working folder** to compare files or **Keep copy and stop** to retain your edits under `%LOCALAPPDATA%\FolderSplitter\ServerEdits`. **Local app editing** has no fixed size limit. Allow room for the working file and a temporary upload copy on your PC, and for the original and replacement on the server. **F4** opens the built-in text editor for files up to 4 MB. Executables and shortcuts are not launched.

Before replacing the original, Folder Splitter checks that the upload matches your edits and that the original hasn't changed. If the server allows a separate SSH connection and `sha256sum`, only the SHA-256 values travel back. Otherwise, Folder Splitter reads both files over SFTP to verify them. A mismatch stops the save.

Use **… → Show hidden server items** or **Ctrl+Shift+.** to toggle names beginning with a dot, such as .env and .git. This setting persists across all server tabs and searches. It does not change Windows Explorer or the files on the server.

Right-click the server list or choose **…**. Use **Ctrl+Shift+N** for a new folder, **F2** to rename, and **Ctrl+C / Ctrl+V** to copy within Folder Splitter. **Ctrl+X / Ctrl+V** moves items only within one server. Copies to another server or a local folder keep the originals.

**Delete** asks before moving items to **.foldersplitter-trash** in the current folder. This uses server space, not the Windows Recycle Bin. Press **Ctrl+Z** in that folder to restore. After reconnecting, choose **Open this folder's trash**, then right-click a batch to restore it. Conflicting names are never overwritten. **Shift+Delete** permanently removes the selection and all its contents after confirmation.

- Choose **Connect to server** in the sidebar or press `Ctrl+K`. Enter an alias and the actual host, or import a simple Host entry from an SSH config file. Verify the host key fingerprint with the server administrator before accepting it. Restored tabs stay disconnected until you connect. If the host key changes, the connection is blocked. After confirming the change with your administrator, open **Edit server**, choose **Verify a new fingerprint from the administrator**, paste the fingerprint they provided, and click **Verify and save**. The old pin is retained until authentication succeeds.
- On Windows, **Remember on this PC** saves the server password or key passphrase in Windows Credential Manager after a successful connection. This is off by default. Other apps running under the same Windows account can read it, so leave it off on shared accounts. Choose **Edit server → Forget saved sign-in → Save** to clear it. Removing the server also clears it.
- Use `Ctrl+2` for side-by-side **Local** and **Server** panes. Server tabs show a server icon and alias. Drag files or folders between panes or press `Ctrl+Alt+C`. **Upload** copies to the server; **Download** copies to the PC. Choose another folder with the arrow beside Download. Check both locations before confirming. For a name conflict, keep both or skip the item. You can apply either choice to the remaining duplicate files. Confirm **Back up and replace** for each file you want to update. The previous version is kept beside it as `.bak`, `.bak.2` and so on. Updating a server file requires atomic replacement support.
- Enable file-name search in server settings. Enter one absolute path per line in **Search folders**, or leave it blank to search the start folder. The start folder still opens when you connect. You can also right-click empty space in a server folder and choose **Include current folder in search**. Use `/` for the entire readable server. The scan skips trash and virtual system folders and does not follow symbolic links.
  Folder Splitter indexes names and paths, not contents, on this PC after connecting. The status bar shows progress and skipped items. With `Ctrl+L`, `train.py` searches local drives and connected, indexed servers. `121.5:train.py` searches only the server named `121.5`. `Ctrl+F` filters the current folder.
  While connected, the index automatically picks up files created, renamed, moved or deleted outside the app. Folders without live notifications are checked in rotation, so changes may take longer to appear. Reconnecting catches up on offline changes. For a full rescan, choose **Servers → alias → Refresh search index**.

### If a file is missing from search

On first launch, the app indexes names and paths on ready local fixed drives. The index does not include file contents. Later launches load the saved index while checking for changes. New files can take a few seconds to appear.

The index skips the contents of the Windows folder, `ProgramData`, each user's `AppData`, the Recycle Bin and `System Volume Information`. It also skips inaccessible paths and does not follow junctions or symbolic links. For network shares and removable drives, enter the path directly.

<a name="performance"></a>

### How we measured search time

The [README comparison](../README.md#search-speed) measures time to the first page of matches on one Windows x64 PC on December 14, 2026 (KST). We requested up to 51 results because the address bar shows 50 and checks for one more. Timing excludes startup, indexing, typing delay and screen rendering.

- **Same items.** We exported a snapshot of Folder Splitter’s index to [Everything 1.4.1.1032 x64](https://www.voidtools.com/downloads/) as an [EFU file list](https://www.voidtools.com/support/everything/file_lists/). All 2,418,216 paths and types matched, including 2,164,576 files and 253,640 folders.
- **Different ways to fetch results.** Folder Splitter 0.9.0 called `IndependentSearchBackend.QueryAsync` in process with six priority folders and ranked by relevance. Our test client requested name-sorted results from Everything over IPC, using `path:` for path fragments. That time includes the IPC round trip. Results describe this setup and cannot establish either app’s desktop UI speed or performance on a live NTFS index.
- **Paired runs.** We shuffled 21 name queries and 9 path queries with seeds 42, 683 and 2026. Each run included two warm-up passes and ten timed passes. Each program went first equally often. The table pools 900 requests per program. Comparing each query’s median separately, Folder Splitter was faster for 14 queries and Everything for 16.

#### Checking the path results

Eight queries had no matches, including five path queries. Restricting the comparison to the four paths with hits gave medians of **3.03 ms** for Folder Splitter and **30.91 ms** for Everything IPC.

We also sampled 48 name fragments and 48 path fragments with matches from the index. For two path queries the first pages returned different counts. The other 46 had medians of **2.72 ms** and **31.53 ms** respectively. Including all 48 gave 2.72 ms and 31.47 ms. The complete, untruncated sets of paths and types agreed for all 126 queries. The first pages can differ because of ranking and path selection rules.

#### Standalone timing and data

In a separate 900-request run with Folder Splitter alone, the median was **4.42 ms** and the 95th percentile was **13.33 ms**. The paired run supplies the README figures. [View the summary by run and query type](search-evidence/windows-0.9.0-summary.csv). Medians use the two middle times for even sample counts. The 95th percentile uses the nearest rank.

<a name="files"></a>

## File operations and previews

**A drop can move the original file.** Check the drop indicator before releasing the mouse.

| Drop target | Result |
| --- | --- |
| Insertion marker between tabs or at a tab edge | Opens a new tab. Files are selected in their containing folder. The originals stay in place. |
| Center of an outlined tab | Sends items to that folder. Windows normally moves on the same drive and copies across drives. Hold `Ctrl` to copy or `Shift` to move. |
| Favorites list or heading | Adds a folder to Favorites. |

`Ctrl+click` files in several visible panes or windows and drag one to take them together. **Renaming or deleting a file in Recent items affects the original.** Windows handles replacements and name conflicts.

- **Compare folders.** Open two folders and click `⇄`. Review and select items present on one side only, newer files or files of different sizes. Compare and copy operations use the previously active pane, falling back to the lowest-numbered other visible pane.
- **Extract all.** Select a ZIP file or browse inside it, click `Extract all`, and choose a destination. The extracted folder opens in the same tab unless you clear `Show extracted files when complete`. The command also appears in `Pane options` and works with other archive formats that Windows supports, including 7z, RAR and TAR.
- **Rename a batch.** Select two or more items and choose `Rename`. Replace text or use a regular expression, add sequence numbers with `{n}` and review the new names before applying them.
- **Preview a file.** Press `Alt+P` and select a photo or PDF. Scroll over a PDF to turn pages. `Pin` keeps one file visible. `New window` opens a separate preview, up to eight per main window. Office and other formats depend on installed Windows preview handlers. Use `View → Details pane` for file properties.

<a name="shortcuts"></a>

## Keyboard and mouse shortcuts

### Windows and panes

| Key | Action |
| --- | --- |
| `Ctrl+1`, `Ctrl+2`, `Ctrl+3`, `Ctrl+4` | Switch layout |
| `F6` | Move to the next pane |
| `Shift+F6` | Move to the previous pane |
| `Alt+1`, `Alt+2`, `Alt+3`, `Alt+4` | Go to that pane |
| `Ctrl+N` | Open the active folder in a new window |
| `Win+Alt+E` | Show windows or hide them again |
| `Ctrl+Shift+E` | Collapse or expand the folder tree |
| `Ctrl+Shift+F11` | Pin / unpin the top toolbar |
| `F1` | Shortcut help |

### Tabs and groups

| Key | Action |
| --- | --- |
| `Ctrl+T`, `+` | New blank tab |
| `Ctrl+Enter` / `Ctrl+Shift+Enter` | Open a selected folder in a background tab or switch to it |
| `Ctrl+W`, tab ×, middle-click a tab | Close tab |
| `Ctrl+W` in a pane with no tabs | Close that split (keep at least one pane) |
| `Ctrl+Shift+T` | Restore the last closed tab or empty split |
| `Ctrl+Tab`, `Ctrl+Shift+Tab` | Next/previous tab |
| Mouse wheel or wheel tilt over the tab row | Previous/next tab |
| `Ctrl+Shift+PageUp`, `Ctrl+Shift+PageDown` | Move the current tab left/right, across group boundaries |
| `Ctrl+Shift+F6` | Focus the tab strip and use arrows to reach a tab or group |
| `Alt+Shift+C` | Add a new tab to the active tab's group |
| `Alt+Shift+W` | Close the active tab's group as one undoable step |
| `Apps` / `Shift+F10` | Open the focused tab or group menu |
| `Enter` / `Space` | Collapse or expand the focused group |

### Search and navigation

| Key | Action |
| --- | --- |
| `Ctrl+L`, `Alt+D` | Select the address bar |
| `↑` / `↓` | Move one row in address bar results |
| `Page Up` / `Page Down` | Move one screen in address bar results |
| `Enter` | Use the highlighted result or load more matches |
| `Esc` | Dismiss suggestions or clear the folder filter |
| `Ctrl+F` | Filter in this folder (opens a filter box when the command bar is hidden) |
| `Ctrl+Shift+F` | Extension filter and presets |
| `Alt+Left`, `Alt+Right`, `Alt+Up` | Back/forward/parent folder |
| Mouse back/forward buttons | Back/forward in the pane under the pointer |
| Right-click back or forward | Recent locations |
| `Ctrl+D` | Add the current folder to favorites |
| `F5` | Refresh |

### Files and previews

| Key | Action |
| --- | --- |
| `Ctrl+C`, `Ctrl+X`, `Ctrl+V` | Copy/cut/paste selected files |
| `Ctrl+Shift+C` | Copy the selected items' paths (current folder if nothing is selected) |
| `Ctrl+Alt+C`, `Ctrl+Alt+X` | Copy / move the selection to the other pane |
| `Ctrl+Alt+O` | Open the current folder in the other pane |
| `F2` | Rename selected file |
| `Ctrl+Shift+N` | New folder |
| `Delete` | Delete selected items according to Windows settings |
| `Alt+P` | Show / hide the preview pane |

<a name="settings"></a>

## Settings and backups

### Sign-in and exit

- The default session starts at sign-in. In `Settings`, control `Start Folder Splitter with Windows` and `Keep running in the notification area when closed` separately. `Win+Alt+E` brings windows forward. Press it again while the app is in front to hide all windows, or minimize them if the tray option is off.
- The `Win+E` shortcut, folder context menu and default folder handler are optional and apply to the current Windows account. Existing File Explorer tabs are not imported.
- `Settings → Exit` saves and closes all windows. Use it before replacing the executable or backing up the session.

### Appearance and memory

Select one of 15 themes or `Custom colors…` at the top right. `Settings → Font and text size` also applies to file lists. The `View` menu controls row spacing and the active pane outline. **Hidden items and file name extensions also affect Windows File Explorer.**

The default threshold under `Settings → Memory cleanup` is a 100 MB increase in private memory since startup. When all windows are hidden or minimized and the app is idle, it can save the session and restart. Adjust the threshold or switch it off.

### Local data

| Contents | Default location |
| --- | --- |
| Windows, tabs, groups, favorites, workspaces and preferences | `%LOCALAPPDATA%\QuadExplorer\session.json` |
| Name and path index | `%LOCALAPPDATA%\FolderSplitter\Search\paths.v1.index` |

Search ranking considers the current folder, open tabs, favorites and folder visits. The session records paths and visit counts for up to 100 folders. Clear these with `Settings → Forget frequently opened folders`.

Before downgrading, copy `session.json` to a safe location. Saving in 0.8.20 loses extra windows and tab groups. When loading a legacy single-window session, the app tries to create `session.json.pre-multiwindow.bak` once. This backup contains the original session before migration.

To use a separate session, pass the settings file and folders to open in PowerShell.

```powershell
.\FolderSplitter.exe --session C:\Work\folder-session.json C:\Projects D:\Research
```

This example puts `folder-session.search.index` beside the settings file. The folders open in new tabs in the active pane. File operations in a separate session still affect the original files.

### Updates

With `Check for new versions` enabled, the app requests the latest release from GitHub at launch, hourly and when you bring the window back at least 15 minutes after the last check. It does not send file lists or search queries.

Installation starts only when you click `Update`. If automatic installation is enabled and the executable is writable, the app downloads the ZIP and compares its SHA-256 with GitHub's digest. A mismatch stops the replacement. If automatic installation is off or the file is not writable, the release page opens.

<a name="build"></a>

## Build from source

Use Windows 11 or Windows 10 version 2004 or later (x64) with the .NET 10 SDK. Run these commands from the repository root in PowerShell.

```powershell
.\build.ps1              # Release build and session and search tests
.\build.ps1 -UiTests     # Add favorites and native UI tests
.\build.ps1 -Publish     # Create the executable and ZIP
```

Publishing produces `artifacts/FolderSplitter/FolderSplitter.exe` and `artifacts/folder-splitter-win-x64.zip`. UI tests require a signed-in Windows session and run on a separate private desktop.

[Application source](../src/FolderSplitter) · [Tests](../tests) · [0.9.0 verification (Korean)](VERIFICATION.md) · [Historical search benchmarks](search-evidence/benchmark.md) · [MIT license](../LICENSE)
