#!/bin/zsh -f
# Run with zsh checks/clipboard.zsh on a Mac. No phone or system clipboard required.
set -eu
cd "${0:A:h:h}"
work=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/phone-check.XXXXXXXX")
board=$work/phone-pasteboard
export PHONE_TEST_PASTEBOARD=phone.test.$(/usr/bin/uuidgen)
cleanup_test() {
    if [[ -x $board ]]; then "$board" release || :; fi
    /bin/rm -rf -- "$work"
}
trap cleanup_test EXIT
clang -Os -fobjc-arc -DPHONE_TEST_PASTEBOARD phone-pasteboard.m \
    -framework AppKit -framework ImageIO -framework UniformTypeIdentifiers -o "$board"
cp phone.zsh phone-transfer.zsh "$work/"
touch "$work/phone-clipboard.jar" "$work/scrcpy-server"
export PATH="$work:/usr/bin:/bin:/usr/sbin:/sbin"
export TEST_CLIP_DATA="$work/text"
export FIXTURE="$PWD/docs/download-picker.png"
cat > "$work/adb" <<'EOF'
#!/bin/zsh -f
case "$*" in
    'devices -l') print 'mock device usb:1' ;;
    '-s mock shell -T screencap -p')
        if [[ -n ${SIMULATE_NEW_COPY:-} ]]; then "${0:A:h}/phone-pasteboard" clear; fi
        cat "$FIXTURE" ;;
    '-s mock shell -T mktemp -d /data/local/tmp/phone-clip.XXXXXXXX')
        print /data/local/tmp/phone-clip.fixture ;;
    '-s mock push '*|'-s mock shell -T rm -f '*) exit 0 ;;
    '-s mock shell -T '*" app_process / PhoneClipboard read-text")
        case ${TEST_COPY_CASE:-} in
            empty) exit 4 ;;
            partial) printf '\000\000\000\010bad'; exit 1 ;;
            invalid) printf '\000\000\000\001\377' ;;
            extra) printf '\000\000\000\001ab' ;;
            oversized) printf '\000\020\000\001' ;;
            *) cat "$TEST_CLIP_DATA" ;;
        esac
        if [[ -n ${SIMULATE_NEW_COPY:-} ]]; then "${0:A:h}/phone-pasteboard" clear; fi ;;
    *) exit 2 ;;
esac
EOF
chmod +x "$work/adb"
capture() {
    /bin/zsh -f "$work/phone-transfer.zsh" clip "$work/adb" mock screen
}

# macOS supplies a trailing slash in TMPDIR. Exercise both forms.
for suffix in / ''; do
    export TMPDIR="$work/临时 directory$suffix"
    mkdir -p "$TMPDIR"
    capture
    files=("$TMPDIR"/phone-clip.*/Phone-*.png(N))
    (( $#files == 1 ))
    cmp "$FIXTURE" "$files[1]"
    [[ $("$board" export "$work/returned") == image/png ]]
    cmp "$FIXTURE" "$work/returned"
    "$board" clear
    for attempt in {1..50}; do
        [[ -d ${files[1]:h} ]] || break
        sleep 0.1
    done
    [[ ! -d ${files[1]:h} ]]
done

# A new copy during transfer wins. The stale screenshot must not be published.
if SIMULATE_NEW_COPY=1 capture >"$work/log" 2>&1; then exit 1; fi
grep -q 'Mac 剪贴板有新内容' "$work/log"
[[ -z $(find "$TMPDIR" -name 'phone-clip.*') ]]

# Exercise the CLI all the way through a second process reading the result.
# Include a trailing newline, which shell command substitution would lose.
printf '中文 👩‍💻\nsecond line  \n' > "$work/expected"
bytes=$(stat -f %z "$work/expected")
printf "\000\000\000\\$(printf '%03o' "$bytes")" > "$TEST_CLIP_DATA"
cat "$work/expected" >> "$TEST_CLIP_DATA"
"$work/phone.zsh" -s mock clip text > "$work/log"
[[ $("$board" paste "$work/readback") == text/plain ]]
cmp "$work/expected" "$work/readback"
if grep -Fq 'second line' "$work/log"; then exit 1; fi
before=$("$board" count)
for scenario in empty partial invalid extra oversized; do
    if TEST_COPY_CASE=$scenario "$work/phone.zsh" clip text > "$work/log" 2>&1; then exit 1; fi
    [[ $("$board" count) == $before ]]
done
if SIMULATE_NEW_COPY=1 "$work/phone.zsh" clip text > "$work/log" 2>&1; then exit 1; fi
grep -q 'Mac 剪贴板有新内容' "$work/log"
[[ -z $(find "$TMPDIR" -name 'phone-clip.*') ]]

# Catch the original regression at launch. Even a correct server cannot
# forward menu copies if the client always passes --no-clipboard-autosync.
cat > "$work/phone-scrcpy-touch" <<'EOF'
#!/bin/zsh -f
print -r -- "${PHONE_IMAGE_SYNC:-0}" > "${0:A:h}/images"
print -r -- "${SCRCPY_SERVER_PATH:t} ${PHONE_MAC_INPUT:-0} ${PHONE_NATIVE_WHEEL:-0} $*"
EOF
chmod +x "$work/phone-scrcpy-touch"
touch "$work/phone-scrcpy-server.jar"
launch() { "$work/phone.zsh" "$@" 2>"$work/launch-log"; }
mac='phone-scrcpy-server.jar 1 0 --serial=mock --keyboard=sdk --prefer-text'
[[ $(launch) == "$mac --turn-screen-off --keep-active" ]]
[[ $(<"$work/images") == 1 ]]
export PHONE_IMAGE_SYNC=1 # must not defeat either opt-out
[[ $(launch --no-image-autosync) == "$mac --turn-screen-off --keep-active" ]]
[[ $(<"$work/images") == 0 ]]
[[ $(launch usb --no-clipboard-autosync) == "$mac --no-clipboard-autosync --turn-screen-off --keep-active" ]]
[[ $(<"$work/images") == 0 ]]
[[ $(launch -s mock --keyboard=mac --trackpad=wheel --screen-on) == "${mac/1 0/1 1} --keep-active" ]]
[[ $(<"$work/images") == 1 ]]
[[ $(launch --trackpad=wheel) == "phone-scrcpy-server.jar 0 1 --serial=mock --keyboard=uhid --turn-screen-off --keep-active" ]]
[[ $(<"$work/images") == 1 ]]
for keyboard in uhid sdk; do
    [[ $(launch --keyboard=$keyboard) == "phone-scrcpy-server.jar 0 0 --serial=mock --keyboard=$keyboard --turn-screen-off --keep-active" ]]
    [[ $(<"$work/images") == 1 ]]
done
mv "$work/phone-scrcpy-server.jar" "$work/older-bundle"
[[ $(launch) == "scrcpy-server ${mac#* } --no-clipboard-autosync --turn-screen-off --keep-active" ]]
grep -q '缺少新版剪贴板组件' "$work/launch-log"
[[ $(<"$work/images") == 0 ]]
print 'Clipboard and launcher checks passed'
