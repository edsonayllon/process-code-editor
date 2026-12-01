# shellcheck shell=bash
# Time limits for the scripts in this folder, so a step that hangs fails in minutes instead of waiting
# forever (macOS has no timeout(1)). Source it after cd'ing to the repository:
#
#   source scripts/timeout.sh
#   limit 300 xcrun notarytool submit …     # one program, stopped after 300 s
#   watched 3600 npx … semantic-release …    # a program and everything it starts, stopped after an hour
#
# Both take seconds and say on stderr what they stopped. scripts/test-release-scripts.sh tests them.

# "5 minutes" for 300, "40 s" for 40.
_duration() { if [ $(($1 % 60)) -eq 0 ]; then echo "$(($1 / 60)) minutes"; else echo "$1 s"; fi; }

# Runs one program and stops it if it is still going after $1 seconds; returns 142 then, else its status.
# The alarm survives exec, so it ends the program itself, but not what that program has started: for a
# program that runs others (npx, a build script), use watched.
limit() {
  local seconds="$1" status=0
  shift
  perl -e 'alarm shift; exec @ARGV or die "$ARGV[0]: $!\n"' "$seconds" "$@" || status=$?
  if [ "$status" -eq 142 ]; then
    echo "Timed out: $* was still running after $(_duration "$seconds"), so it was stopped." >&2
  fi
  return "$status"
}

# Runs a command in a process group of its own, and if it is still going after $1 seconds, stops the whole
# group at once: the command and everything it started. Returns 143 then, else its status. Ctrl-C or a TERM
# stops the group and the watchdog the same way, and exits 130 or 143. The command's stdin is /dev/null. The
# watchdog's sleep writes nowhere, so it can't hold a pipe open after the command ends.
watched() {
  local seconds="$1" run watchdog status=0
  shift
  set -m
  "$@" < /dev/null &
  run=$!
  ( sleep "$seconds" >/dev/null 2>&1
    echo "Timed out: $1 was still running after $(_duration "$seconds"), so it was stopped." >&2
    kill -TERM -- "-$run" 2>/dev/null ) &
  watchdog=$!
  set +m
  trap 'kill -TERM -- "-$run" "-$watchdog" 2>/dev/null; exit 130' INT
  trap 'kill -TERM -- "-$run" "-$watchdog" 2>/dev/null; exit 143' TERM
  wait "$run" || status=$?
  kill -TERM -- "-$watchdog" 2>/dev/null || true
  wait "$watchdog" 2>/dev/null || true
  trap - INT TERM
  return "$status"
}
