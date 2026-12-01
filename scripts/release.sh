#!/bin/bash
# Cuts a release from the release branch with semantic-release, on this Mac (no GitHub Actions). main reaches
# release through a pull request; check out release and pull before running this. The commits since the last
# tag decide the version (fix: patch, feat: minor, a breaking change: major); with nothing to release it stops
# there. Otherwise it builds and notarises the DMG at that version (build-app.sh --release), pushes the tag
# vX.Y.Z and publishes a GitHub release with ProcessCode.dmg attached. Pass --dry-run to see the next version
# and its notes without building or publishing anything.
set -euo pipefail
cd "$(dirname "$0")/.."

case "${1:-}" in
  "" | --dry-run) ;;
  *) echo "usage: $0 [--dry-run]" >&2; exit 2 ;;
esac

# Only on this Mac: the signing identity, notary profile and Sparkle key live in its keychain, and releases
# never run in GitHub Actions or any other CI.
if [ -n "${CI:-}${GITHUB_ACTIONS:-}" ]; then
  echo "Releases are cut on the Mac that holds the signing keys, not in CI." >&2; exit 1
fi

# The tag has to name a commit that is on GitHub and holds exactly what was built.
if [ "$(git rev-parse --abbrev-ref HEAD)" != "release" ]; then
  echo "Releases are cut from release; this is $(git rev-parse --abbrev-ref HEAD)." >&2; exit 1
fi
if [ -n "$(git status --porcelain)" ]; then
  echo "Commit or stash your changes first; a release is built from a clean tree." >&2; exit 1
fi
git fetch --quiet --tags origin release
if [ "$(git rev-parse HEAD)" != "$(git rev-parse origin/release)" ]; then
  echo "release and origin/release differ. Push or pull first." >&2; exit 1
fi

GH_TOKEN="${GH_TOKEN:-$(gh auth token)}"
export GH_TOKEN

# The tests and the release run under a watchdog that stops them and everything they started. The slow
# steps in build-app.sh have shorter limits of their own; this is the backstop for anything else.
source scripts/timeout.sh

[ -n "${1:-}" ] || watched 900 swift test

# Pinned, and fetched by npx so the repo needs no package.json. A release takes about 5 minutes, and a slow
# but working one about 30 (a cold build, and Apple taking the full 20 minutes to answer); the hour leaves
# room for that, so the backstop never cuts off a release that's still publishing.
watched 3600 npx --yes \
  -p semantic-release@25 -p @semantic-release/exec@7 -p @semantic-release/github@12 \
  semantic-release --no-ci "$@"
