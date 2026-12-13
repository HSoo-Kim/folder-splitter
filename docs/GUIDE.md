# Folder Splitter 0.9.0 for Windows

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
| Move several tabs to another window | `Ctrl+click` individual tabs or `Shift+click` a range, then drag the selection to the other window. Drag a group label to move the whole group. |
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
- **Filter this folder.** Press `Ctrl+F` to narrow the current listing by name, even when the command bar is hidden. `Esc` or navigating to another folder clears the filter.

### If a file is missing from search

On first launch, the app indexes names and paths on ready local fixed drives. The index does not include file contents. Later launches load the saved index while checking for changes. New files can take a few seconds to appear.

The index skips the contents of the Windows folder, `ProgramData`, each user's `AppData`, the Recycle Bin and `System Volume Information`. It also skips inaccessible paths and does not follow junctions or symbolic links. For network shares and removable drives, enter the path directly.

<a name="performance"></a>

### How we measured search time

On one Windows x64 PC, we loaded the same 0.9.0 index of 2,418,216 entries for three runs. We called `IndependentSearchBackend.QueryAsync` with six priority folders and 30 queries covering names, Korean text and partial paths. The address bar displays 50 hits and requests one extra to check for more.

We used 21 name queries and 9 path queries. Eight of the 30 had no matches in this index. Each run used a different shuffle, two warm-up passes and ten timed passes. Across 900 timed requests, the median was **4.42 ms** and the 95th percentile was **13.33 ms**. Timing includes ranking and returning up to 51 hits. It excludes startup, indexing, typing delay and drawing results. Query mix and system load can change the numbers.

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
