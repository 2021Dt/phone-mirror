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
cp phone-transfer.zsh "$work/"
export FIXTURE="$PWD/docs/download-picker.png"
cat > "$work/adb" <<'EOF'
#!/bin/zsh -f
[[ "$*" == '-s mock shell -T screencap -p' ]] || exit 2
if [[ -n ${SIMULATE_NEW_COPY:-} ]]; then "${0:A:h}/phone-pasteboard" clear; fi
cat "$FIXTURE"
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
print 'Clipboard checks passed'
