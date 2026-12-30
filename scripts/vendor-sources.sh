#!/usr/bin/env bash
# Populate vendor/ with the pinned tuna-desktop checkout this repo builds.
# Idempotent: reuses an existing checkout at the right commit, clones or
# copies otherwise. Never fetches from the network when a local checkout
# at ../tuna-desktop already matches TUNA_COMMIT.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMMIT="$(tr -d '[:space:]' < "$REPO_ROOT/TUNA_COMMIT")"
VENDOR="$REPO_ROOT/vendor"
LOCAL_SRC="${TUNA_LOCAL_SRC:-$REPO_ROOT/../tuna-desktop}"

mkdir -p "$VENDOR"

have_commit() { [ "$(git -C "$1" rev-parse HEAD 2>/dev/null || echo none)" = "$COMMIT" ]; }

if [ -d "$VENDOR/tuna-desktop/.git" ] && have_commit "$VENDOR/tuna-desktop"; then
  echo "vendor/tuna-desktop already at $COMMIT"
elif [ -d "$LOCAL_SRC/.git" ] && have_commit "$LOCAL_SRC"; then
  echo "copying local checkout $LOCAL_SRC -> vendor/tuna-desktop"
  rm -rf "$VENDOR/tuna-desktop"
  cp -a "$LOCAL_SRC" "$VENDOR/tuna-desktop"
  rm -rf "$VENDOR/tuna-desktop/target"
else
  TUNA_GIT_URL="${TUNA_GIT_URL:-https://github.com/tuna-os/tuna-desktop.git}"
  echo "cloning $TUNA_GIT_URL @ $COMMIT -> vendor/tuna-desktop"
  rm -rf "$VENDOR/tuna-desktop"
  git clone -q "$TUNA_GIT_URL" "$VENDOR/tuna-desktop"
  git -C "$VENDOR/tuna-desktop" checkout -qf "$COMMIT"
fi

# runa/ lives inside the tuna-desktop tree (workspace-excluded).
if [ ! -e "$VENDOR/runa" ]; then
  ln -s tuna-desktop/runa "$VENDOR/runa"
  echo "linked vendor/runa -> tuna-desktop/runa"
fi

# rune-adwaita is a separate repo; the container build clones it at build
# time (build-payload.sh), so nothing to vendor here beyond a directory
# placeholder assemble-stage.sh reads NOTICE.md from when present.
mkdir -p "$VENDOR/rune-adwaita"
[ -f "$VENDOR/rune-adwaita/NOTICE.md" ] || \
  echo "rune-adwaita NOTICE.md will be populated by the container build (vendor/rune-adwaita)."

echo "vendored tuna-desktop @ $COMMIT"
