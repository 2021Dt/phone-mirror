#!/bin/zsh -f
# Local download preferences and transfers for the device selected by phone.
emulate -L zsh
setopt extendedglob

mode=$1
adb_bin=$2
serial=$3
picker=${0:A:h}/phone-picker.js
downloads=$HOME/Downloads
preference=${XDG_CONFIG_HOME:-$HOME/.config}/phone-mirror/download-dir
remote_downloads=/sdcard/Download
local_stage=
remote_stage=
failure_message=

remote() { "$adb_bin" -s "$serial" shell -T "$1"; }
choose() { /usr/bin/osascript -l JavaScript "$picker" "$@"; }

# The open picker starts one short-lived reader per request. Exec adb so that
# cancelling the read also stops the process that is talking to the phone.
if [[ $mode == list ]]; then
    file=$4
    [[ $# == 4 && $file == /sdcard/* && "/$file/" != */../* ]] || exit 2
    list_command='
        for entry in ./* ./.[!.]* ./..?*; do
            if [ -d "$entry" ]; then kind=D
            elif [ -f "$entry" ]; then kind=F
            else continue
            fi
            printf "%s%s\000" "$kind" "${entry#./}"
        done'
    exec "$adb_bin" -s "$serial" shell -T "cd ${(qq)file} && [ -r . ] && $list_command"
fi

if [[ $mode == (search|search0) ]]; then
    [[ $# -ge 4 && $# -le 5 && $4 == *[^[:space:]]* ]] || exit 2
    folder=${5:-/sdcard}
    [[ $folder == /* ]] || folder=/sdcard/$folder
    folder=${folder%/}
    if [[ $folder != /sdcard(|/*) || "/$folder/" == */../* ]]; then
        print -ru2 -- 'phone：请指定 /sdcard 下的目录，例如 Download 或 /sdcard/DCIM。'
        exit 2
    fi
    # Escape find's pattern characters, then quote both arguments for the device shell.
    pattern="*${4//(#m)[*?\[\]\\]/\\$MATCH}*"
    search_command="dir=${(qq)folder} pattern=${(qq)pattern}"'
        [ -d "$dir" ] && [ -r "$dir" ] && [ -x "$dir" ] || exit 2
        # Keep NUL-delimited paths on stdout even if some app folders deny access.
        exec 3>&1
        errors=$(find -H "$dir" -type d ! -readable -prune -o \
            -iname "$pattern" -type f -readable -print0 2>&1 >&3) || {
            case "$errors" in
                *"Permission denied"*) exit 3 ;;
                *) printf "%s\n" "$errors" >&2; exit 2 ;;
            esac
        }'
    if [[ $mode == search0 ]]; then
        exec "$adb_bin" -s "$serial" shell -T "$search_command"
    fi
    matches=$(remote "$search_command")
    case $? in
        0) ;;
        3) print -ru2 -- 'phone：已跳过无权访问的目录。' ;;
        *) print -ru2 -- 'phone：搜索失败，请检查连接、目录和读取权限。'; exit 1 ;;
    esac
    if [[ -n $matches ]]; then
        matches=${matches%$'\0'}
        print -rl -- "${(@V0)matches}"
    else
        print -ru2 -- 'phone：未找到匹配的文件。'
    fi
    exit 0
fi

fail() { failure_message=$*; print -ru2 -- "phone：$failure_message"; exit 1; }
report_success() {
    print -r -- "phone：$1"
    if [[ $PHONE_WINDOW_FEEDBACK == 1 ]]; then
        choose notify "$1" >/dev/null || :
    fi
}
check_folder() {
    [[ -d $1 && -w $1 && -x $1 ]] || fail "保存目录不可用：$1。请选择已存在且可写的文件夹。"
}
pick_path() {
    # Preserve newlines in a chosen path, removing just osascript's output terminator.
    REPLY=$(choose "$@" && printf '.') || exit 1
    REPLY=${REPLY%.}
    REPLY=${REPLY%$'\n'}
    [[ -n $REPLY ]] || exit 0
}
pick_files() {
    local selection_file=$local_stage/selection records
    : > "$selection_file" || fail '无法创建文件选择清单。'
    choose "$@" "$selection_file" >/dev/null || fail '文件选择器未能完成。'
    records=$(< "$selection_file") || fail '无法读取选择的文件。'
    [[ -n $records ]] || exit 0
    [[ $records == *$'\0' ]] || fail '文件选择清单不完整，请重试。'
    records=${records%$'\0'}
    files=("${(@0)records}")
}
cleanup() {
    local result=$?
    if [[ -n $local_stage ]]; then /bin/rm -rf -- "$local_stage"; fi
    if [[ -n $remote_stage ]]; then
        local staged_files="${(qq)remote_stage}/payload"
        if [[ $mode == clip ]]; then
            staged_files="${(qq)remote_stage}/phone-clipboard.jar ${(qq)remote_stage}/scrcpy-server"
        fi
        remote "rm -f $staged_files && rmdir ${(qq)remote_stage}" >/dev/null ||
            print -ru2 -- "phone：未能清理手机上的临时目录 $remote_stage"
    fi
    if [[ $PHONE_WINDOW_FEEDBACK == 1 && $result != (0|130|143) ]]; then
        if [[ $mode == clip ]]; then
            choose notify "${failure_message:-请检查手机连接和剪贴板。}" >/dev/null || :
        else
            choose error "${failure_message:-请检查手机连接和保存目录，然后重试。}" >/dev/null || :
        fi
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
# Shortcut workers run in a background process group and never read from the terminal.
if [[ $PHONE_WINDOW_FEEDBACK == 1 ]]; then
    trap '' TTIN TTOU
fi

copy_image_to_mac() {
    local board=$1 payload=$2 generation=$3 label=$4 result receipt written name
    receipt=$("$board" receive "$payload" "$generation")
    result=$?
    (( result != 5 )) || fail 'Mac 剪贴板有新内容，已保留。'
    (( result != 4 )) || fail '手机返回的图片不完整或格式不受支持。'
    (( result == 0 )) || fail '无法将这张图片放入 Mac 剪贴板。'
    written=${receipt%%$'\n'*}
    name=${receipt#*$'\n'}
    [[ $written == <-> && $name == Phone-*.* && $name != */* && -s $local_stage/$name ]] ||
        fail '无法确认图片已复制，请重试。'
    payload=$local_stage/$name
    "$board" verify "$payload" "$written"
    result=$?
    (( result != 5 )) || fail 'Mac 剪贴板有新内容，已保留。'
    (( result == 0 )) || fail '未能从 Mac 剪贴板读回图片，请重试。'

    # Hand off only this item's private staging file. It remains available to
    # Finder until the clipboard is replaced, even after the mirror closes.
    (
        trap - EXIT
        "$board" wait-for-change "$written"
        /bin/rm -f -- "$payload"
        /bin/rmdir -- "$local_stage"
    ) </dev/null >/dev/null 2>&1 &!
    local_stage=
    report_success "${label}已复制，切回 Mac 应用或 Finder 按 ⌘V 粘贴。"
}

transfer_clip() {
    local action=$1 tools_dir=${picker:h}
    local board=$tools_dir/phone-pasteboard
    local generation mime size name command_line result uri reply stage
    local export_mode=export
    [[ -x $board && ( $action == screen || ( -r $tools_dir/phone-clipboard.jar && -r $tools_dir/scrcpy-server ) ) ]] ||
        fail '缺少剪贴板组件，请重新安装 phone-mirror。'
    local_stage=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/phone-clip.XXXXXXXX") || exit 1
    local payload=$local_stage/clip
    case $action in
        screen|pull|saved|text)
            generation=$("$board" count) || fail '无法访问 Mac 剪贴板。'
            if [[ $action == screen ]]; then
                # Stream the phone display directly. Never use a stale Android
                # clipboard image, create a gallery entry, or send a copy key.
                remote 'screencap -p' </dev/null > "$payload" && [[ -s $payload ]] ||
                    fail '无法截取手机画面，请检查连接和当前页面的截屏限制。'
                copy_image_to_mac "$board" "$payload" "$generation" '手机画面'
                return
            fi ;;
        paste|push|wechat)
            [[ $action != paste ]] || export_mode=paste
            mime=$("$board" "$export_mode" "$payload")
            result=$?
            (( result != 5 )) || fail 'Mac 剪贴板已变化，请重新粘贴。'
            (( result == 0 )) || fail '请复制一张图片、截图或单个图片文件（最多 64 MB）。'
            [[ $mime == (image/png|image/jpeg|image/gif|image/webp|text/plain) ]] || fail '无法识别剪贴板格式。'
            size=$(/usr/bin/stat -f %z "$payload") || exit 1
            name="Phone-$(/usr/bin/uuidgen).${mime#*/}" ;;
        *) fail '未知的剪贴板操作。' ;;
    esac

    stage=$(remote 'mktemp -d /data/local/tmp/phone-clip.XXXXXXXX') || fail '无法在手机上准备剪贴板组件。'
    [[ $stage == /data/local/tmp/phone-clip.[a-zA-Z0-9]## ]] || fail '手机返回的临时目录无效。'
    remote_stage=$stage
    "$adb_bin" -s "$serial" push "$tools_dir/phone-clipboard.jar" "$tools_dir/scrcpy-server" "$stage/" > /dev/null 2>&1 ||
        fail '无法传送剪贴板组件，请检查手机连接。'
    command_line="cd $stage && chmod 400 phone-clipboard.jar scrcpy-server && CLASSPATH=$stage/phone-clipboard.jar:$stage/scrcpy-server app_process / PhoneClipboard"
    if [[ $action == text ]]; then
        local -a results
        remote "$command_line read-text" </dev/null | "$board" receive-text "$generation"
        results=("${pipestatus[@]}")
        (( results[1] != 4 )) || fail '手机剪贴板里没有可读取的文字。'
        (( results[1] != 5 )) || fail '手机剪贴板中的文字超过 1 MiB。'
        (( results[2] != 5 )) || fail 'Mac 剪贴板有新内容，已保留。'
        (( results[1] == 0 && results[2] == 0 )) || fail '未能完整取回手机文字，请检查连接后重试。'
        report_success '手机文字已复制到 Mac，按 ⌘V 粘贴。'
        return
    fi
    if [[ $action == (pull|saved) ]]; then
        remote "$command_line $action" > "$payload"
        result=$?
        if (( result == 4 )); then
            [[ $action != saved ]] || fail '没有找到最近 3 分钟微信保存的图片。请先在微信中长按图片并保存。'
            fail '手机剪贴板里没有可读取的图片。微信里也可以长按保存图片，再按 ⇧⌘C。'
        fi
        (( result == 0 )) || fail '手机图片读取失败。可在微信中保存图片，再按 ⇧⌘C。'
        copy_image_to_mac "$board" "$payload" "$generation" '图片'
        return
    fi
    if [[ $mime == text/plain ]]; then
        remote "$command_line text" < "$payload" || fail '文字粘贴失败，请尝试左 Option+V。'
        return
    fi
    local mode_on_phone=push
    [[ $action != wechat ]] || mode_on_phone=wechat
    uri=$(remote "$command_line $mode_on_phone $mime $name $size" < "$payload")
    result=$?
    (( result != 6 )) || fail '图片已存入手机相册，但系统未写入剪贴板。可按 ⇧⌘V 打开微信分享。'
    (( result == 0 )) && [[ $uri == content://media/(external|external_primary)/images/media/<-> ]] ||
        fail '无法把图片传入手机，请检查连接和存储空间。'
    if [[ $action == wechat ]]; then
        reply=$(remote "am start -a android.intent.action.SEND -t $mime --grant-read-uri-permission --eu android.intent.extra.STREAM $uri -n com.tencent.mm/.ui.tools.ShareImgUI" 2>&1) &&
            [[ $reply != *Error* && $reply != *Exception* ]] || fail '微信分享未打开。图片已存入手机相册，请手动选择。'
        print -r -- 'phone：请在微信中选择收件人并确认。'
    elif [[ $action == push ]]; then
        report_success '图片已复制到手机剪贴板。'
    else
        print -r -- 'phone：图片已复制到手机。如果聊天框不支持图片粘贴，可按 ⇧⌘V 打开微信分享。'
    fi
}

case $mode in
    clip) transfer_clip "$4"; exit $? ;;
    folder)
        if [[ $2 == --reset ]]; then
            /bin/rm -f -- "$preference" || exit 1
            print -r -- "phone：已恢复默认保存目录 $downloads"
            exit 0
        fi
        if (( $# == 1 )); then
            pick_path folder
            folder=$REPLY
        else
            folder=$2
        fi
        [[ -n $folder ]] || fail '请选择保存目录。'
        folder=${folder:a}
        check_folder "$folder"
        [[ ! -d $preference ]] || fail "配置路径是目录：$preference"
        /bin/mkdir -p -- "${preference:h}" || exit 1
        local_stage=$(/usr/bin/mktemp -d "${preference:h}/.folder.XXXXXXXX") || exit 1
        (umask 077; print -rn -- "$folder" > "$local_stage/path") || exit 1
        /bin/mv -fh -- "$local_stage/path" "$preference" || exit 1
        report_success "以后取回的文件会保存到 $folder"
        exit 0 ;;
    send)
        shift 3
        files=("$@")
        if (( ! $#files )) || [[ $#files == 1 && -z $files[1] ]]; then
            local_stage=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/phone-send.XXXXXXXX") || exit 1
            pick_files send
        fi
        token=$(/usr/bin/uuidgen) || exit 1
        candidate_stage="$remote_downloads/.phone-send-$token"
        remote "mkdir -p $remote_downloads && mkdir ${(qq)candidate_stage}" ||
            fail '无法在手机的「下载」目录创建临时文件夹。'
        remote_stage=$candidate_stage
        destination=$remote_downloads ;;
    get)
        shift 3
        if [[ $1 == --to ]]; then
            (( $# >= 2 )) || fail '缺少保存目录。'
            chosen_folder=$2
            shift 2
            files=("$@")
        else
            # Older launchers pass a single file (or empty picker request), then the destination.
            chosen_folder=$2
            files=()
            [[ -z $1 ]] || files+=("$1")
        fi
        if [[ -n $chosen_folder ]]; then
            downloads=${chosen_folder:a}
        elif [[ -e $preference || -L $preference ]]; then
            [[ -f $preference ]] || fail "无法读取保存目录配置：$preference"
            downloads=$(/bin/cat "$preference" && printf '.') || exit 1
            downloads=${downloads%.}
            [[ $downloads == /* ]] || fail '保存目录配置无效，请运行 phone folder 重新选择。'
        else
            /bin/mkdir -p -- "$downloads" || exit 1
        fi
        check_folder "$downloads"
        local_stage=$(/usr/bin/mktemp -d "$downloads/.phone-get.XXXXXXXX") || exit 1
        if (( ! $#files )); then
            pick_files get "$adb_bin" "$serial" "${0:A}" "$local_stage/list"
        fi
        destination=$downloads ;;
    *) fail '未知的传输方向。' ;;
esac

transfer_file() {
    local file=$1 name=${1:t} stem extension= result
    reason="无法读取文件 $file"
    if [[ $mode == send ]]; then
        [[ -f $file && -r $file ]] || return 1
        reason="未能发送 $file"
        "$adb_bin" -s "$serial" push "${file:a}" "$remote_stage/payload" || return 1
    else
        [[ $file == /* ]] || file="$remote_downloads/$file"
        reason="文件不在手机共享存储中：$file"
        [[ -n $name && $file == (/sdcard/*|/storage/*) && "/$file/" != */../* ]] || return 1
        reason="手机上找不到可读取的文件 $file"
        remote "test -f ${(qq)file}" || return 1
        reason="未能下载 $file"
        "$adb_bin" -s "$serial" pull "$file" "$payload" && [[ -f $payload ]] || return 1
    fi

    stem=$name
    if [[ -n ${name:e} && -n ${name:r} ]]; then
        stem=${name:r}
        extension=.${name:e}
    fi
    local -i copy_number=0
    while true; do
        output="$destination/$name"
        reason="无法保存到 $output"
        if [[ $mode == get ]]; then
            # Publish atomically; use a noclobber reservation on volumes without hard links.
            if /bin/link "$payload" "$output" 2>/dev/null; then return 0; fi
            if [[ ! -e $output && ! -L $output ]] &&
               (setopt noclobber; : > "$output") 2>/dev/null; then
                /bin/mv -f -- "$payload" "$output" && return 0
                /bin/rm -f -- "$output"
                return 1
            fi
            [[ -e $output || -L $output ]] || return 1
        else
            # On Android shared storage, reserve the name before moving our finished payload.
            remote "dst=${(qq)output}; src=${(qq)remote_stage}/payload;"'
                if [ -e "$dst" ] || [ -L "$dst" ]; then exit 17; fi
                if (set -C; : > "$dst") 2>/dev/null; then
                    mv -f "$src" "$dst" && exit 0
                    rm -f "$dst"
                    exit 1
                fi
                if [ -e "$dst" ] || [ -L "$dst" ]; then exit 17; fi
                exit 1'
            result=$?
            (( result == 0 )) && return 0
            (( result == 17 )) || return 1
        fi
        (( ++copy_number ))
        name="$stem ($copy_number)$extension"
    done
}

integer completed=0 index=0
failed_names=()
for file in "${files[@]}"; do
    (( ++index ))
    # A successful download may be hard-linked into place. Each pull needs its own inode.
    payload="$local_stage/payload-$index"
    if transfer_file "$file"; then
        (( ++completed ))
        if (( $#files > 1 )); then print -r -- "phone：已保存到 $output"; fi
    else
        if (( $#files == 1 )); then fail "$reason"; fi
        print -ru2 -- "phone：$reason"
        failed_names+=("${file:t}")
    fi
    if [[ $mode == get ]]; then /bin/rm -f -- "$payload"; fi
done

if (( $#failed_names )); then
    sample="${(j:、:)failed_names[1,3]}"
    if (( $#failed_names > 3 )); then sample+=" 等"; fi
    fail "已完成 $completed/$#files 个文件。失败 $#failed_names 个：$sample。"
elif (( $#files == 1 )); then
    report_success "已保存到 $output"
else
    report_success "已保存 $completed 个文件到 $destination"
fi
