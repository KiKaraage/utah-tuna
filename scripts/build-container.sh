#!/usr/bin/env bash
# Build the tuna-desktop (+ runa) RPM payload inside a container rooted on
# Utah's own repos: Fedora 44 + public-hummingbird + utah-packages, the same
# root tunaos-packages' Hummingbird build chain uses. Extracts the
# rpmbuild %{buildroot} trees (tuna-desktop, libseat, gtk4-layer-shell)
# into $OUT_RPMROOT for scripts/assemble-stage.sh.
#
# Why not reuse tunaos-packages' published Hummingbird RPM
# (https://repo.tunaos.org/hummingbird/20251124-x86_64)? That RPM ships
# only the GTK shell (8 binaries, no Runa, no extension ports, no
# identityd), and this machine cannot resolve repo.tunaos.org. Building
# from the pinned sources below keeps full parity with dakota-tuna
# (Runa default, GTK fallback, tuna-settings, extension ports) and is
# what CI will run.
#
# Env knobs (all optional):
#   TUNA_COMMIT_REF   tuna-desktop commit to build (default: repo TUNA_COMMIT)
#   RUNA_REV / ADW_REV  rune / rune-adwaita revs (parsed from runa/Cargo.toml by default)
#   CONTAINER_ENGINE  podman (default) or docker
#   BUILD_IMAGE       base image tag (default: utah-tuna-builder:testing)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENGINE="${CONTAINER_ENGINE:-podman}"
COMMIT="${TUNA_COMMIT_REF:-$(tr -d '[:space:]' < "$REPO_ROOT/TUNA_COMMIT")}"
OUT_RPMROOT="${OUT_RPMROOT:-$REPO_ROOT/build/rpmroot}"
BUILD_IMAGE="${BUILD_IMAGE:-utah-tuna-builder:testing}"
CACHE_VOL="utah-tuna-cache"

SRC_DIR="$REPO_ROOT/vendor/tuna-desktop"
RUNA_DIR="$REPO_ROOT/vendor/runa"

die() { echo "ERROR: $*" >&2; exit 1; }
[ -d "$SRC_DIR" ] || die "missing $SRC_DIR (run scripts/vendor-sources.sh)"
[ -f "$RUNA_DIR/Cargo.toml" ] || die "missing $RUNA_DIR/Cargo.toml (run scripts/vendor-sources.sh)"
command -v "$ENGINE" >/dev/null 2>&1 || die "container engine '$ENGINE' not found"
[ "$(df --output=avail "$REPO_ROOT" | tail -1)" -gt 2097152 ] || \
  die "need >2 GiB free for the container build (see: df -h $REPO_ROOT/vendor)"

# Parse Runa pins exactly like runa/setup does, so the vendored .deps
# checkout matches what Cargo.lock expects.
pin() { sed -n "s|^$1 = .*rev = \"\([0-9a-f]\{40\}\)\".*|\1|p" "$RUNA_DIR/Cargo.toml"; }
RUNE_REV="${RUNE_REV:-$(pin rune)}"
ADW_REV="${ADW_REV:-$(pin adw)}"
if [ -z "$RUNE_REV" ] || [ -z "$ADW_REV" ]; then
  die "cannot parse rune/adw revs from runa/Cargo.toml"
fi

bash "$REPO_ROOT/scripts/vendor-sources.sh" >/dev/null

# Build the builder image (repos + toolchain; cached by podman layer cache).
"$ENGINE" build -t "$BUILD_IMAGE" -f "$REPO_ROOT/_container/Containerfile" "$REPO_ROOT/_container"

rm -rf "$OUT_RPMROOT"
mkdir -p "$OUT_RPMROOT"

# gsqlite of the cargo registry + rustup caches across runs lives in a
# named volume so rebuilds after a pin bump only fetch the delta.
"$ENGINE" volume create "$CACHE_VOL" >/dev/null 2>&1 || true

"$ENGINE" run --rm \
  -v "$REPO_ROOT/vendor:/vendor" \
  -v "$REPO_ROOT/_container:/container:ro" \
  -v "$OUT_RPMROOT:/out" \
  -v "$CACHE_VOL:/cache" \
  -e TUNA_COMMIT="$COMMIT" \
  -e RUNE_REV="$RUNE_REV" \
  -e ADW_REV="$ADW_REV" \
  "$BUILD_IMAGE" \
  bash /container/build-payload.sh

echo "Payload buildroot trees at $OUT_RPMROOT (tuna-desktop, libseat, gtk4-layer-shell)"
echo "Next: BUILDROOT=$OUT_RPMROOT ./scripts/assemble-stage.sh"
