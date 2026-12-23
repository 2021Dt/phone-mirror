#!/bin/zsh -f
# Run with zsh checks/adb-log.zsh on macOS. Only uses a private test directory.
set -eu
cd "${0:A:h:h}"
work=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/phone-log.XXXXXXXX")
trap '/bin/rm -rf -- "$work"' EXIT
guard=$work/phone-adb-log
clang -Os -Wall -Wextra -Werror phone-adb-log.c -o "$guard"
unset ANDROID_ADB_LOG_PATH
export TMPDIR="$work/test logs/"
mkdir "$TMPDIR"
log=$TMPDIR/adb.$(id -u).log
"$guard"
[[ ! -e $log ]]

old=$(date -v-31d '+%m-%d %H:%M:%S.000')
recent=$(date -v-29d '+%m-%d %H:%M:%S.000')
banner='--- adb starting (pid 1234) ---'
printf '%s\n' "$banner" "$old expired" 'old details' > "$log"
printf '%s\n' "$banner" "$recent current" 'current details' > "$work/expected"
cat "$work/expected" >> "$log"
inode=$(stat -f %i "$log")
"$guard"
cmp "$log" "$work/expected"
[[ $(stat -f %i "$log") == $inode ]]
printf '%s\n%s' "$old expired" "$recent incomplete" > "$log"
"$guard"
printf '%s' "$recent incomplete" | cmp - "$log"
print 'no timestamp' > "$log"
touch -t "$(date -v-31d +%Y%m%d%H%M.%S)" "$log"
"$guard"
[[ ! -s $log ]]

# The newest 8 MiB start in the middle of a line. Keep the next whole line.
awk 'BEGIN {for (i=0; i<49152; i++) printf "%0255d\n", i}' > "$log"
print "$recent newest" >> "$log"
TMPDIR="${TMPDIR%/}" "$guard"
bytes=$(stat -f %z "$log")
(( bytes > 8*1024*1024-256 && bytes <= 8*1024*1024 ))
[[ $(head -1 "$log") == $(printf '%0255d' 16385) ]]
[[ $(tail -1 "$log") == "$recent newest" && $(stat -f %i "$log") == $inode ]]
"$guard"
[[ $(stat -f %z "$log") == $bytes ]]

# Never follow a link or touch a user-specified destination.
print "$old protected" > "$log"
cp "$log" "$work/custom"
ANDROID_ADB_LOG_PATH="$work/custom" "$guard"
[[ -s $log && -s $work/custom ]]
mv "$log" "$work/original"
ln -s "$work/original" "$log"
"$guard"
[[ -s $work/original ]]
unlink "$log"
ln "$work/original" "$log"
"$guard"
[[ -s $work/original ]]
print 'ADB log retention, size, inode and path checks passed.'
