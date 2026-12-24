# phone-mirror

在 Mac 上控制 Android 手机，或批量收发文件。投屏使用 scrcpy，文件传输使用 adb，支持 USB 和 Wi-Fi。

## 安装

需要 Homebrew 和 Xcode 命令行工具。

```sh
brew tap --custom-remote 2021dt/phone-mirror https://github.com/2021Dt/phone-mirror.git
if brew command trust >/dev/null 2>&1; then
  brew trust --formula 2021dt/phone-mirror/phone-mirror
fi
brew install 2021dt/phone-mirror/phone-mirror
command -v adb >/dev/null || brew install --cask android-platform-tools
```

Mac 输入法、图片剪贴板、文件搜索和 ADB 日志自动清理需要开发版。稳定版 `0.3.0` 暂未包含这些功能。使用开发版时，首次安装命令改为 `brew install --HEAD 2021dt/phone-mirror/phone-mirror`。Java 只用于构建，手机无需安装额外应用。

## 连接手机

1. 在手机的「开发者选项」中打开 **USB 调试**。
2. 用数据线连接 Mac，解锁手机，点 **允许 USB 调试**。
3. 在 Mac 终端运行 `phone`。投屏期间，手机屏幕默认熄灭，系统保持唤醒。需要亮屏投屏时，运行 `phone --screen-on`。

连接多台手机时，用 `phone list` 查看序列号，再用 `phone -s 序列号` 指定设备。

**Mac 触控板**　在投屏内容上双指轻扫，相当于在手机上用一根手指拖动。横滑翻页、竖滑滚动都由当前 App 处理。需要原生滚轮时，运行 `phone --trackpad=wheel`，仅对本次投屏生效。

<details>
<summary>通过 Wi-Fi 连接（Android 11 及以上）</summary>

让手机和 Mac 接入同一个可信的 Wi-Fi，打开手机的「开发者选项 → 无线调试」。**配对端口**在「使用配对码配对设备」弹窗中，**连接端口**在「无线调试」主页面。

```mermaid
flowchart TD
    pair["运行 phone pair IP:配对端口<br/>输入手机显示的配对码"] --> devices{"phone list 能看到手机吗？"}
    devices -->|能| start["运行 phone 开始投屏"]
    devices -->|不能| connect["运行 phone connect IP:连接端口"]
    connect --> start
```

</details>

## 用 Mac 输入法打字

运行 `phone`，点一下投屏里的输入框，按照 Mac 上平时的方式切换中英文。用拼音时，拼音预览和系统候选框会显示在点击位置附近。按空格或数字选词，按 Esc 取消。选词期间的退格和回车由 Mac 输入法处理。没有候选词时，回车的行为由手机应用决定。

中文和表情通过 Android 的粘贴功能上屏，会覆盖手机剪贴板，可能保留在手机输入法的剪贴板历史里。普通英文逐字输入不占用剪贴板。内置投屏组件会识别从 Mac 写入的内容，避免中文上屏和粘贴时反过来改动 Mac 剪贴板。

- `phone --keyboard=uhid` 使用原来的实体键盘模式，中文由手机输入法处理。输入敏感信息或遇到禁止粘贴的输入框时，建议使用此模式或直接在手机上输入。
- `phone --keyboard=sdk` 使用 scrcpy 的兼容键盘模式。
- `phone --trackpad=wheel` 使用原生滚轮和实体键盘。开发版在滚轮模式下也能自动同步剪贴板。要同时使用原生滚轮和 Mac 输入法，运行 `phone --trackpad=wheel --keyboard=mac`。

## 复制文字

投屏期间，在手机或投屏窗口里长按文字，点「复制」，切回 Mac 的文本框按 `⌘V`。也可以在投屏里选中文字后按左 `Option+C`。投屏窗口的 `⌘C` 仍用于截取手机画面。

- 自动同步只处理投屏开始后写入 Android 系统剪贴板的新文字和图片。投屏在后台时也会同步，其他手机应用写入的内容也可能覆盖 Mac 剪贴板。用 `phone --no-image-autosync` 只同步文字，或用 `phone --no-clipboard-autosync` 关闭两者。本次投屏仍能使用手动快捷键。
- 手机里已经复制过的文字可以运行 `phone clip text` 手动取回，无需重新选中或开启投屏。多台手机时用 `phone -s 序列号 clip text`。只在应用内部复制、没有写入 Android 系统剪贴板的内容无法取回。
- 自动同步沿用 scrcpy 的单条消息限制，超过约 256 KiB 的文字可能被截断。手动取回支持最多 1 MiB 的 UTF-8 文字，并会检查长度和 Mac 剪贴板是否有更新。

## 窗口快捷键

先点一下投屏窗口。

| 按键 | 操作 |
| --- | --- |
| `⌘1` / `⌘2` | 回到手机桌面 / 打开最近使用的 App |
| 左 `Option+B` | 返回上一页 |
| 左 `Option+C` / 左 `Option+V` | 复制手机上选中的文字到 Mac / 将 Mac 的文字粘贴到手机 |
| `⌘V` | 将 Mac 剪贴板中的图片或文字粘贴到手机当前输入框 |
| `⌘C` | 将手机当前画面复制到 Mac 剪贴板 |
| `⌥⌘C` | 取回安卓剪贴板里已经复制的图片 |
| `⇧⌘V` | 直接打开手机微信的图片分享页，由你选择接收人并确认 |
| `⇧⌘C` | 取回最近 3 分钟内微信保存到手机相册的最新一张图片 |
| `⌘U` | 从 Mac 选文件，发送到手机的「下载」 |
| `⌘D` | 浏览或搜索手机文件，选中后保存到 Mac，默认在 `~/Downloads` |
| `⌘,` | 更改 Mac 接收文件的默认目录 |

## 双向复制图片

- **手机 → Mac**　投屏期间在手机或投屏窗口里长按图片，点「复制图片」或「复制」，切回 Mac 聊天框、图片编辑器或 Finder 文件夹按 `⌘V`。应用需要把可读取的图片写进 Android 系统剪贴板。大图可以等终端显示「手机图片已复制」后再粘贴。投屏前已经复制的图片可以在投屏里按 `⌥⌘C` 取回。
- **Mac → 手机**　复制一张图片或在 Finder 中复制一个图片文件，也可以按 `⌃⇧⌘4` 截图到剪贴板。点击投屏里的输入框，按 `⌘V`。部分应用不支持直接粘贴图片，在微信里可直接按 `⇧⌘V` 选择收件人。快捷键不会自动发送消息。
- **复制当前画面**　在投屏窗口打开大图，轻点图片隐藏工具栏，按 `⌘C`。看到「手机画面已复制」后，切到 Mac 应用或 Finder 文件夹，按 `⌘V`。复制的是手机屏幕截图，包含屏幕上可见的界面和留白。受保护的页面可能显示黑屏。
- **微信等应用**　如果复制仅在应用内部生效、应用禁止读取图片或菜单只有「保存图片」，自动同步拿不到图片。需要微信保存的文件时，先长按保存，再在投屏窗口按 `⇧⌘C`。只有这个快捷键和 `phone clip saved` 会查询微信的公开相册目录。自动同步不会查找相册、下载链接或截屏。

取回的内容只放入 Mac 剪贴板，不自动保存到下载目录。为支持 Finder 粘贴，传输时使用的临时文件会保留到剪贴板被替换，随后自动清理。只有在 Finder 里粘贴时，才会在所选文件夹里生成文件。

一次同步一张，最多 64 MiB、6400 万像素。手机传回的文件保留应用提供的原始数据，并为 Mac 应用提供 PNG 格式。传输期间重新复制会优先保留新内容。从 Mac 粘贴到手机的图片会保存在相册中，Android 10 及以上的目录为 `Pictures/Phone`，HEIC 等格式会按需转为 PNG。Mac 写入手机的图片不会自动传回来。

手机连上 ADB 后也可以在终端使用以下命令，支持在 `clip` 前加 `-s 序列号` 指定手机。

```sh
phone clip push    # 复制到手机剪贴板，不触发粘贴
phone clip screen  # 复制当前手机画面到 Mac
phone clip pull    # 从手机剪贴板复制图片到 Mac
phone clip wechat  # 在手机微信中分享 Mac 剪贴板里的图片
phone clip saved   # 复制微信刚保存的最新图片到 Mac
```

## 批量传文件

<img src="docs/download-picker.png" width="520" alt="手机的下载目录中已选中「照片.jpg」和「周报.pdf」，右下角按钮显示「下载 2 项」。">

- **多选**　按住 ⌘ 逐个点选，或按住 Shift 连选。图中点「下载 2 项」即可取回两个文件。上传时也可以多选。
- **搜索**　在取文件窗口按 `⌘F`，输入部分文件名或扩展名，按回车。默认搜索手机共享存储（`/sdcard`）下可读取的文件，英文不分大小写。结果会显示所在目录，可跨目录多选下载。
- **缩小范围**　窗口从手机的「下载」目录打开。可切换为「当前目录及子目录」，例如先进入 `DCIM`，再搜 `.jpg`。清空搜索框或点「返回」可回到原目录。
- **重名文件**　自动保留两份，例如 `照片.jpg` 和 `照片 (1).jpg`。

只传文件时，可以直接用终端。输入 `phone send` 并留一个空格，还可以把 Finder 中选好的文件拖进来。

```sh
phone send 周报.pdf 照片.jpg                # 发到手机的「下载」
phone get 周报.pdf 照片.jpg --to ~/Desktop  # 从手机取回，存到 Mac 桌面
phone search 周报                          # 只列出匹配的手机文件路径
phone search .jpg DCIM                    # 在 /sdcard/DCIM 及子目录搜索
phone get "/sdcard/Documents/周报 1.pdf"  # 按搜索结果中的完整路径取回
```

## ADB 日志

在 Mac 终端运行 `echo "${TMPDIR:-/tmp}/adb.$(id -u).log"` 可以查看默认日志路径。此文件由同一用户的本地 ADB 工具共享，`phone` 不另存副本。

调用本地 ADB 时，`phone` 会根据 ADB 的时间戳清理超过 **30 天** 的记录。没有时间戳的续行跟随上一条记录，整份文件超过 30 天未更新时清空。

文件超过 **10 MiB** 时会保留最新约 **8 MiB**，优先从完整行开始。清理程序会等写入停顿，最多等 1 秒，再缩减原文件，无需重启 ADB。持续高速写入时，文件可能短暂超过阈值，缩减瞬间也有丢失个别记录的可能。

同一日志只启动一个清理进程。即使关掉投屏，它也会在 ADB 写入时检查大小，每小时检查一次保留期，随 ADB 服务退出。下次运行调用 ADB 的 `phone` 命令时重新检查。自定义服务器和通过 `ANDROID_ADB_LOG_PATH` 指定的路径不参与清理。

## 更新与帮助

- 更新 phone-mirror　`brew update && brew upgrade 2021dt/phone-mirror/phone-mirror`
- 单独更新系统安装的 scrcpy　`phone update`。内置投屏客户端随 phone-mirror 更新。
- 查看所有选项和快捷键　`phone -h`
