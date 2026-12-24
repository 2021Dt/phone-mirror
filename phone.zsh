#!/bin/zsh -f
# Android mirroring through the current ADB server.
function phone {
    emulate -L zsh
    setopt extendedglob

    local usage='用法：phone [投屏选项] | phone usb [序列号] [投屏选项]
      phone -s 序列号 [投屏选项] | phone list | phone update | phone -h
      phone send [Mac文件 ...] | phone get [手机文件 ...] [--to Mac目录]（可在子命令前加 -s 序列号）
      phone search 关键词 [手机目录]（可在子命令前加 -s 序列号）
      phone clip text|screen|push|pull|wechat|saved（可在子命令前加 -s 序列号）
      phone folder [Mac目录 | --reset]
      投屏选项：-S / --screen-off、--screen-on、--keyboard=mac / --keyboard=uhid / --keyboard=sdk
                --no-image-autosync、--no-clipboard-autosync
                --screen-off-timeout=秒数 或 --keep-active、--trackpad=touch / --trackpad=wheel
      phone pair 地址:配对端口 | phone connect 地址:连接端口'
    local -a launch_options scrcpy_options
    local requested= endpoint= endpoint_host adb_bin scrcpy_bin
    if [[ $1 == -s && -n $2 && $2 != -* && $3 == (send|get|search|clip) ]]; then
        requested=$2
        shift 2
    fi
    if [[ $1 != (send|get|search|clip|folder) ]]; then
        while [[ ${argv[-1]} == (-S|--screen-off|--screen-on|--keyboard=mac|--keyboard=sdk|--keyboard=uhid|--no-clipboard-autosync|--no-image-autosync|--screen-off-timeout=*|--keep-active|--trackpad=touch|--trackpad=wheel) ]]; do
            launch_options=("${argv[-1]}" "${launch_options[@]}")
            shift -p
        done
    fi
    local mode=${1:-auto}
    local script_file=${(%):-%x}
    local script_dir=${script_file:A:h}
    if (( ${#launch_options} )) && [[ $mode != (auto|usb|-s) ]]; then
        print -ru2 -- "$usage"
        return 2
    fi
    case $mode in
        -h|--help|help)
            print -r -- 'phone · Android 手机投屏

命令
  phone                             自动选手机，默认熄屏、不因空闲休眠，使用 Mac 输入法
  phone send                        在 Mac 上选择一个或多个文件，发送到手机「下载」
  phone get                         浏览或搜索手机文件，选择一个或多个保存到 Mac
  phone search 关键词 [手机目录]     按文件名搜索并列出完整路径，默认搜索 /sdcard
  phone clip text                   取回手机剪贴板里已有的文字，无需投屏或重新选中
  phone clip screen                 将手机当前画面复制到 Mac 剪贴板
  phone clip push / pull            把剪贴板图片复制到手机 / 从手机复制到 Mac
  phone clip wechat / saved         打开微信图片分享 / 取微信最近 3 分钟内保存的最新图片
  phone folder                      为以后的下载选一个 Mac 文件夹，无需连接手机
  phone list                        查看 ADB 设备列表和序列号
  phone update                      通过 Homebrew 检查并更新 scrcpy，无需连接手机
  phone usb [序列号]                通过 USB 投屏，可指定手机
  phone -s 序列号                   指定在线设备投屏
  phone pair 地址:配对端口          配对无线调试，按提示输入配对码
  phone connect 地址:连接端口       手动连接已配对的手机
  phone -h                          显示本帮助

更新 phone 本身
  brew update && brew upgrade 2021dt/phone-mirror/phone-mirror

常用示例（在终端输入）
  phone send 报告.pdf 照片.jpg      一次发送多个文件，也可以从 Finder 拖入
  phone get 报告.pdf 照片.jpg       一次取回手机「下载」里的多个文件
                                    传文件遇到同名时，新副本会自动加编号
  phone get --to .                  只把这次选的文件存到当前目录
  phone search 报告                 搜索共享存储中名称含「报告」的文件
  phone search .jpg DCIM            搜索 DCIM 及子目录，不区分英文大小写
  phone get "/sdcard/DCIM/a b.jpg"  用搜索结果中的完整路径取回文件
  phone folder --reset              恢复 Mac 默认的「下载」目录
  phone -s 序列号 get               指定要取文件的手机
  phone usb                         插线投屏，手机熄屏且不因空闲休眠
  phone --screen-on                 亮屏投屏，仍阻止空闲休眠
  phone usb --screen-on             USB 投屏，同时点亮手机屏幕
  phone --keyboard=mac              在 Mac 上切换输入法和选词，选好后直接上屏
  phone --no-image-autosync         本次投屏只自动同步文字，图片仍可手动取回
  phone --no-clipboard-autosync     本次投屏关闭文字和图片自动同步，仍可手动复制
  phone --keyboard=uhid             恢复原来的 Android 实体键盘模式
  phone usb --keyboard=sdk          USB 投屏，改用兼容键盘模式
  phone --screen-off               熄屏投屏，与默认行为相同，也可写 -S
  phone --screen-on --screen-off-timeout=300
                                    亮屏启动，空闲 5 分钟后自动休眠
  phone usb --keep-active           USB 熄屏投屏，阻止空闲休眠，与默认行为相同
  phone --trackpad=touch            双指轻扫模拟手机上的单指拖动（Homebrew 版默认）
  phone --trackpad=wheel            这次投屏使用 scrcpy 原生滚轮，适合按滚轮滚动的应用
  投屏选项放在命令末尾，可以组合，例如：
  phone usb --screen-on --keyboard=sdk

常用快捷键（先点击投屏窗口，Option 指左 Option）
  ⌘1  (Command+1)                  回到手机主屏幕
  ⌘2  (Command+2)                  打开最近任务，点击卡片即可切换 App
  ⌘U  (Command+U)                  从 Mac 选文件，发送到当前手机的「下载」
  ⌘D  (Command+D)                  从当前手机选文件，按 ⌘F 输入文件名，回车搜索
                                    在文件列表中按住 ⌘ 点选多个，按住 Shift 连选
  ⌘,  (Command+逗号)               选择并记住 Mac 接收文件的目录
  ⌘V                               粘贴 Mac 图片或文字，图片也会保存在手机相册
  ⌘C                               复制当前手机画面，切回 Mac 应用或 Finder 按 ⌘V 粘贴
  ⌥⌘C                              取回安卓剪贴板里已经复制的图片
  ⇧⌘V                              用微信分享 Mac 剪贴板图片，手动选择收件人
  ⇧⌘C                              复制微信最近 3 分钟内保存的最新图片到 Mac
  Option+O                         熄灭手机屏幕，继续投屏
  Option+Shift+O                   点亮手机屏幕
  Option+B                         返回上一页
  Option+C / Option+X              复制 / 剪切手机中选中的内容
  Option+V                         粘贴 Mac 剪贴板里的文字
  Option+K                         打开手机实体键盘设置（UHID 模式）
  Option+F                         切换全屏
  Option+↑ / Option+↓              调高 / 调低音量
  Option+N / Option+Shift+N         展开 / 收起通知栏
  Option+Q                         退出投屏
  Ctrl+鼠标左键拖动                模拟双指缩放或旋转（需应用支持）
  鼠标右键                         返回；手机屏幕关闭时会唤醒
  在终端按 Ctrl+C 也可以结束当前投屏。

设备选择
  只有一个在线候选时直接投屏。仅有无线和 USB 两条连接，且确认属于同一部
  手机时，优先无线。
  有多个候选且无法确认目标时，用 phone list 查看序列号，再用 phone -s 指定。

熄屏投屏
  默认关闭手机屏幕并阻止空闲休眠，电脑上可以继续操作。
  需要亮屏投屏时，运行 phone --screen-on，仍会阻止空闲休眠。
  在投屏窗口里，按左 Option+Shift+O 点亮，按左 Option+O 再次熄屏。
  用手机实体电源键亮屏后，也可以按左 Option+O 恢复熄屏投屏。

自动休眠时间
  --screen-off-timeout=秒数         临时修改手机的空闲休眠时间，例如 60、300、600。
                                    覆盖默认的不休眠行为，正常退出投屏后恢复原值。
  --keep-active                    投屏期间阻止空闲休眠，默认启用，USB 和无线均可用。
  这两个选项不能显式同时使用。秒数为 1～2147483 的整数，0 不代表永不休眠。
  默认熄屏启动；需要亮屏时加 --screen-on。退出投屏后不再阻止空闲休眠。
  自动休眠可能触发锁屏，与只关闭手机屏幕、继续投屏不同。
  保持熄屏投屏且不因空闲而休眠，直接运行 phone 或 phone usb 即可。

键盘
  默认在 Mac 上切换中英文、输入拼音和选词，确认后文字进入手机当前输入框。
  投屏期间，在手机上长按文字或图片点「复制」，切回 Mac 按 ⌘V 即可粘贴。
  图片需要应用写入 Android 系统剪贴板并允许读取。应用只支持保存时可用上面的快捷键。
  中文和表情上屏会覆盖手机剪贴板，但不会自动传回 Mac。
  输入敏感内容前建议用 phone --keyboard=uhid，由手机输入法处理，左 Option+K 设置布局。
  单用 --trackpad=wheel 或缺少内置客户端时沿用实体键盘。也可用 --keyboard=sdk。

ADB 日志
  Mac 默认日志在 $TMPDIR/adb.<用户编号>.log，保留最近 30 天。
  超过 10 MiB 时保留最新约 8 MiB。自定义日志路径不参与清理。

首次无线配对（Android 11 或更新版本）
  1. 让 Mac 和手机连到同一个可信 Wi-Fi，打开手机的「开发者选项 → 无线调试」。
  2. 点「使用配对码配对设备」，运行 phone pair 地址:配对端口，再输入配对码。
  3. 如果 phone list 里还没有无线设备，用「无线调试」主页面当前显示的
     地址和连接端口运行 phone connect 地址:连接端口，然后运行 phone。

常见状态
  unauthorized  解锁手机，确认调试授权提示，再运行 phone list。
  offline       重新插拔 USB 数据线，或用手机当前的无线地址和端口重新连接。
  列表为空      检查手机是否已开启 USB 调试或无线调试。'
            return 0 ;;
        update)
            (( $# == 1 )) || { print -ru2 -- "$usage"; return 2; }
            local brew_bin
            brew_bin=$(whence -p brew) || { print -ru2 -- 'phone：找不到 brew，更新 scrcpy 需要 Homebrew。'; return 127; }
            print -ru2 -- 'phone：正在刷新 Homebrew 并检查 scrcpy 更新…'
            "$brew_bin" update --quiet || return $?
            HOMEBREW_NO_AUTO_UPDATE=1 "$brew_bin" upgrade --formula scrcpy
            return $? ;;
        pair|connect)
            if (( $# == 1 )); then
                if [[ $mode == pair ]]; then
                    print -r -- '在手机的「开发者选项 → 无线调试」中点「使用配对码配对设备」。'
                    print -r -- '运行 phone pair 地址:配对端口，然后按 ADB 的提示输入配对码。'
                else
                    print -r -- '运行 phone connect 地址:连接端口。请用「无线调试」主页面显示的地址和端口。'
                fi
                return 0
            fi
            endpoint=$2
            endpoint_host=${endpoint%:*}
            if (( $# != 2 )) || [[ $endpoint == -* || $endpoint == *[[:space:]]* || $endpoint != ?*:[0-9]## ]] ||
                [[ $endpoint_host == *:* && $endpoint_host != \[*\] ]]; then
                print -ru2 -- "$usage"
                return 2
            fi ;;
        list)
            (( $# == 1 )) || { print -ru2 -- "$usage"; return 2; } ;;
        folder)
            (( $# <= 2 )) && [[ $# == 1 || -n $2 ]] || { print -ru2 -- "$usage"; return 2; }
            shift
            /bin/zsh -f "$script_dir/phone-transfer.zsh" folder "$@"
            return $? ;;
        clip)
            [[ $# == 2 && $2 == (text|screen|push|pull|wechat|saved) ]] ||
                { print -ru2 -- '用法：phone clip text|screen|push|pull|wechat|saved'; return 2; } ;;
        search)
            (( $# == 2 || $# == 3 )) && [[ $2 == *[^[:space:]]* && ( $# == 2 || -n $3 ) ]] ||
                { print -ru2 -- '用法：phone search 关键词 [手机目录]'; return 2; } ;;
        send|get)
            local -a transfer_files
            local get_folder=
            local parse_options=yes
            shift
            while (( $# )); do
                if [[ $mode == get && $parse_options == yes && $1 == --to ]]; then
                    [[ -n $2 && -z $get_folder ]] || { print -ru2 -- "$usage"; return 2; }
                    get_folder=$2
                    shift 2
                elif [[ $parse_options == yes && $1 == -- ]]; then
                    parse_options=no
                    shift
                else
                    [[ -n $1 ]] || { print -ru2 -- "$usage"; return 2; }
                    transfer_files+=("$1")
                    shift
                fi
            done
            set -- "$mode" "${transfer_files[@]}"
            if [[ $mode == get ]]; then
                set -- "$mode" --to "$get_folder" "${transfer_files[@]}"
            fi ;;
        usb)
            [[ $# -le 2 && $2 != -* ]] || { print -ru2 -- "$usage"; return 2; }
            requested=$2 ;;
        -s)
            [[ $# == 2 && -n $2 && $2 != -* ]] || { print -ru2 -- "$usage"; return 2; }
            requested=$2 ;;
        auto)
            (( $# == 0 )) || { print -ru2 -- "$usage"; return 2; } ;;
        *)
            print -ru2 -- "$usage"
            return 2 ;;
    esac

    local screen_off=yes keyboard_mode= screen_timeout= keep_active=yes keep_active_explicit=no option
    local touch_client=$script_dir/phone-scrcpy-touch trackpad=wheel
    local server_file=$script_dir/scrcpy-server sync_text=yes sync_images=yes
    [[ -x $touch_client ]] && trackpad=touch
    for option in "${launch_options[@]}"; do
        case $option in
            -S|--screen-off) screen_off=yes ;;
            --screen-on) screen_off=no ;;
            --keyboard=*) keyboard_mode=${option#*=} ;;
            --no-clipboard-autosync) sync_text=no ;;
            --no-image-autosync) sync_images=no ;;
            --trackpad=*) trackpad=${option#*=} ;;
            --keep-active) keep_active_explicit=yes ;;
            --screen-off-timeout=*)
                screen_timeout=${option#*=}
                if [[ $screen_timeout != [0-9]## || ${#screen_timeout} -gt 7 ]] ||
                    (( 10#$screen_timeout < 1 || 10#$screen_timeout > 2147483 )); then
                    print -ru2 -- 'phone：--screen-off-timeout 需要 1～2147483 的整数秒，例如 --screen-off-timeout=300；不自动休眠请用 --keep-active。'
                    return 2
                fi
                screen_timeout=$(( 10#$screen_timeout )) ;;
        esac
    done
    if [[ -n $screen_timeout ]]; then
        if [[ $keep_active_explicit == yes ]]; then
            print -ru2 -- 'phone：--screen-off-timeout 与 --keep-active 不能同时使用，请选择自动休眠时间或保持运行。'
            return 2
        fi
        keep_active=no
    fi

    adb_bin=$(whence -p adb) || { print -ru2 -- 'phone：找不到 adb。'; return 127; }
    local devices serial state details kind target hardware_serial
    local -a candidates usb_devices wireless_devices
    local adb_result=0 log_guard=$script_dir/phone-adb-log
    case $mode in
        list) "$adb_bin" devices -l || adb_result=$? ;;
        pair|connect) "$adb_bin" "$mode" "$endpoint" || adb_result=$? ;;
        *) devices=$("$adb_bin" devices -l) || adb_result=$? ;;
    esac
    # The first ADB command may have started the server and opened its log.
    if [[ -x $log_guard && -z $ADB_SERVER_SOCKET && -z $ANDROID_ADB_SERVER_ADDRESS &&
          -z $ANDROID_ADB_SERVER_PORT && -z $ANDROID_ADB_LOG_PATH ]]; then
        "$log_guard" </dev/null >/dev/null 2>&1 &!
    fi
    if (( adb_result )) || [[ $mode == (list|pair|connect) ]]; then
        return $adb_result
    fi

    while IFS=$' \t' read -r serial state details; do
        [[ $state == device && $serial != emulator-<-> ]] || continue
        if [[ " $details" == *[[:blank:]]usb:* ]]; then
            kind=usb
        elif [[ $serial == ?*:[0-9]## || $serial == *._adb-tls-connect._tcp* || $serial == *._adb._tcp* ]]; then
            kind=wireless
        else
            kind=unknown
        fi
        [[ $mode != usb || $kind == usb ]] || continue
        [[ -z $requested || $serial == "$requested" ]] || continue
        candidates+=("$serial")
        case $kind in
            usb) usb_devices+=("$serial") ;;
            wireless) wireless_devices+=("$serial") ;;
        esac
    done <<< "$devices"

    if (( ${#candidates} == 1 )); then
        target=$candidates[1]
    elif [[ $mode == (auto|send|get|search|clip) ]] && (( ${#candidates} == 2 && ${#usb_devices} == 1 && ${#wireless_devices} == 1 )); then
        # A TCP endpoint and a USB serial may represent the same handset.
        if hardware_serial=$("$adb_bin" -s "$wireless_devices[1]" shell -T getprop ro.serialno 2>/dev/null) &&
            [[ ${hardware_serial%$'\r'} == "$usb_devices[1]" ]]; then
            target=$wireless_devices[1]
        fi
    fi

    if [[ -z $target ]]; then
        if (( ${#candidates} == 0 )); then
            print -ru2 -- 'phone：没有符合条件的在线设备。请检查无线调试，或解锁手机并允许 USB 调试。'
        elif [[ $mode == (send|get|search|clip) ]]; then
            print -ru2 -- "phone：有多台在线设备，请用 phone -s 序列号 $mode 指定手机。"
        else
            print -ru2 -- 'phone：无法唯一确定目标。请从下方复制序列号，运行 phone -s 序列号。'
        fi
        print -ru2 -- "$devices"
        return 1
    fi

    if [[ $mode == (send|get|search|clip) ]]; then
        shift
        /bin/zsh -f "$script_dir/phone-transfer.zsh" "$mode" "$adb_bin" "$target" "$@"
        return $?
    fi

    if [[ -z $keyboard_mode ]]; then
        if [[ $trackpad == touch ]]; then keyboard_mode=mac; else keyboard_mode=uhid; fi
    fi
    if [[ $keyboard_mode == mac ]]; then
        scrcpy_options=(--keyboard=sdk --prefer-text)
    else
        scrcpy_options=("--keyboard=$keyboard_mode")
    fi
    if [[ $trackpad == touch || $keyboard_mode == mac ||
          ( -x $touch_client && -r $script_dir/phone-scrcpy-server.jar ) ]]; then
        # Older bundles cannot distinguish Mac IME commits from a phone copy.
        if [[ -r $script_dir/phone-scrcpy-server.jar ]]; then
            server_file=$script_dir/phone-scrcpy-server.jar
        elif [[ $keyboard_mode == mac && $sync_text == yes ]]; then
            sync_text=no
            print -ru2 -- 'phone：缺少新版剪贴板组件，已关闭自动同步。请更新 phone-mirror。'
        fi
        [[ -x $touch_client && -r $server_file ]] || {
            print -ru2 -- 'phone：缺少内置客户端或配套服务端。请重新安装 phone-mirror，或用 phone --trackpad=wheel --keyboard=uhid 投屏。'
            return 1
        }
        scrcpy_bin=$touch_client
    else
        scrcpy_bin=$(whence -p scrcpy) || { print -ru2 -- 'phone：找不到 scrcpy。'; return 127; }
    fi
    if [[ $sync_text == no ]]; then
        scrcpy_options+=(--no-clipboard-autosync)
    fi
    if [[ $sync_text == no || $server_file != $script_dir/phone-scrcpy-server.jar ||
          ! -x $script_dir/phone-pasteboard ]]; then
        sync_images=no
    fi
    if [[ $screen_off == yes ]]; then
        scrcpy_options+=(--turn-screen-off)
    fi
    if [[ -n $screen_timeout ]]; then
        scrcpy_options+=("--screen-off-timeout=$screen_timeout")
    elif [[ $keep_active == yes ]]; then
        scrcpy_options+=(--keep-active)
    fi
    print -ru2 -- 'phone · 以下快捷键在投屏窗口内使用，Option 指左 Option
  屏幕：Option+O 熄屏继续投屏 / Option+Shift+O 点亮
  导航：⌘1 主屏幕 / ⌘2 最近任务 / Option+B 返回
  文字：Option+C 复制 / Option+V 粘贴到手机
  图片：⌘C 复制当前手机画面 / ⌥⌘C 取回安卓剪贴板图片 / ⌘V 粘贴到手机
  微信：⇧⌘V 选收件人分享 / ⇧⌘C 复制刚保存的微信图片到 Mac
  窗口：Option+F 全屏 / Option+Q 退出'
    if [[ $trackpad == touch ]]; then
        print -ru2 -- '  触控板：双指轻扫模拟单指拖动，松手由手机处理惯性。'
    fi
    if [[ $sync_images == yes ]]; then
        print -ru2 -- '  同步：手机复制文字或可读取的图片后，切回 Mac 按 ⌘V 粘贴。'
    elif [[ $sync_text == yes ]]; then
        print -ru2 -- '  文字：在手机上长按点「复制」，切回 Mac 按 ⌘V 粘贴。'
    else
        print -ru2 -- '  文字：本次投屏已关闭自动同步，可用左 Option+C 复制选中文字。'
    fi
    if [[ $keyboard_mode == mac ]]; then
        print -ru2 -- '  键盘：用 Mac 输入法切换中英文、选词。中文和表情会覆盖手机剪贴板，不会自动传回 Mac。'
    elif [[ $keyboard_mode == uhid ]]; then
        print -ru2 -- '  键盘：Option+K 设置手机实体键盘布局，中文由手机输入法处理'
    fi
    if [[ -n $screen_timeout ]]; then
        print -ru2 -- "  休眠：空闲 ${screen_timeout} 秒后自动休眠，正常退出投屏后恢复原值。"
    elif [[ $keep_active == yes ]]; then
        print -ru2 -- '  休眠：投屏期间阻止空闲休眠，退出投屏后结束。'
    fi
    print -ru2 -- '  手机被手动点亮后，按 Option+O 可重新熄屏，投屏会继续。
  文件：⌘U 发到手机 / ⌘D 取回 Mac / ⌘, 选择 Mac 保存目录'
    local hotkeys_bin=$script_dir/phone-hotkeys
    (
        unset PHONE_IMAGE_SYNC
        if [[ $scrcpy_bin == $touch_client ]]; then
            export SCRCPY_SERVER_PATH=$server_file
            unset PHONE_MAC_INPUT PHONE_NATIVE_WHEEL
            if [[ $keyboard_mode == mac ]]; then export PHONE_MAC_INPUT=1; fi
            if [[ $trackpad == wheel ]]; then export PHONE_NATIVE_WHEEL=1; fi
            if [[ $sync_images == yes ]]; then export PHONE_IMAGE_SYNC=1; fi
        fi
        if [[ -x $hotkeys_bin ]]; then
            "$hotkeys_bin" "$adb_bin" "$target" </dev/null &!
        else
            print -ru2 -- 'phone：找不到 phone-hotkeys，投屏窗口的导航和文件快捷键暂不可用。'
        fi
        ADB="$adb_bin" exec "$scrcpy_bin" --serial="$target" "${scrcpy_options[@]}"
    )
}

if [[ $ZSH_EVAL_CONTEXT == toplevel ]]; then
    phone "$@"
fi
