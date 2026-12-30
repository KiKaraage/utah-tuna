#!/usr/bin/env bash
# Verify a built tuna-desktop .raw DDI: GPT layout, forbidden/required
# paths, extension-release contents, and (when a cert is given) the
# dm-verity CMS signature + roothash. Adapted from dakota-tuna.
set -euo pipefail

RAW_IMAGE="${1:?Usage: verify-sysext.sh <x.raw> [verity.crt]}"
VERITY_CERT="${2:-}"

[ -f "$RAW_IMAGE" ] || { echo "Image not found: $RAW_IMAGE" >&2; exit 1; }

echo "Validating DDI: $RAW_IMAGE"
systemd-dissect --validate "$RAW_IMAGE"

GPT_JSON="$(sfdisk -J "$RAW_IMAGE")"
grep -qE '"name":\s*"root-' <<< "$GPT_JSON" || { echo "ERROR: Expected root partition" >&2; exit 1; }
grep -qE '"name":\s*"root-.*-verity"' <<< "$GPT_JSON" || { echo "ERROR: Expected root-*-verity partition" >&2; exit 1; }
if [ -n "$VERITY_CERT" ]; then
  grep -qE '"name":\s*"root-.*-verity-sig"' <<< "$GPT_JSON" || { echo "ERROR: Expected sig partition" >&2; exit 1; }
  [ -f "$VERITY_CERT" ] || { echo "ERROR: Verity certificate not found: $VERITY_CERT" >&2; exit 1; }
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

read -r SECTOR_SIZE ROOT_START ROOT_SIZE < <(
  python3 -c '
import json, re, sys
data = json.load(sys.stdin)["partitiontable"]
ss = data["sectorsize"]
for p in data["partitions"]:
    if re.match(r"^root-(?!.*-verity)", p.get("name", "")):
        print(ss, p["start"], p["size"]); sys.exit(0)
sys.exit(1)
' <<< "$GPT_JSON"
)

dd if="$RAW_IMAGE" of="$TMP_DIR/root.erofs" bs="$SECTOR_SIZE" skip="$ROOT_START" count="$ROOT_SIZE" status=none
fsck.erofs --extract="$TMP_DIR/root" "$TMP_DIR/root.erofs" >/dev/null

LIST_OUT="$(cd "$TMP_DIR/root" && find . -mindepth 1 | sed 's|^\.||')"

# The EROFS image must carry SELinux labels for the paths it overlays
# (/usr/bin, /usr/lib64, /usr/lib, /usr/libexec, /usr/lib/systemd/user).
# Without them, merging the sysext into /usr produces unlabeled_t merged
# directories and breaks confined processes (sudo/PAM, polkit, passwd).
for ctx in bin_t lib_t usr_t systemd_unit_file_t; do
  if ! grep -aqF "object_r:${ctx}:s0" "$TMP_DIR/root.erofs"; then
    echo "ERROR: EROFS image is missing SELinux label type '${ctx}'" >&2
    exit 1
  fi
done

for forbidden in \
  '^/usr/sbin(/|$)' \
  '^/etc(/|$)' \
  '^/usr/lib/os-release$' \
  '^/usr/share/glib-2.0/schemas(/|$)' \
  '^/usr/share/wayland-sessions/gnome.*\.desktop$'
do
  if grep -qE "$forbidden" <<< "$LIST_OUT"; then
    echo "ERROR: Image contains forbidden path matching '$forbidden'" >&2
    exit 1
  fi
done

for required in \
  '^/usr/bin/tuna-compositor$' \
  '^/usr/bin/tuna-session$' \
  '^/usr/bin/tuna-shell-gtk$' \
  '^/usr/bin/runa-tuna$' \
  '^/usr/bin/tuna-settings$' \
  '^/usr/bin/tuna-version$' \
  '^/usr/share/applications/org\.tunaos\.Settings\.desktop$' \
  '^/usr/share/tuna-desktop/BUILD-INFO$' \
  '^/usr/libexec/tuna-sysext-session$' \
  '^/usr/libexec/tuna-extensions/tuna-ext-command-menu$' \
  '^/usr/share/tuna/extensions/org\.tuna\.extensions\.Tailscale\.toml$' \
  '^/usr/lib64/libseat\.so\.1' \
  '^/usr/share/wayland-sessions/tuna\.desktop$' \
  '^/usr/share/wayland-sessions/tuna-gtk\.desktop$' \
  '^/usr/lib/pam\.d/tuna-lock$' \
  '^/usr/lib/environment\.d/60-tuna-desktop\.conf$' \
  '^/usr/lib/systemd/user/tuna-session\.target$' \
  '^/usr/lib/systemd/user/localsearch-3\.service\.d/50-tuna-session-class\.conf$' \
  '^/usr/share/tuna-desktop/glib-2\.0/schemas/gschemas\.compiled$' \
  '^/usr/share/tuna-desktop/glib-2\.0/schemas/zz3-dakota-tuna-defaults\.gschema\.override$' \
  '^/usr/share/xdg-desktop-portal/portals/tuna\.portal$' \
  '^/usr/lib/extension-release\.d/extension-release\.tuna-desktop$'
do
  if ! grep -qE "$required" <<< "$LIST_OUT"; then
    echo "ERROR: Missing expected path matching '$required' in $RAW_IMAGE" >&2
    exit 1
  fi
done

BUILD_INFO="$TMP_DIR/root/usr/share/tuna-desktop/BUILD-INFO"
grep -qE '^SYSEXT_VERSION=.+' "$BUILD_INFO" || { echo "ERROR: BUILD-INFO missing SYSEXT_VERSION" >&2; exit 1; }
grep -qE '^TUNA_DESKTOP_COMMIT=[0-9a-f]{40}$' "$BUILD_INFO" || { echo "ERROR: BUILD-INFO missing full TUNA_DESKTOP_COMMIT" >&2; exit 1; }
grep -qE '^RUNE_REV=[0-9a-f]{40}$' "$BUILD_INFO" || { echo "ERROR: BUILD-INFO missing full RUNE_REV" >&2; exit 1; }
grep -qE '^RUNE_ADWAITA_REV=[0-9a-f]{40}$' "$BUILD_INFO" || { echo "ERROR: BUILD-INFO missing full RUNE_ADWAITA_REV" >&2; exit 1; }

EXT_REL="$TMP_DIR/root/usr/lib/extension-release.d/extension-release.tuna-desktop"
# ID=_any, no IMAGE_ID pin: see assemble-stage.sh header. IMAGE_VERSION
# must stay absent for the same reason (host IMAGE_VERSION is a testing
# CalVer that changes on every Utah rebase).
for key in \
  '^SYSEXT_SCOPE=system$' \
  '^EXTENSION_RELOAD_MANAGER=1$' \
  '^SYSEXT_ID=tuna-desktop$' \
  '^ID=_any$' \
  '^ARCHITECTURE='
do
  grep -qE "$key" "$EXT_REL" || { echo "ERROR: extension-release.tuna-desktop missing '$key'" >&2; exit 1; }
done
if grep -q '^IMAGE_ID=' "$EXT_REL"; then
  echo "ERROR: extension-release.tuna-desktop must not pin IMAGE_ID (host is IMAGE_ID=utah)" >&2
  exit 1
fi

if [ -n "$VERITY_CERT" ]; then
  read -r VERITY_START _ < <(
    python3 -c '
import json, re, sys
data = json.load(sys.stdin)["partitiontable"]
for p in data["partitions"]:
    if re.match(r"^root-.*-verity$", p.get("name", "")):
        print(p["start"], p["size"]); sys.exit(0)
sys.exit(1)
' <<< "$GPT_JSON"
  )
  read -r SIG_START SIG_SIZE < <(
    python3 -c '
import json, re, sys
data = json.load(sys.stdin)["partitiontable"]
for p in data["partitions"]:
    if re.match(r"^root-.*-verity-sig$", p.get("name", "")):
        print(p["start"], p["size"]); sys.exit(0)
sys.exit(1)
' <<< "$GPT_JSON"
  )
  dd if="$RAW_IMAGE" of="$TMP_DIR/sig.raw" bs="$SECTOR_SIZE" skip="$SIG_START" count="$SIG_SIZE" status=none
  python3 -c '
import base64, json, sys
raw = open(sys.argv[1], "rb").read().rstrip(b"\x00")
obj = json.loads(raw)
open(sys.argv[2], "wb").write(base64.b64decode(obj["signature"], validate=True))
open(sys.argv[3], "wb").write(obj["rootHash"].encode("ascii"))
' "$TMP_DIR/sig.raw" "$TMP_DIR/sig.der" "$TMP_DIR/roothash.txt"
  openssl cms -verify -binary -inform DER -in "$TMP_DIR/sig.der" \
    -nointern -certfile "$VERITY_CERT" -CAfile "$VERITY_CERT" \
    -no-CApath -no-CAstore -purpose any \
    -content "$TMP_DIR/roothash.txt" -out /dev/null 2>/dev/null \
    || { echo "ERROR: dm-verity CMS signature verification failed" >&2; exit 1; }
  if command -v veritysetup >/dev/null 2>&1; then
    HASH_OFFSET=$((VERITY_START * SECTOR_SIZE))
    ROOT_HASH="$(cat "$TMP_DIR/roothash.txt")"
    veritysetup verify --hash-offset="$HASH_OFFSET" "$TMP_DIR/root.erofs" "$RAW_IMAGE" "$ROOT_HASH"
  fi
fi

echo "All tuna-desktop sysext layout and verity checks passed."
