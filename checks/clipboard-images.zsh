#!/bin/zsh -f
# First argument is the patched scrcpy 5.0.1 source tree after a release
# build with Meson. Optionally supply a PNG >64 KiB and more image formats.
set -eu
setopt extendedglob
src=${1:A}
shift
if (( $# )); then images=("${@:A}"); else images=("${0:A:h:h}/docs/download-picker.png"); fi
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/phone-image-check.XXXXXXXX")
board=$work/phone-pasteboard
export PHONE_TEST_PASTEBOARD=phone.test.$(/usr/bin/uuidgen)
cleanup_test() {
    if [[ -x $board ]]; then
        "$board" clear || :
        "$board" release || :
    fi
    /bin/rm -rf -- "$work"
}
trap cleanup_test EXIT
frameworks=(-framework AppKit -framework UniformTypeIdentifiers -framework ImageIO)
clang -Os -fobjc-arc -DPHONE_TEST_PASTEBOARD phone-pasteboard.m "${frameworks[@]}" -o "$board"
objects=("$src"/build/app/scrcpy.p/*.o~*/src_main.c.o)
clang -Os -DNDEBUG -fobjc-arc -I"$src/build/app" -I"$src/app/src" checks/clipboard-receiver.m \
    "${objects[@]}" $(pkg-config --cflags --libs sdl3 libavcodec libavutil libavformat libswresample libusb-1.0) \
    "${frameworks[@]}" -o "$work/receiver"
export TMPDIR="$work/临时 directory/"
mkdir -p "$TMPDIR"
PHONE_IMAGE_SYNC=1 "$work/receiver" "${images[@]}" > "$work/receipt" 2>"$work/log" || {
    cat "$work/receipt" "$work/log"
    exit 1
}
grep '^OK' "$work/receipt"
# Foundation may ignore TMPDIR. Check only the exact URLs read from our
# private board, including every replaced image, wherever they were created.
files=("${(@f)$(sed -n 's/^FILE //p' "$work/receipt")}")
last=$files[-1]
[[ -n $last && -s $last ]]
[[ $("$board" export "$work/returned") == image/png ]]
cmp "$images[1]" "$work/returned"
"$board" verify "$last" "$("$board" count)"
cmp "$images[1]" "$last"
"$board" clear
for attempt in {1..60}; do
    left=0
    for file in "${files[@]}"; do
        if [[ -d ${file:h} ]]; then left=1; fi
    done
    (( !left )) && break
    sleep 0.1
done
(( !left ))
if grep -q '未能从 Mac 剪贴板读回图片' "$work/log"; then cat "$work/log"; exit 1; fi
print 'OK clipboard survives receiver exit and temporary files are reclaimed'
