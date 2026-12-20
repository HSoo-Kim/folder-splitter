# <img src="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/app-64.png" width="32" height="32" align="absmiddle" alt=""> Folder Splitter

[English](README.md) · [한국어](README.ko.md) · [日本語](README.ja.md) · **简体中文** · [Windows 使用指南](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.zh-CN.md)

在一个窗口中并排查看**最多四个文件夹**，每个窗格都有独立的标签页。在地址栏输入部分名称或路径，就能查找文件和文件夹。

> 在这次 [Windows 对比测试](#search-speed)中，**路径搜索的响应时间中位数为 3.00 毫秒**，约为通过 Everything IPC 测得的 30.76 毫秒的**十分之一**。

| 下载 | 系统要求 | 启动方法 |
| --- | --- | --- |
| **[Windows 0.10.0 (ZIP)](https://github.com/HSoo-Kim/folder-splitter/releases/download/v0.10.0/folder-splitter-win-x64.zip)** | Windows 11 或 Windows 10 版本 2004 及以上，x64 | 解压后运行 `FolderSplitter.exe`。已包含 .NET 运行时。 |
| **[macOS (ZIP)](https://github.com/HSoo-Kim/folder-splitter/releases/download/mac-v0.1.5/folder-splitter-mac.zip)** | macOS 15 及以上，Apple 芯片或 Intel | 解压后将应用移到“应用程序”文件夹。[Mac 版指南（英文）](https://github.com/HSoo-Kim/folder-splitter/blob/main/mac/README.md) |

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/folder-splitter-zh-CN-v0.9.0-dark.png">
  <img src="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/folder-splitter-zh-CN-v0.9.0-light.png" alt="Folder Splitter 0.9.0 的四个窗格，包含工作和旅行标签组、文档和归档">
</picture>

## Windows 快速上手

在右上角的地球图标旁选择语言，按 `F1` 可查看快捷键。

1. **打开两个文件夹。** 按 `Ctrl+2` 分成两个窗格，依次点击每个窗格，从侧边栏选择文件夹。按 `Ctrl+1` 切回单窗格时，隐藏窗格中的标签页仍会保留。
2. **跨窗格复制文件。** 先点击目标窗格，再到另一个窗格中选中文件，按 `Ctrl+Alt+C` 即可将文件复制到刚才的目标窗格。
3. **保存布局。** 选择“工作区 → 保存当前工作区...”，为这组窗格和标签页命名，下次就能一起打开。

默认情况下，应用会在登录 Windows 时自动启动。关闭最后一个窗口后，应用仍在通知区域运行。选择“设置 → 退出”即可完全退出。

## 查找文件

按 `Ctrl+L` 定位到地址栏，按名称或路径搜索已编入索引的本地文件和文件夹。按 `Ctrl+F` 只筛选当前文件夹。

| 在地址栏输入 | 匹配的项目 |
| --- | --- |
| `2026 预算` | 名称中同时包含这两个词，顺序不限，例如 `预算 2026.csv` |
| `"预算 2026"` | 名称中包含连续的 `预算 2026`，包括中间的空格 |
| `发票/5月` | `发票` 文件夹中名称以 `5月` 开头的项目 |

按 `↑` 或 `↓` 逐行移动，按 `Page Up` 或 `Page Down` 翻页。选中文件后按 `Enter`，应用会打开所在文件夹并选中该文件。按 `Alt+P` 可以预览照片或 PDF。

<a name="search-speed"></a>

## Windows 搜索速度对比

在同一台 Windows x64 电脑上，使用相同的 2,418,216 个文件和文件夹，对 30 组查询各测试 30 次。下表为返回最多 51 项结果的耗时中位数。

| 查询类型 | Folder Splitter 0.9.0 | Everything 1.4.1.1032 (IPC) |
| --- | ---: | ---: |
| 包含路径的 9 组 | **3.00 ms** | 30.76 ms |
| 仅名称的 21 组 | 4.35 ms | **4.23 ms** |
| 全部 30 组 | **4.23 ms** | 4.62 ms |

Folder Splitter 在应用内按相关性排序。Everything 搜索 EFU 文件列表，计时包括通过 IPC 将按名称排序的结果传回测试程序的时间。两者均不计建立索引和绘制界面的时间。 [测试方法与补充结果](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.zh-CN.md#performance)

## Windows 0.10.0 的变化

按 `Ctrl+K` 连接 SFTP 服务器。并排打开本地和服务器文件夹，拖放文件即可传输，也可以按名称搜索。双击支持的文档或代码文件，用本地应用编辑并保存到原文件，改动就会同步到服务器。如果服务器上的原文件已更改，自动保存会暂停，并保留本地副本。

[快捷键](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.zh-CN.md#shortcuts) · [设置与备份](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.zh-CN.md#settings) · [从源码构建](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.zh-CN.md#build) · [发行说明（韩文）](https://github.com/HSoo-Kim/folder-splitter/releases/tag/v0.10.0) · [MIT 许可证](LICENSE)
