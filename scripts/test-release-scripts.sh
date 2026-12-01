#!/bin/bash
# The checks are strings run by `check`, so their variables are expanded there, not where they're written.
# shellcheck disable=SC2016,SC2034,SC2329
# Tests the time limits and disk-image checks in build-app.sh and release.sh: the helpers are read out of
# the scripts themselves and run against stand-ins (sleep, a small scratch disk image), so nothing is built,
# signed or published. Runs in about half a minute, on a Mac (it uses hdiutil).
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

FAILED=0
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; FAILED=1; }
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }

T="$(mktemp -d)"   # under /var/folders, which hdiutil lists unresolved
# shellcheck disable=SC2154  # d is the trap's own loop variable
trap 'for d in $(hdiutil info | awk "/^image-(path|alias).*$(basename "$T")/{h=1} h&&/^\/dev\/disk[0-9]+[ \t]/{print \$1;h=0}"); do hdiutil detach -force -quiet "$d"; done 2>/dev/null; rm -rf "$T"' EXIT

eval "$(sed -n '/^limit() {/,/^}/p' scripts/build-app.sh)"
eval "$(sed -n '/^detach_image() {/,/^}/p' scripts/build-app.sh)"
# The watchdog counts minutes; here it counts seconds, so a timeout takes 2 s instead of 2 minutes.
eval "$(sed -n '/^watched() {/,/^}/p' scripts/release.sh | sed 's/\$((minutes \* 60))/$minutes/')"
attached_count() { hdiutil info | grep -c "$1" || true; }

echo "limit"
start=$SECONDS; status=0
limit 2 sleep 30 2>"$T/err" || status=$?
check "stops a stuck command after its limit" '[ "$status" -eq 142 ] && [ $((SECONDS - start)) -lt 5 ]'
check "says what timed out" 'grep -q "Timed out: sleep 30" "$T/err"'
status=0; limit 5 false || status=$?
check "passes a failure through" '[ "$status" -eq 1 ]'
check "passes success through" 'limit 5 true'

echo "detach_image"
hdiutil create -quiet -size 2m -fs APFS -volname held "$T/held.dmg"
hdiutil attach -quiet -nomount "$T/held.dmg"
check "finds the image attached from a /var/folders path" '[ "$(attached_count "$T/held.dmg")" -gt 0 ]'
check "detaches it" 'detach_image "$T/held.dmg" 2>/dev/null && [ "$(attached_count "$T/held.dmg")" -eq 0 ]'
check "does nothing when nothing is attached" 'detach_image "$T/held.dmg"'
hdiutil attach -quiet -nomount "$(cd "$T" && pwd -P)/held.dmg"
check "detaches it when attached by its resolved path" \
  'detach_image "$T/held.dmg" 2>/dev/null && [ "$(attached_count "held.dmg")" -eq 0 ]'
hdiutil attach -quiet -nomount "$T/held.dmg"
(limit() { [ "$3" = detach ] && return 1; perl -e 'alarm shift; exec @ARGV' "$@"; }
 detach_image "$T/held.dmg" 2>"$T/err") && stuck=0 || stuck=$?
check "fails and names the disk when it won't detach" '[ "$stuck" -ne 0 ] && grep -q "still attached (/dev/disk" "$T/err"'
hdiutil detach -force -quiet "$(hdiutil info | awk -v p="$T/held.dmg" '$0 ~ p {h=1} h&&/^\/dev\/disk[0-9]+[ \t]/{print $1;exit}')"

echo "build-app.sh cleanup"
WORK="$(cd "$(mktemp -d "$T/work.XXXX")" && pwd -P)"; MOUNT="$WORK/mount"; WRITABLE="$WORK/writable.dmg"
mkdir "$MOUNT"
eval "$(sed -n '/^  cleanup() {/,/^  }/p' scripts/build-app.sh)"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$MOUNT" "$T/held.dmg"
(limit() { return 1; }; cleanup 2>"$T/err")
check "leaves the folder alone while a disk is still mounted in it" \
  '[ -d "$WORK" ] && mount | grep -qF " on $MOUNT (" && grep -q "still mounted" "$T/err"'
cleanup
check "detaches and removes the folder otherwise" '[ ! -e "$WORK" ] && [ "$(attached_count "$T/held.dmg")" -eq 0 ]'

echo "watched"
start=$SECONDS; status=0
watched 2 bash -c "sleep 300 & echo \$! > $T/grandchild; wait; touch $T/carried-on" 2>"$T/err" || status=$?
sleep 1
check "stops a stuck command after its limit" '[ "$status" -eq 143 ] && [ $((SECONDS - start)) -lt 6 ]'
check "says what timed out" 'grep -q "Timed out: bash" "$T/err"'
check "stops what the command started" '! kill -0 "$(cat "$T/grandchild")" 2>/dev/null'
check "stops the command's own shell before it carries on" '[ ! -e "$T/carried-on" ]'
status=0; watched 30 bash -c 'exit 3' || status=$?
check "passes the command's status through" '[ "$status" -eq 3 ]'
check "leaves no watchdog behind" '! pgrep -fx "sleep 30" >/dev/null'
for signal in INT TERM; do
  # Started with job control, as a release run from a terminal is: a background job of a shell without it
  # ignores Ctrl-C, and its trap could never run.
  set -m; bash -c "$(declare -f watched); watched 30 sleep 40" & runner=$!; set +m
  sleep 1; kill -"$signal" "$runner"; status=0; wait "$runner" || status=$?; sleep 1
  expected=130; [ "$signal" = TERM ] && expected=143
  check "$signal exits $expected" '[ "$status" -eq "$expected" ]'
  check "$signal stops the command and the watchdog" '! pgrep -fx "sleep 40" >/dev/null && ! pgrep -fx "sleep 30" >/dev/null'
done

exit "$FAILED"
