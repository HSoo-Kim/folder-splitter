<div align="center">
  <a href="#download">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/readme/folder-splitter-zh-CN-dark.webp">
      <img width="100%" src="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/readme/folder-splitter-zh-CN-light.webp" alt="Folder Splitter：电脑与服务器，一个窗口。Windows 与 macOS 均支持最多四栏和 SFTP。">
    </picture>
  </a>
  <p><strong>在 Windows 和 macOS 上并排打开本地与 SFTP 服务器文件夹</strong>，即可传输、搜索和编辑文件。<br>Folder Splitter 是一款开源文件管理器，可在同一窗口显示最多四个文件夹。</p>
  <p>
    <a href="#download"><strong>下载</strong></a> ·
    <a href="#sftp"><strong>连接服务器</strong></a> ·
    <a href="https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.zh-CN.md">Windows 使用指南</a> ·
    <a href="https://github.com/HSoo-Kim/folder-splitter/blob/main/mac/README.md">Mac 使用指南（英文）</a> ·
    <a href="https://github.com/HSoo-Kim/folder-splitter/issues">反馈问题</a><br>
    <a href="README.md">English</a> · <a href="README.ko.md">한국어</a> · <a href="README.ja.md">日本語</a> · <strong>简体中文</strong>
  </p>
  <p>
    <a href="https://github.com/HSoo-Kim/folder-splitter/releases/latest"><img alt="最新 Windows 版本" src="https://img.shields.io/github/v/release/HSoo-Kim/folder-splitter?style=flat-square&amp;logo=github&amp;color=0969da"></a>
    <a href="https://github.com/HSoo-Kim/folder-splitter/releases/tag/mac-v0.2.0"><img alt="最新 macOS 版本" src="https://img.shields.io/badge/macOS-v0.2.0-0969da?style=flat-square&amp;logo=apple"></a>
    <a href="https://github.com/HSoo-Kim/folder-splitter/releases"><img alt="累计下载次数" src="https://img.shields.io/github/downloads/HSoo-Kim/folder-splitter/total?style=flat-square&amp;color=07837e"></a>
    <a href="https://github.com/HSoo-Kim/folder-splitter/stargazers"><img alt="GitHub 星标" src="https://img.shields.io/github/stars/HSoo-Kim/folder-splitter?style=flat-square&amp;color=b8790c"></a>
    <a href="LICENSE"><img alt="MIT 许可证" src="https://img.shields.io/badge/license-MIT-388641?style=flat-square"></a>
  </p>
</div>

## 主要功能

- **[管理服务器文件](#sftp)。** 按 `F2` 重命名，按 `Ctrl+Shift+N` / `⇧⌘N` 新建文件夹，按 `Ctrl+Shift+.` / `⌃⇧.` 显示或隐藏服务器隐藏文件。
- **并排浏览文件夹。** 拖动分隔线调整窗格大小，用 9 色标签组整理标签页。切回单窗格时，其他窗格的标签页仍会保留。
- **保存工作区。** 一次重新打开项目所需的文件夹、标签页、分组和布局，并支持 15 套内置主题与自定义主题。
- **按名称或路径查找。** 在地址栏输入 `发票/5月`，也可以只筛选当前文件夹。[Windows 搜索速度对比](#search-speed)
- **预览照片和 PDF。** 无需离开当前文件夹就能查看文件内容。

**[Windows 0.10.4 的新功能](https://github.com/HSoo-Kim/folder-splitter/releases/tag/v0.10.4)** · 按 `Ctrl+Shift+F` 查看每种扩展名的文件数量，选择要显示或排除的类型。常用组合可以保存为预设。也可以按 `Ctrl+F` 输入 `报告 ext:pdf,pptx`。本地和 SFTP 文件夹均可在不同标签页使用不同的筛选条件。

**[Mac 0.2.0 的新功能](https://github.com/HSoo-Kim/folder-splitter/releases/tag/mac-v0.2.0)** · 全面支持 SFTP 浏览、跨窗格传输、服务器自动保存与实时服务器搜索；新增 9 色标签组与已保存的标签组、15 套内置主题与 OKLCH 自定义主题、4 种界面语言，以及压缩包内浏览和最近项目浏览。

<a id="download"></a>

## 下载与安装

| 下载 | 系统要求 | 启动方法 |
| --- | --- | --- |
| **[Windows 0.10.4 (ZIP)](https://github.com/HSoo-Kim/folder-splitter/releases/download/v0.10.4/folder-splitter-win-x64.zip)** | Windows 11 或 Windows 10 版本 2004 及以上，x64 | 解压后运行 `FolderSplitter.exe`。已包含 .NET 运行时。 |
| **[macOS 0.2.0 (ZIP)](https://github.com/HSoo-Kim/folder-splitter/releases/download/mac-v0.2.0/folder-splitter-mac.zip)** | macOS 15 及以上，Apple 芯片或 Intel | 解压后将应用移到“应用程序”文件夹。[Mac 使用指南（英文）](https://github.com/HSoo-Kim/folder-splitter/blob/main/mac/README.md) · [发布说明](https://github.com/HSoo-Kim/folder-splitter/releases/tag/mac-v0.2.0) |

## 快速上手

在右上角的地球图标旁选择语言，按 `F1` / `⌘?` 可查看快捷键。

1. **打开两个文件夹。** 按 `Ctrl+2` / `⌥⌘2` 分成两个窗格，依次点击每个窗格，从侧边栏选择文件夹。按 `Ctrl+1` / `⌥⌘1` 切回单窗格时，隐藏窗格中的标签页仍会保留。
2. **跨窗格复制文件。** 先点击目标窗格，再到另一个窗格中选中文件，按 `Ctrl+Alt+C` / `⌃⌥C` 即可将文件复制到刚才的目标窗格。
3. **保存布局。** 选择“工作区 → 保存当前工作区...”，为这组窗格和标签页命名，下次就能一起打开。

在 Windows 上，应用默认在登录时自动启动，关闭最后一个窗口后仍在通知区域运行（选择“设置 → 退出”可完全退出）。在 macOS 上，可在**设置**中按需开启菜单栏常驻。

<a id="sftp"></a>

## 并排打开本地与服务器文件夹（Windows & macOS · SFTP）

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/readme/sftp-zh-CN-dark.png">
  <img width="100%" src="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/readme/sftp-zh-CN-light.png" alt="侧边栏显示 Lab 已连接，右侧服务器中已选中 train.py，可以下载到左侧的本地文件夹 Work。">
</picture>

左侧是**本机的 `Work` 文件夹**，右侧是**已连接的 SFTP 测试服务器 `Lab` 上的 `/data/Research` 文件夹**。单击右侧的下载按钮，即可将选中的 `train.py` 复制到左侧文件夹。

1. **连接。** 按 `Ctrl+2` / `⌥⌘2` 分栏，单击右侧窗格，再按 `Ctrl+K` / `⌘K`。连接成功后，标签页会显示服务器图标和别名。
2. **上传与下载。** 将文件或文件夹拖到另一侧窗格。传输前可确认来源和目标位置。
3. **保存到服务器。** 双击服务器上的文档或代码文件，在本机应用中编辑（也可按 `F4` 使用内置编辑器）。保持**服务器自动保存**窗口开启，按 `Ctrl+S` / `⌘S` 保存原文件即可更新服务器上的文件。另存为其他名称的文件不会上传。

## 查找文件

按 `Ctrl+L` / `⌘L` 在地址栏搜索本地驱动器和已启用搜索的已连接服务器。按 `Ctrl+F` / `⌘F` 只筛选当前文件夹。

| 在地址栏输入 | 匹配的项目 |
| --- | --- |
| `2026 预算` | 名称中同时包含这两个词，顺序不限，例如 `预算 2026.csv` |
| `"预算 2026"` | 名称中包含连续的 `预算 2026`，包括中间的空格 |
| `发票/5月` | `发票` 文件夹中名称以 `5月` 开头的项目 |
| `Lab:train.py` | 只在别名为 `Lab` 的服务器上搜索 `train.py` |

按 `↑` 或 `↓` 逐行移动，按 `Page Up` 或 `Page Down` 翻页。选中文件后按 `Enter`，应用会打开所在文件夹并选中该文件。按 `Alt+P` / `⇧⌘P` 可以预览照片或 PDF。

<details>
<summary><strong>如何查找起始文件夹之外的服务器文件？</strong></summary>

按 `Ctrl+K` / `⌘K` 连接服务器，右键单击文件夹空白处，选择**将当前文件夹加入搜索范围**。要指定多个位置，在服务器设置的**搜索文件夹**中每行输入一个绝对路径，例如 `/data`。留空时搜索起始文件夹。不支持实时监控的文件夹会轮流检查。

</details>

<a id="search-speed"></a>

## Windows 搜索速度对比

路径搜索的响应时间中位数为 Folder Splitter **3.00 毫秒**、Everything IPC **30.76 毫秒**。仅按名称搜索时，Everything 略快。

<details>
<summary><strong>各类搜索的结果与测试方法</strong></summary>

在同一台 Windows x64 电脑上，使用相同的 2,418,216 个文件和文件夹，对 30 组查询各测试 30 次。下表为返回最多 51 项结果的耗时中位数。

| 查询类型 | Folder Splitter 0.9.0 | Everything 1.4.1.1032 (IPC) |
| --- | ---: | ---: |
| 包含路径的 9 组 | **3.00 ms** | 30.76 ms |
| 仅名称的 21 组 | 4.35 ms | **4.23 ms** |
| 全部 30 组 | **4.23 ms** | 4.62 ms |

Folder Splitter 在应用内按相关性排序。Everything 搜索 EFU 文件列表，计时包括通过 IPC 将按名称排序的结果传回测试程序的时间。两者均不计建立索引和绘制界面的时间。 [测试方法与补充结果](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.zh-CN.md#performance)

</details>

## 开发与支持

[构建 Windows 版](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.zh-CN.md#build) · [构建 macOS 版](https://github.com/HSoo-Kim/folder-splitter/blob/main/mac/README.md) · [快捷键](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.zh-CN.md#shortcuts) · [设置与备份](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.zh-CN.md#settings)

[反馈问题](https://github.com/HSoo-Kim/folder-splitter/issues)时，请提供操作系统、应用版本和复现步骤。Folder Splitter 按 [MIT 许可证](LICENSE) 发布。
