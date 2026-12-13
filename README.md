<div align="center">

<img src="src/FolderSplitter/Assets/app.png" width="96" alt="Folder Splitter icon">

# Folder Splitter

**Up to four folders in one window, each pane with its own tabs. Find anything by typing a fragment.**

<p>
  <a href="https://github.com/HSoo-Kim/folder-splitter/releases/latest/download/folder-splitter-win-x64.zip"><img src="https://img.shields.io/badge/Download-Windows%20x64-000000?style=for-the-badge&logo=data:image/svg%2Bxml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCI%2BPHBhdGggZmlsbD0iI2ZmZiIgZD0iTTAgMGgxMS4zNzd2MTEuMzcySDB6bTEyLjYyMyAwSDI0djExLjM3MkgxMi42MjN6TTAgMTIuNjIzaDExLjM3N1YyNEgwem0xMi42MjMgMEgyNFYyNEgxMi42MjN6Ii8%2BPC9zdmc%2B" alt="Download Folder Splitter for Windows" /></a>
  <a href="https://github.com/HSoo-Kim/folder-splitter/releases/download/mac-v0.1.5/folder-splitter-mac.zip"><img src="https://img.shields.io/badge/Download-macOS-000000?style=for-the-badge&logo=apple&logoColor=white" alt="Download Folder Splitter for Mac" /></a>
  <a href="https://github.com/HSoo-Kim/folder-splitter/releases/latest"><img src="https://img.shields.io/github/v/release/HSoo-Kim/folder-splitter?style=for-the-badge&label=Release&color=007ec6" alt="Latest release" /></a>
  <a href="https://github.com/HSoo-Kim/folder-splitter/releases"><img src="https://img.shields.io/github/downloads/HSoo-Kim/folder-splitter/total?style=for-the-badge&label=Downloads&color=1E90FF" alt="Total downloads" /></a>
  <a href="https://github.com/HSoo-Kim/folder-splitter/stargazers"><img src="https://img.shields.io/github/stars/HSoo-Kim/folder-splitter?style=for-the-badge&label=Stars&logo=github&logoColor=white&color=000000" alt="GitHub Stars" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-3DA639?style=for-the-badge" alt="License MIT" /></a>
</p>

<p>
  <b>English</b> ·
  <a href="README.ko.md">한국어</a> ·
  <a href="README.zh-CN.md">简体中文</a> ·
  <a href="README.ja.md">日本語</a>
</p>

<img src="docs/images/folder-splitter-overview-en-v0.8.4.png" alt="Folder Splitter showing four panes with independent tabs" width="100%">

</div>

A Windows file manager built on the native Shell file list (`IExplorerBrowser`). It doesn't modify or replace `explorer.exe` and runs as a separate app.

## Key Capabilities

| Feature | What it does |
|---|---|
| **Fast search** | Type name or path fragments into the address bar. An index the app keeps itself typically answers in about 10 ms across 2.3 million paths, with no Everything install and no file contents read. [Details](#the-address-bar-is-a-search-box) |
| **Four panes with independent tabs** | Keep source, destination and reference folders side by side. Middle-click or `Ctrl+Enter` opens a folder in a new tab; drag tabs between panes, or to an edge to split. |
| **Chrome-style tab groups** | Collect up to 12 tabs in a named, colored group, collapse it or save it to the sidebar. While dragging, pause 0.3 s at a group's end to add to it. Pin the tabs you always keep. |
| **Multiple windows** | `Ctrl+N` opens another window. Drag tabs and groups between windows, or drop outside to tear one off; every window returns on the next launch. |
| **Cross-window file dragging** | Ctrl-click files and folders in several visible panes or windows, then drag them together. |
| **Undo for closed tabs and panes** | `Ctrl+Shift+T` restores the last closed tab or split with its position and proportions. Each pane also has its own undo. |
| **In-place preview** | View images and multi-page PDFs beside the list. Pin a file, or open previews in separate windows to compare. |
| **Folder comparison and cleanup** | Find files that exist on one side only, are newer or differ in size, then copy or move them to the other pane. Batch renames show every new name first. |
| **Session and workspace restore** | Tabs, groups and layout restore on launch. Save named workspaces, and bring the app back from anywhere with `Win+Alt+E`. |
| **Update notices** | When a new release supplies a summary, see its key changes with an update or download button at the bottom right. |
| **Native behavior, custom look** | Windows context menus, drag and drop and copy dialogs stay native. Choose from 15 themes or your own colors, fonts, row spacing and an optional command bar. |

[Full feature list](#features)

## Quick Start

1. Download [folder-splitter-win-x64.zip](https://github.com/HSoo-Kim/folder-splitter/releases/latest/download/folder-splitter-win-x64.zip) (Windows 11, or Windows 10 version 2004 or later, x64).
2. Extract it and run `FolderSplitter.exe`. There is nothing to install; the .NET runtime is bundled.
3. Type a name fragment into a pane's address bar, or pick a folder from the sidebar.

**Mac:** download [folder-splitter-mac.zip](https://github.com/HSoo-Kim/folder-splitter/releases/download/mac-v0.1.5/folder-splitter-mac.zip) (macOS 15 or later, Apple silicon or Intel), move **Folder Splitter** to Applications, and open it. macOS says it was not opened: click **Done** (not Move to Trash), then System Settings ▸ Privacy & Security ▸ **Open Anyway** (bottom of the page) ▸ password ▸ **Open Anyway** again. Details: [release notes](https://github.com/HSoo-Kim/folder-splitter/releases/tag/mac-v0.1.5) · [mac/README.md](mac/README.md).

Early versions aren't code-signed, so Windows may warn that it can't verify the publisher. Development and testing happen on Windows 11.

## The address bar is a search box

You don't need the full path. Type **any fragment you remember** into the address bar and matching folders and files appear as you type. Join folder and file name fragments with `/`, such as `shared/monthly`, to narrow the results.

![Typing 'shared/monthly' into the address bar shows folder and file candidates immediately](docs/images/folder-splitter-search-en-v0.8.4.png)

- Choose a **folder** to go there; choose a **file** to open its folder with that file selected.
- Results show the same icons as the file list, including marks that other programs add to them, such as a sync status or a document-security lock.
- Use Up/Down to move one row or Page Up/Page Down to move one screen at a time. Press Enter or click a result to select it. Results near the current folder, open tabs, favorites and recently closed tabs come first, then those inside folders you open often (three times or more).
- The list starts with the 50 best matches. If there are more, choose **Show more results** (press Down to the last row and Enter, or click it) to see up to 200, then up to 500. After that, type more of the name to narrow the search.
- Local drives are indexed by the app itself, so no separate tool such as Everything is needed. File contents are never read.

### How to search

Say you are looking for `D:\Research\KMA500m_15min_shared_20261020\Raw_data_15min_rain\rn_15m_2022_08.nc`:

| Type | Rule | Finds |
|---|---|---|
| `rn 2022_08` | Space-separated fragments must **all appear in the name**. | `rn_15m_2022_08.nc` |
| `nc 15m 2022` | **Order doesn't matter**, and fragments can come from the middle of the name. | `rn_15m_2022_08.nc` |
| `.NC 2022_08` | Case doesn't matter. | `rn_15m_2022_08.nc` |
| `shared_2026` | Folders are found by name fragments too. | the `KMA500m_15min_shared_20261020` folder |
| `15min_rain/rn_15m` | Join with `/` to follow the path: the first fragment is the end of a folder name, the next is the start of an item inside it. | the `rn_15m_…` files |
| `"meeting notes"` | Wrap names that contain spaces in quotes. | `meeting notes.docx` and so on |

Space-separated fragments are matched against each file's or folder's **own name**. Mixing a parent folder's name with a file-name fragment, as in `shared nc`, therefore finds nothing; use only file-name fragments (`rn nc`) or join the path with `/`.

### Search speed

**Across about 2.3 million paths a search typically takes 10 ms, and 95% finish within 31 ms.** (0.7.17, measured 2026-10-23)

| Query type | Typical (p50) | 95th percentile (p95) |
|---|---:|---:|
| Name fragments | 9.4 ms | 22.2 ms |
| Name fragments, different case | 9.4 ms | 22.0 ms |
| Partial paths (`folder/name`) | 11.5 ms | 12.7 ms |
| Korean partial path | 16.1 ms | 16.5 ms |
| Short terms with very many matches | 32.8 ms | 95.3 ms |
| Terms with no match | 8.0 ms | 8.1 ms |
| **Overall** | **9.6 ms** | **31.0 ms** |

Measured over the whole C drive (index exclusions applied, 2,298,670 paths) with 37 queries, top 100 results and 6 priority folders: 3 warm-up passes, then 5 measured passes (185 calls). Ryzen 9 9950X, Windows 11. Building the index took about 26 s and loading the saved index 0.25 s.

**Compared with Everything** (2026-10-21, earlier engine, about 3.72 million paths without exclusions): overall p95 was 62.1 ms for Folder Splitter and 164.6 ms through Everything, while Everything was faster for short terms with very many matches (68.8 ms vs 7.1 ms). The engine and index scope have changed since, and the Everything comparison has not been repeated. [Method and full results](docs/search-evidence/benchmark.md)

### Lightweight

| Item | Value |
|---|---|
| App memory (just after launch, 4 panes) | about 280 MB |
| CPU while idle | under 1% |
| Search index memory | about 150 MB (about 2.3 million paths) |
| New files reach search | in 2–3 seconds |

Constantly changing system folders (Windows, `ProgramData`, `AppData` and so on) are not indexed, and changes are applied in batches, so the app uses almost no CPU while idle. Figures are from the developer's PC and depend on the number of files; memory can grow somewhat over a long session (about 460 MB after several hours here). 0.7.14 used about 1.2 GB on the same PC just after launch.

## Features

### Panes and tabs
- **1 to 4 panes**: Switch from the top bar or with `Ctrl+1`–`Ctrl+4`. Three panes can also be arranged 2:1 side by side or top and bottom.
- **Resizing**: Drag the dividers; `Equal size` evens them out again.
- **Tabs per pane**: Each pane has its own tabs. `+` or `Ctrl+T` opens a blank tab ready for typing; to open the same folder again, right-click the tab → `Duplicate tab`. Closed tabs can be reopened.
- **Folders in new tabs**: Folders open in background tabs with middle-click, the native right-click menu's **Open in new tab**, Ctrl+double-click or Ctrl+Enter; add Shift to the Ctrl gesture to switch to the new tab. Sidebar, folder tree, breadcrumb and address-search entries also accept middle-click or Ctrl+click. Related tabs open after their opener and join its group while room remains. Drop folders or files between tabs or on a tab's edge to open them at the insertion marker (files are selected in their folder); these drops only open locations and never move source items. Hover over a tab while dragging to select it before dropping into its native file list.
- **Drop into a tab's folder**: Drop files or folders on the middle of a tab to put them in that tab's folder; the tab is outlined while it will take the drop. Windows handles it as a drop in File Explorer: items on the same drive move, items from another drive are copied, Ctrl copies and Shift moves, a right-drag asks, and Windows' progress, conflict prompts and Undo apply. Blank and **Recent items** tabs do not take drops.
- **Tab groups**: Right-click a tab to create or join a named, colored group (up to 12 tabs); a new group opens its name editor immediately. Click its chip, or press Enter/Space while the chip is focused, to collapse or expand it. Collapsed groups remain reachable from the tab list; Ctrl+Tab and the mouse wheel skip their hidden tabs. Group names, colors and collapsed state restore with sessions and workspaces. The chip menu also renames, recolors, ungroups, moves and closes groups; unavailable move targets explain why in a tooltip. Closing a group is one undoable action; undo restores its members, name, color and selected tab together. A single reopened tab rejoins its original group if that group still exists and has room.
- **Pinned tabs**: The tab menu pins or unpins one tab or the multi-selection. Pins keep their folder icon and fitted name, followed by a small monochrome pin in place of the close button; click that pin to unpin. They remain a visible prefix when groups collapse or other tabs overflow. Names shrink with ellipsis first, falling back to icon plus pin only in the narrowest strips; hovering the name shows the folder path and hovering the pin shows `Unpin tab`. Pinning removes group membership; adding a pin to a group unpins it. Dragging into or out of the pinned prefix pins or unpins the tab. Moving to another pane or window keeps the pin. Ctrl+W and middle-click still close pins, while `Close other tabs` keeps them. Pins count toward the 32-tab limit and restore with sessions, workspaces and memory cleanup restarts.
- **Group editor**: Tinted folder pills keep the group's hue legible in light, dark and custom themes. The rounded editor opens with its name field focused and shows nine color choices. `Alt+Shift+C` adds a tab to the active tab's group; `Alt+Shift+W` closes that group as one undoable step. Both explain when the active tab has no group. A saved group's editor also offers `Delete group`, which closes its tabs in one undoable step and removes the saved copy; undo restores the tabs but not the deleted saved copy.
- **Group close confirmation**: The chip editor's `Close group` and `Alt+Shift+W` ask before closing the group's tabs; Enter confirms, while Esc, Cancel or the dialog's close button leave the group unchanged. `Ctrl+Shift+T` restores a closed group in one step. `Don't ask again` applies to every window and is saved with the session; restore the prompt in Settings → `Confirm before closing a group`. The editor's `Delete group` always asks because undo cannot restore the saved copy. Pane/window closure, moving groups, loading workspaces and other tab-closing commands do not show this extra prompt.
- **Multi-tab selection**: Ctrl+click adds or removes a tab from the active pane's selection; the viewed tab stays selected. Shift+click selects the visible range from the last plain/Ctrl-clicked tab, skipping collapsed groups. Inactive selected tabs have a quieter inset highlight. A plain click, tab switch, Esc in the strip, or tab removal clears the selection. Right-click a selected tab to group, ungroup, move or close the selected tabs together; Duplicate still affects only the clicked tab. Closing several tabs is one undo/redo step, restoring their previous positions and group membership when possible. Drag any selected tab to move the whole selection; capacity failures leave every source tab in place.
- **Saved groups**: Check `Save group` in a group chip's menu to keep it in the shared `Saved groups` sidebar section under Favorites. Names, colors, member order and member folder navigation stay synchronized while the group is open; closing it keeps the saved copy. Clicking a saved entry focuses its existing group, even in another browser, or opens the entire group in the active pane if there is room. The sidebar menu opens it in a new browser, renames it or deletes the saved copy without closing an open group. Up to 30 saved groups are listed newest first. Missing folders open with the usual navigation error instead of silently disappearing.
- **Tab width and tab list**: Tabs grow and shrink with the folder name, and a lone tab shows more of a long name. With many tabs they shrink evenly; when they still do not fit, the `▾` button next to `+` lists every tab.
- **Tab drag and drop**: Drag a tab or group chip along any pane's strip; an insertion marker shows the destination. A tab dropped between group members, or immediately right of an expanded chip, joins that group. A group chip always moves its members together. Drop near a file-list edge to split in that direction, or in another pane's center to move there. Empty panes accept tabs and groups too. Press Esc to cancel a drag.
- **Group join by pausing**: Pause for 0.3 seconds over the right half of a group's last tab or its trailing gap to append to the group; pausing over the right half of a collapsed chip appends without expanding it. Until then the drop stays after the group. A chip's left half always inserts before the group and never joins. While waiting, the insertion marker fills upward in the group color; small pointer jitter within the same target does not restart the wait. When joining is armed, the group chip and member underlines are highlighted and an opaque, group-tinted tab-shaped slot shows where the tabs will land, hiding any tab beneath it. A collapsed chip also shows the incoming count as `+n`. The drag label says which group will receive the drop, or that it will open new tabs. The same rules apply to folder/file drops and tab selections from other panes or windows, up to the group's 12-tab limit.
- **Keyboard tab access**: `Ctrl+Shift+F6` focuses the active pane's tab strip. Arrow keys reach tabs and group chips; Enter/Space selects a tab or toggles a chip. Apps or `Shift+F10` opens the focused item's menu below it. `Ctrl+Shift+PageUp` / `Ctrl+Shift+PageDown` moves the current tab left/right, entering or leaving groups at their boundaries. Existing `F6` / `Shift+F6` pane navigation is unchanged.
- **Related tabs**: Duplicating a tab puts its copy immediately after it in the same group. Folder-opening gestures and menus append consecutive openings to the active tab's related run and inherit its group while room remains. When a group is full, new folders open ungrouped immediately after that group. A pinned opener's related tabs always open unpinned after the pinned prefix. External folder/file drops over pins likewise insert after the prefix; hovering over a pin still switches to it.
- **Empty panes**: New split panes start empty. Type an address or click a sidebar shortcut to open a folder.
- **Active pane retention**: Switching to one pane keeps the active pane; if it has no tabs, a visible pane with tabs is kept instead. Hidden panes retain their tabs.
- **Pane navigation**: `F6` goes to the next pane and `Shift+F6` to the previous one, wrapping around. `Alt+1` to `Alt+4` jump straight to that pane; if it isn't open, the status line says so.
- **Split closing and restore**: `Ctrl+W` closes a tab. Press it again when the pane has no tabs to collapse that split; the final pane stays open. `Ctrl+Shift+T` reverses the close order: restore the empty split at its original position and proportions, then press again to restore its tab. Choosing a new layout clears earlier split-restore records.
- **Readable shortcut help**: `?` or `F1` opens a themed guide with category navigation and separate shortcut/description columns. It follows your font settings and wraps on narrow windows.
- **Two kinds of close history**: The circular undo/redo buttons beside each pane's filter box reopen only that pane's closed tabs. The pair at the top right, left of `Settings`, covers every tab and split closed in any pane and matches `Ctrl+Shift+T`. Restoring from either never brings the same item back twice. Hover any of them for its scope and shortcut.

### Navigation and search
- **Address-bar search**: Type part of a name to find it across all local drives instantly. [Details](#the-address-bar-is-a-search-box)
- **Basic navigation**: Path input with autocomplete, back/forward/up, and the mouse side buttons.
- **Path buttons**: The address bar shows each folder as a button (`C: › Users › …`). Click one to go there, or click `›` for its subfolders. Click an empty spot or press `Ctrl+L` to type a path or search as before.
- **Recent locations**: Right-click the back or forward button for the folders this tab has visited.
- **Folder browser**: The folder icon beside the address bar opens a folder picker.

### Sidebar
- **Quick access**: User folder, Desktop, Downloads, Documents, Recent items, This PC and Recycle Bin. Clicking opens in the active pane (blue line at the top). `Recent items` lists recently opened files and folders, newest first, as in File Explorer. They are the files themselves, not shortcuts: dragging, copying and `Copy path` hand over the file, and deleting or renaming changes it. Files that no longer exist on a local drive are left out.
- **Favorites**: Add the current folder with `Ctrl+D` or `+ Pin folder`, drop folders from any file list onto the Favorites list or its header, or right-click selected folders > `Add to Folder Splitter favorites`; the new entry is selected and the section expands. Drag a favorite up or down to reorder it; a line marks where it will land, and a long list scrolls at its edges. Windows' own `Pin to Quick access` in the same menu pins to File Explorer only. Remove by right-click. File Explorer's pinned folders are imported on first launch; `Manage...` re-imports, removes all or restores. `Manage...` > `Export to File Explorer` pins the favorites in File Explorer's Quick Access, skipping folders already pinned there; nothing else ever changes File Explorer.
- **Folder tree**: Follows the active pane. Click opens in the current pane, middle-click or Ctrl+click in a new tab, right-click in a new pane or File Explorer. `Ctrl+Shift+E` collapses it.
- **Size**: Drag to set the sidebar width and the favorites/tree height; `Sidebar` hides it.

### Files
- **Native Windows actions**: Right-click menu, copy/cut/paste, rename, delete and drag and drop between panes are handled by Windows as usual.
- **Cross-view file drag**: In the same Folder Splitter instance, Ctrl-click files and folders in each visible file list you want to include, then drag any selected item. You can release Ctrl before dragging; Windows still handles copy, move and conflicts. Selections left in lists you did not Ctrl-click, hidden tabs and hidden or minimized windows are excluded. The same path selected in two views is included once. A normal click in a file list starts a new selection; a canceled drag or a copy can be repeated, while a move ends the combined selection. If any selected item cannot be included, the whole combined drag is stopped and the status line explains why.
- **Command bar**: Above each file list, like File Explorer: New folder, Cut, Copy, Paste, Rename and Delete (to the Recycle Bin, undoable with `Ctrl+Z`). Hover a button for its name and shortcut.
- **Sort and View menus**: Sort by name, date modified, type or size, ascending or descending, and group by type or date. View switches between extra large to small icons, List, Details, Tiles and Content, and has File Explorer's `Show hidden items` and `Show file name extensions` (Windows-wide settings, so File Explorer follows too) and the details pane.
- **Quick filter**: Type in the box at the right of the command bar to list only the names in this folder that contain it (several words must all match). `Esc` clears it, and it clears by itself when the tab opens another folder.
- **Batch rename**: Select two or more items and press `Rename` on the command bar. Find and replace text (or a regular expression), add a running number with `{n}` and check every new name before applying; the extension is kept, clashes are refused, and one `Ctrl+Z` in File Explorer undoes it.
- **Details pane**: `View` → `Details pane` lists the selected item's properties under the preview, as File Explorer does: type, location, size and dates, plus dimensions for images, length for media and authors for documents.
- **Two-pane comparison**: `⇄` on the command bar compares this folder with the other pane's: items on one side only, newer files and files of a different size. A button selects those items in either pane, ready to copy.
- **Views**: Pick Details, List or Icons from the pane options, or open the same folder in File Explorer. Grouping, sort order and view mode are remembered per folder, as in File Explorer.
- **Item count and selection**: Each pane shows how many items it displays and, with a selection, the count and total file size (for example `3 selected · 1.2 GB`).
- **Preview**: Enable it with `Preview` or `Alt+P`, then click a file. Its visibility and width are remembered.
- **Pinned and separate previews**: `Pin` at the top of the preview keeps the current file while you select others. `New window` opens that file in its own preview window, so several can sit side by side for comparison (up to 8; PDF wheel paging works there too).
- **Cross-pane copy and move**: `Ctrl+Alt+C` (copy), `Ctrl+Alt+X` (move) or the pane options (⚙) send the selection to the other pane's folder, meaning the pane you used just before. The same Windows copy dialog as File Explorer handles progress, name conflicts and undo (`Ctrl+Z`).
- **Current folder in the other pane**: `Ctrl+Alt+O` or the pane options (⚙) open the current folder in the other pane and move you there. A tab that already shows the folder is selected, the selected tab is filled if it is empty, and otherwise a new tab is added. With only one pane open, the status line asks you to choose 2 to 4 panes first.
- **Path copy and terminal**: `Ctrl+Shift+C` copies the selected items' paths in quotes, like File Explorer (the current folder when nothing is selected). `Open terminal here` in the pane options opens Windows Terminal (or PowerShell) in that folder.
  - **Multi-page PDFs**: No separate PDF app is needed. Wheel down over the preview for the next page, or up for the previous page. The page number and previous/next buttons appear below.
  - **Separate window**: Drag the file-name header or click `Detach preview`. Drag it back over the main window's right side or click `Dock preview` to put it back; the current PDF page is preserved.
  - **Other formats**: Photos use Windows thumbnails; Office, text and other documents use installed Explorer preview handlers. Wheel input over a document goes to its handler rather than the file list; scrolling and paging support depend on the handler.

### Appearance and settings
- **Top toolbar**: The pin immediately left of `Sidebar` keeps the global toolbar visible. Unpin it to hide the bar; rest the pointer on the draggable title bar for about 0.35 seconds to reveal it over the workspace. Pin it again or press `Ctrl+Shift+F11` to toggle the saved preference.
- **Color themes**: Choose from 15 in the menu at the top right: the standard `Light` and `Dark`, the easier-on-the-eyes `Beige`, `Soft green`, `Sky blue`, `Pastel blue` and `Soft dark`, and eight mixed palettes based on well-known design palettes (Solarized, Everforest, Gruvbox, Rosé Pine, Catppuccin, Nord) that give the top bar, sidebar, file list and sorted column their own colors.
  ![The 15 Folder Splitter color theme palettes](docs/images/folder-splitter-themes-v0.7.29.png)
- **Custom colors**: `Custom colors…` at the bottom of the same menu builds a matching theme from a background color and then an accent color, picked from the swatches or any color. The chosen colors are kept and only adjusted where needed so text stays easy to read. The last six combinations you applied are listed in the same menu, and at the top of the dialog, to pick again.
- **Font and text size**: In `Settings` → `Font and text size`, pick an installed font (Malgun Gothic, Pretendard, NanumGothic and others) and small, normal or large text; the file lists change too.
- **Active pane outline**: A thicker outline identifies the active pane. In `View` → `Active pane color`, choose the theme default, blue, green or amber. The choice applies to every pane and is saved across restarts.
- **List appearance**: Each pane's `View` menu groups its options by scope: this pane only, all panes, and Windows-wide settings. For all panes you can hide the command bar (the filter is still on `Ctrl+F` and the other commands are in the pane options), toggle vertical separators and sorted-column highlighting (both off by default), and choose `Compact` or `Comfortable` row spacing (default). Comfortable spacing only adds room between rows; icons and text keep their size.
- **Folder file total**: The status line shows the total size of the files directly in the current folder, such as `Files here: 18.4 MB`. Subfolders are not scanned, so it is a single folder read with no load on the PC; network folders are skipped.
- **Languages**: 한국어, English, 简体中文, 日本語.
- **Session restore**: Each browser window retains its own tabs, layout, active pane, position, size, maximized state, sidebar, folder tree and preview settings. Ordinary launches show all saved windows; update and memory restarts also restore each window's hidden/minimized presentation. Favorites, workspaces and application preferences are shared.
- **Workspaces**: `Workspaces` at the top saves the current panes and tabs under a name and opens them again later (up to 20). Handy when switching between projects.
- **Version and updates**: The lower left shows the current version and a link when a new release is available. While the app is visible, an update notice appears at the bottom right and stays until you close it; the version link remains. When the release supplies a summary in the selected language, the notice shows up to three bullets for the latest version, and `View details` or `Download` opens the release page without installing. If no summary is available or the window is too small, the original compact notice is used. Clicking `Update` installs and restarts if automatic installation is enabled and the executable is writable; otherwise it opens the release page. Nothing is installed until you click. Checks run at startup, every hour while the app runs, and when the window returns after 15 minutes or more.
- **Update progress**: During installation, every browser shows download percentage and a slim theme-colored progress strip beside the version, followed by verification, installation and restart status. The moving wave keeps progress visible between network reads; it stops when the window is hidden or Windows animation effects are off. Update links are disabled during the run; failure restores the version link and reports the error.
- **Memory cleanup**: The Windows File Explorer component used for the file lists keeps a little memory for every folder visited and only returns it when the app exits. Once memory grew past a threshold (100 MB by default), the app saves its tabs, layout and settings and restarts quietly while the window is hidden or minimized. In `Settings` → `Memory cleanup` choose 100, 200, 300 or 500 MB or Off, or restart right away with `Clean up memory now`.
- **Display scaling after Remote Desktop**: Windows fixes some sizes, such as the file list's status icons, when the app starts. If the app started during a Remote Desktop session with other scaling (for example from a Mac at 200%), those sizes would stay wrong after you return to this PC. When a session connects or the displays change and the scaling no longer matches, the app saves its tabs, layout and settings and restarts in the same state a few seconds later. It waits for file operations, open dialogs, menus and drags to finish.

File lists are native Windows lists, so column sorting and right-click menus are handled by the Windows Shell. The Windows 11 Explorer command bar and tab UI are not embedded.

## Summoning the app

| Situation | What happens |
|---|---|
| `Win+Alt+E` | Reveals all browser windows and focuses the last-active one; press again while a browser is foreground to hide all windows to the notification area (or minimize them when tray mode is off). |
| Closing a browser (X) | Closes only that browser while another remains. Closing the last browser keeps it in the notification area when enabled, with a one-time notice. With tray mode off, closing the last visible browser exits. |
| `Win+E` | Opens Folder Splitter only if turned on in `Settings`; otherwise File Explorer opens. Toggles the browser windows like Win+Alt+E. |
| Launching it again | Reveals all browser windows and focuses the last-active one instead of opening another. |
| Signing in to Windows | Restores every browser hidden in the notification area (minimized when that option is off). On by default; turn it off in `Settings` or Task Manager's Startup apps. |

- **New browser**: `Ctrl+N`, `Settings` → `New window`, or the notification-area menu opens one pane on the invoking browser's active folder. Browsers share settings, favorites, visits and the workspace catalog; loading a workspace changes only the invoking browser.
- **Transfer to a new browser**: A group chip's `Move group to new window` command transfers all its members, in order, into a cascaded one-pane peer, retaining its name, color and selected member and expanding the group. A tab's `Move tab to new window` transfers only that tab, without its group. Neither command adds a Home tab or a close-history entry. Empty source splits collapse; an entirely emptied browser closes without hiding or exiting the new peer. Groups and workspaces remain local to their browser's panes, while theme and language changes reach every browser.
- **Cross-browser drag and tear-off**: Drag a tab, a Ctrl/Shift-selected batch, or a group chip onto another Folder Splitter browser's pane center, file-list edge, or tab-strip insertion marker. Each visible, non-minimized browser shows its own drop overlay; the frontmost window wins when browsers overlap. Full panes, a fifth split, or a strip join beyond 12 group members reject the whole move. Release outside all browser windows to create a peer at that monitor's clamped drop position, with the source window's size adjusted for monitor DPI. Escape, cancellation, browser chrome and a non-browser application that accepts the drop do not tear off. Empty source splits/windows close through the same transfer path, and all browsers are saved together.
- **Full exit**: `Settings` or the notification-area menu → `Exit` saves all browsers once, then closes them all. Restarts and updates restore each browser's own presentation; automatic memory restart waits until every browser is hidden or minimized and no browser has an active dialog, preview or drag.
- **In `Settings`**: starting with Windows, Win+Alt+E, keeping running in the notification area, Win+E replacement, the folder right-click item, opening folders by default, update checks and automatic update install.
- **Opening folders from Windows**: `Show "Open in Folder Splitter" when right-clicking a folder` adds that item to folder and drive menus on the desktop, in File Explorer and in other programs. `Open folders in Folder Splitter by default` makes it the default, so double-clicking a folder outside the app also opens Folder Splitter, including inside File Explorer windows; the menu's `Open` still opens File Explorer. Windows' Default apps settings have no entry for folders, which is why this lives in the app. Turning the default on also adds the right-click item, and removing that item turns the default off. A folder opened while Folder Splitter runs becomes a new tab in the window you used last, and a hidden window is shown. Inside the app, double-clicking a folder keeps opening it in place. Special folders such as This PC or the Recycle Bin are not affected, and programs that start `explorer.exe` themselves still open File Explorer.
- With the notification-area option off, closing the last browser quits; a second Win+Alt+E minimizes its target browser.
- The Win+E, folder-opening and start-with-Windows settings only create and remove Folder Splitter's own entries in your user registry (HKCU) and need no administrator rights. Turning the folder default off restores the default another program had set.

## Compared with Q-Dir

The two apps find files in different ways.

| | Q-Dir | Folder Splitter |
|---|---|---|
| Where you search | A separate search box (Windows Explorer search, `F3`/`Ctrl+F`) | Directly in the address bar |
| Scope | The current folder and its subfolders | All local drives |
| Speed | Depends on Windows Search indexing; unindexed locations can be slow | Results as you type from its own file-name index (first indexing about 50 s) |
| External tools | No built-in Everything integration | None needed |

> **Basis**: Compiled on 2026-10-22 for Q-Dir 12.81 (released 2026-10-18) from the official FAQ (search entry updated 2024-04-29) and the official help, without installing Q-Dir. The official documents say a search function of its own is in development, so later versions may differ. Please open an issue if something is wrong.
>
> Sources: [Q-Dir official site](https://www.softwareok.com/?seite=Freeware/Q-Dir) · [search FAQ](https://www.softwareok.com/?seite=faq-Q-DIR&faq=37) · [help](http://www.q-dir.com/?en-us-q-q-dir-file-explorer-help.-for-windows-10-11-12-7)

## Usage

1. Choose the number of panes at the top.
2. Type a path or part of a name into a pane's address bar and press Enter.
3. Add tabs with `+` and drag them into the panes you want.
4. Use the usual Windows shortcuts in the file list.

### Keyboard shortcuts

| Key | Action |
|---|---|
| `Ctrl+1`, `Ctrl+2`, `Ctrl+3`, `Ctrl+4` | Switch layout |
| `F6` | Move to the next pane |
| `Shift+F6` | Move to the previous pane |
| `Alt+1`, `Alt+2`, `Alt+3`, `Alt+4` | Go to that pane |
| `Ctrl+N` | New browser window on the active folder |
| `Ctrl+T`, `+` | New blank tab |
| `Ctrl+W`, tab ×, middle-click a tab | Close tab |
| `Ctrl+W` in a pane with no tabs | Close that split (keep at least one pane) |
| `Ctrl+Shift+T` | Restore the last closed tab or empty split |
| `Ctrl+Tab`, `Ctrl+Shift+Tab` | Next/previous tab |
| `Ctrl+Shift+PageUp`, `Ctrl+Shift+PageDown` | Move the current tab left/right, across group boundaries |
| `Ctrl+Shift+F6` | Focus the active pane's tab strip; arrows reach tabs and chips |
| `Alt+Shift+C` | Add a new tab to the active tab's group |
| `Alt+Shift+W` | Close the active tab's group as one undoable step |
| Apps, `Shift+F10` on a focused tab/chip | Open that item's context menu |
| Enter, Space on a focused chip | Collapse / expand its group |
| Mouse wheel or wheel tilt over the tab row | Previous/next tab |
| `Ctrl+L`, `Alt+D` | Select the address bar |
| `Ctrl+F` | Filter in this folder (opens a filter box when the command bar is hidden) |
| `Alt+Left`, `Alt+Right`, `Alt+Up` | Back/forward/parent folder |
| Mouse back/forward buttons | Back/forward in the pane under the pointer |
| `Ctrl+D` | Add the current folder to favorites |
| `Ctrl+Shift+C` | Copy the selected items' paths (current folder if nothing is selected) |
| `Ctrl+Alt+C`, `Ctrl+Alt+X` | Copy / move the selection to the other pane |
| `Ctrl+Alt+O` | Open the current folder in the other pane |
| Right-click back or forward | Recent locations |
| `Ctrl+Shift+E` | Collapse or expand the folder tree |
| `Ctrl+Shift+F11` | Pin / unpin the top toolbar |
| `Alt+P` | Show / hide the preview pane |
| `Win+Alt+E` | Bring Folder Splitter to the front / again to hide it |
| `F5` | Refresh |
| `Ctrl+C`, `Ctrl+X`, `Ctrl+V` | Copy/cut/paste selected files |
| `F2` | Rename selected file |
| `Delete` | Delete selected items: Windows Shell policy applies |
| `Ctrl+Shift+N` | New folder |
| `F1` | Shortcut help |

## Data and compatibility

- Update check: On launch, every hour while running, and when the window returns after 15 minutes or more, the app reads only the latest release information from GitHub (`api.github.com`). No file or user information is sent. Turn it off under `Settings` → `Check for new versions`.
- Updating: Only when you click `Update`, the app downloads the ZIP from the GitHub release, checks it against the SHA-256 GitHub reports, then replaces the executable; the previous file is deleted on the next start. If the check fails, nothing changes. If the executable sits where you can't write, or `Settings` → `Install automatically when Update is clicked` is off, the release page opens instead. The app makes no other network connections.
- Settings location: `%LOCALAPPDATA%\QuadExplorer\session.json`
- The settings path is unchanged so tabs and favorites from earlier QuadExplorer versions carry over.
- Legacy sessions with no saved window list migrate to one browser window. On loading a valid legacy file, the app first copies the original bytes to `<session path>.pre-multiwindow.bak` (for example, `session.json.pre-multiwindow.bak`). This backup is created once and never overwritten; loading does not rewrite the session file. If the backup cannot be created, the session still loads without displaying a warning; do not rely on a migration backup in that case. Missing, corrupt and JSON-null files do not create migration backups.
- Saved sessions also include the first browser window in the older single-window fields, regardless of which window was last active. Older releases can read that projection, but saving from an older release **drops every additional window**. Before downgrading, copy the current session file if you want to retain all windows and group data; the migration backup contains the original pre-upgrade session and cannot restore groups, saved groups or extra windows created after upgrading.
- Downgrading to 0.8.20 **drops tab groups, saved groups and extra windows when it saves**; above 100% display scaling, 0.8.20 also enlarges the saved window on each launch (its old behavior).
- Run only one app instance at a time against the same settings file.
- Limits: up to 32 tabs per pane, 12 tabs per group, 30 saved groups and 100 favorites.
- If all other tabs are collapsed and a full pane has no room for the blank tab needed outside the active group, that last collapse is refused until a tab is closed.
- Tab-group metadata is optional: sessions with no groups load unchanged, and unknown group fields are ignored. Versions before tab groups (including 0.8.20) retain the folder tabs but ignore groups and discard their metadata when saving.
- Saved-group catalog entries and open-group links are optional session fields. Older versions ignore them and discard them on resave; saved groups do not depend on their folders still existing.
- Each pane's optional `PinnedCount` is the pinned prefix length over its saved tabs. It is clamped during normalization and carried into workspaces. Earlier releases keep those tabs but ignore pin state and discard it on resave.
- `ConfirmCloseGroup` is a shared optional session preference, defaulting to `true` when absent; older versions ignore it.
- Frequently opened folders: to rank search results, the app counts how often you open each folder. Only folder paths and counts are kept (at most 100 folders, stored in the settings file, and counts fade over time). Clear them with `Settings` → `Forget frequently opened folders`. Earlier versions ignore this entry.
- For a disconnected drive or a folder that no longer exists, the app shows an error and you can pick another folder from the address bar.
- Deleting, overwriting, and conflict handling are delegated to the Windows Shell. The app itself never recursively deletes user files.
- OneDrive/Dropbox status indicators, third-party Shell extensions, and network shares depend on the provider's installation state and permissions.
- Ready local fixed drives are indexed in the background by file/folder name and path, not file contents. The first run shows index preparation; later runs use the saved snapshot while reconciling changes.
- Not indexed: the contents of the Windows folder, `ProgramData`, every profile's `AppData`, the recycle bin and `System Volume Information`. These hold mostly program internals that change constantly, so leaving them out greatly reduces memory and CPU use. The folders themselves are still found by name, and typing their path opens them as usual.
- New or changed files reach search about 2–3 seconds after changes settle (at least every 10 seconds while they keep changing).
- Cache: `%LOCALAPPDATA%\FolderSplitter\Search\paths.v1.index`. An explicit `--session` uses an adjacent `.search.index` file. Inaccessible paths and junction/symlink contents are excluded. Network and removable drives retain direct-path navigation.
- Replacing File Explorer and importing its existing tabs aren't included. See the [benchmark and limitations](docs/search-evidence/benchmark.md).

You can point to a different settings path for a separate work session or for testing.

```powershell
.\FolderSplitter.exe --session C:\Work\folder-session.json C:\Projects D:\Research
```

Extra folder arguments open as new tabs in the active pane. A separate session starts with Windows only if you turn that on in its `Settings`; it never replaces the default session's startup entry on its own.

## Building from source

Requirements: Windows 10 (2004 or later) or 11 x64, .NET 10 SDK.

```powershell
.\build.ps1                 # Release build + session regression tests
.\build.ps1 -UiTests        # Add integration tests against real native windows
.\build.ps1 -Publish        # Produce runtime-bundled executable and ZIP
```

The UI integration tests run on a separate private Windows desktop created by `tools/PrivateDesktopQa`, so they never open windows on the screen you're using or touch your mouse and keyboard. A signed-in Windows session is required. The tests only use temporary folders and wait for navigation-complete events. They don't rely on fixed time delays.

Output:

```text
artifacts/FolderSplitter/FolderSplitter.exe
artifacts/folder-splitter-win-x64.zip
```

## Project layout

```text
src/FolderSplitter/
  MainForm.cs           Window, splits, quick access, shortcuts
  FolderSplitterApplicationContext.cs Shared services, browser registry and aggregate session lifetime
  ExplorerPane.cs       Per-pane tabs and address bar
  ShellViewHost.cs      Native Shell view lifetime management
  ShellInterop.cs       Windows SDK COM/PInvoke declarations
  SessionState.cs       Settings validation and atomic saving
  Theme.cs              Color themes and rounded shared controls
  FolderTree.cs         Left folder tree
  ShellIconCache.cs     Windows icons for quick access
  Assets/               Source PNG for the app icon and multi-resolution ICO
tests/
  QuadExplorer.Tests/   Settings model regression tests
  QuadExplorer.UiTests/ Integration tests with real Shell views
tools/
  PrivateDesktopQa/     Private-desktop UI test launcher
```

The app code has no external NuGet package dependencies (only the UI tests use Lib.Harmony). It uses the Windows Shell and .NET Windows Forms.

When you replace the source icon, regenerate the Windows ICO with the command below. `app.png` is the full tile used from 40 px up; `app-small.png` is the same tile cropped tighter for 32 px and smaller, where the full tile's margin would shrink the artwork.

```powershell
.\tools\Build-Icon.ps1 -SourcePng .\src\FolderSplitter\Assets\app.png -SmallSourcePng .\src\FolderSplitter\Assets\app-small.png
```

## License

[MIT License](LICENSE). Free for personal and commercial use, modification and distribution; keep the copyright and license notice in copies you distribute.
