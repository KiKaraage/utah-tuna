#!/usr/bin/env bash
# Runs INSIDE the builder container (see _container/Containerfile).
# Builds tuna-desktop + runa from the vendored sources in /vendor and
# extracts the three %{buildroot} trees into /out for assemble-stage.sh.
set -euo pipefail

COMMIT="${TUNA_COMMIT:?}"
RUNE_REV="${RUNE_REV:?}"
ADW_REV="${ADW_REV:?}"
SRC=/vendor/tuna-desktop
RUNA=/vendor/runa
OUT="${OUT:-/out}"
CACHE="${CARGO_HOME:-/cache/cargo}"

export PATH="/root/.cargo/bin:$PATH"
export CARGO_HOME="$CACHE"
export RUSTUP_HOME="${RUSTUP_HOME:-/root/.rustup}"
export CFLAGS="${CFLAGS:-} -ffat-lto-objects"
SEMVER_LINE="$(grep -m1 '^%global semver' "$SRC/packaging/copr/tuna-desktop.spec" 2>/dev/null || true)"
SEMVER=""
case "$SEMVER_LINE" in
  *'!'*)
    # The spec keeps an RPM macro conditional:
    #   %global semver %{?tuna_semver}%{!?tuna_semver:1.0.0-beta.3}
    # Resolve the fallback literal instead of passing the macro through.
    SEMVER="$(printf '%s' "$SEMVER_LINE" | sed -E 's/.*:([^}:]+)\}.*/\1/')"
    ;;
  *)
    SEMVER="$(printf '%s' "$SEMVER_LINE" | awk '{print $NF}')"
    ;;
esac
export TUNA_VERSION="v${SEMVER:-1.0.0-beta.4}"

mkdir -p "$OUT" "$CARGO_HOME"
cd "$SRC"

echo "=== tuna-desktop @ $COMMIT ==="
git -C "$SRC" rev-parse HEAD >/dev/null 2>&1 || true
cargo fetch --locked
cargo build --frozen --release \
  -p tuna-compositor -p tuna-wallpaper-svg -p tuna-shell-host -p tuna-shell-gtk \
  -p tuna-x11-frames -p tuna-greeter -p tuna-extension-ports -p tuna-extensions-app \
  -p tuna-identityd \
  -p tuna-mcp -p tuna-dictation -p tuna-crash-agent -p tuna-portal-accounts \
  -p tuna-clouddrive -p tuna-assisted -p tuna-assist-app -p tuna-transfer-app \
  -p tuna-login-passkeys -p tuna-speaker-dsp -p tuna-mic-dsp -p tuna-read-aloud

echo "=== runa @ $RUNE_REV (rune-adwaita $ADW_REV) ==="
mkdir -p "$RUNA/.deps"
[ -d "$RUNA/.deps/rune" ] || git clone -q https://github.com/anomalyco/rune "$RUNA/.deps/rune"
[ -d "$RUNA/.deps/rune-adwaita" ] || git clone -q https://github.com/hanthor/rune-adwaita "$RUNA/.deps/rune-adwaita"
# Mirror runa/setup: rune-adwaita's patches first (including the optional
# wayland-surface-facts patch), then Tuna's patches/rune-*.patch, and
# Tuna's patches/adwaita-*.patch onto rune-adwaita.
git -C "$RUNA/.deps/rune" fetch -q --depth 1 origin "$RUNE_REV" 2>/dev/null || true
git -C "$RUNA/.deps/rune" checkout -qf "$RUNE_REV"
git -C "$RUNA/.deps/rune" reset -q --hard "$RUNE_REV"
git -C "$RUNA/.deps/rune" clean -qfd
git -C "$RUNA/.deps/rune-adwaita" fetch -q --depth 1 origin "$ADW_REV" 2>/dev/null || true
git -C "$RUNA/.deps/rune-adwaita" checkout -qf "$ADW_REV"
git -C "$RUNA/.deps/rune-adwaita" reset -q --hard "$ADW_REV"
git -C "$RUNA/.deps/rune-adwaita" clean -qfd
grep -q "anomalyco/rune\", rev = \"$RUNE_REV\"" "$RUNA/.deps/rune-adwaita/Cargo.toml" \
  || { echo "ERROR: rune-adwaita $ADW_REV pins a different Rune than $RUNE_REV" >&2; exit 1; }
for patch in "$RUNA"/.deps/rune-adwaita/patches/rune-*.patch \
             "$RUNA"/.deps/rune-adwaita/patches/optional/rune-wayland-surface-facts.patch \
             "$RUNA"/patches/rune-*.patch; do
  [ -e "$patch" ] || continue
  git -C "$RUNA/.deps/rune" apply "$patch"
done
for patch in "$RUNA"/patches/adwaita-*.patch; do
  [ -e "$patch" ] || continue
  git -C "$RUNA/.deps/rune-adwaita" apply "$patch"
done
cd "$RUNA"
cargo fetch --locked
cargo build --frozen --release

echo "=== assembling %{buildroot} trees into $OUT ==="
cd "$SRC"
# Resolve the target dir cargo actually used (workspace root may differ
# from $SRC via symlinks); fall back to $SRC/target.
TARGET_DIR="$(cargo metadata --format-version 1 --no-deps 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["target_directory"])' || echo "$SRC/target")"
REL_DIR="$TARGET_DIR/release"
echo "cargo target dir: $TARGET_DIR (pwd=$PWD)"
find "$REL_DIR" -maxdepth 1 -type f -perm /u+x -printf '%f\n' 2>/dev/null | sort | head -50 || true
BR_TUNA="$OUT/tuna-desktop"
BR_SEAT="$OUT/libseat"
BR_LAYER="$OUT/gtk4-layer-shell"

install_rpm_tree() {
  local br="$1" bindir="$2" libdir="$3" datadir="$4" libexecdir="$5" sysconfdir="$6"
  mkdir -p "$br$bindir" "$br$libdir" "$br$datadir" "$br$libexecdir" "$br$sysconfdir"
}

# --- tuna-desktop payload (mirrors packaging/copr/tuna-desktop.spec %install,
#     minus the %{_sysconfdir}/pam.d files which assemble-stage.sh sources
#     from share/pam.d directly; both are staged for parity) ---
mkdir -p "$BR_TUNA/usr/bin" "$BR_TUNA/usr/libexec/tuna-extensions" \
  "$BR_TUNA/usr/share/glib-2.0/schemas" "$BR_TUNA/usr/share/tuna/extensions/schemas" \
  "$BR_TUNA/usr/share/tuna/extensions/icons" "$BR_TUNA/usr/share/tuna/extensions/screenshots" \
  "$BR_TUNA/usr/share/wayland-sessions" "$BR_TUNA/usr/share/systemd/user" \
  "$BR_TUNA/usr/share/dbus-1/services" "$BR_TUNA/usr/share/applications" \
  "$BR_TUNA/usr/share/gnome-shell/search-providers" \
  "$BR_TUNA/usr/share/xdg-desktop-portal/portals" "$BR_TUNA/usr/share/xdg-desktop-portal" \
  "$BR_TUNA/usr/share/gnome-control-center/keybindings" \
  "$BR_TUNA/usr/share/nautilus-python/extensions" "$BR_TUNA/usr/share/tuna-desktop/greeter" \
  "$BR_TUNA/usr/share/tuna-desktop/initial-setup" "$BR_TUNA/usr/share/tuna-desktop/icons" \
  "$BR_TUNA/usr/share/mime/packages" "$BR_TUNA/usr/share/ibus/component" \
  "$BR_TUNA/usr/share/licenses/tuna-desktop" "$BR_TUNA/etc/pam.d"

for bin in tuna-compositor tuna-session tuna-shell-gtk tuna-ibus-bridge tuna-wallpaper-svg tuna-x11-frames tuna-greeter tuna-extensions tuna-identityd tuna-mcp tuna-crash-agent tuna-portal-accounts tuna-clouddrive tuna-assisted tuna-assist-app tuna-transfer-app tuna-read-aloud; do
  if [ -x "$REL_DIR/$bin" ]; then
    install -Dm0755 "$REL_DIR/$bin" "$BR_TUNA/usr/bin/$bin"
  else
    echo "ERROR: missing built binary $REL_DIR/$bin" >&2
    exit 1
  fi
done
# runa binaries built above land in runa/target/release
install -Dm0755 "$RUNA/target/release/runa-tuna" "$BR_TUNA/usr/bin/runa-tuna"
install -Dm0755 "$RUNA/target/release/tuna-settings" "$BR_TUNA/usr/bin/tuna-settings"

for port in "$REL_DIR"/tuna-ext-*; do
  if [ -x "$port" ] && [ -f "$port" ]; then
    install -Dm0755 "$port" "$BR_TUNA/usr/libexec/tuna-extensions/${port##*/}"
  fi
done
for f in share/tuna/extensions/*.toml share/tuna/extensions/schemas/*.gschema.xml; do
  [ -e "$f" ] || continue
  install -Dm0644 "$f" "$BR_TUNA/usr/share/tuna/extensions/${f#share/tuna/extensions/}"
done
[ -d "$BR_TUNA/usr/share/tuna/extensions/schemas" ] && \
  glib-compile-schemas --strict "$BR_TUNA/usr/share/tuna/extensions/schemas"
for d in icons screenshots; do
  [ -d "share/tuna/extensions/$d" ] && cp -a "share/tuna/extensions/$d/." "$BR_TUNA/usr/share/tuna/extensions/$d/"
done

install -Dm0644 share/wayland-sessions/tuna.desktop "$BR_TUNA/usr/share/wayland-sessions/tuna.desktop"
install -Dm0644 share/systemd/user/tuna-session.target "$BR_TUNA/usr/lib/systemd/user/tuna-session.target"
for u in tuna-greeter.service tuna-identityd.service tuna-assisted.service tuna-clouddrive.service tuna-crash-agent.service tuna-portal-accounts.service tuna-read-aloud.service tuna-initial-setup.service; do
  [ -f "share/systemd/user/$u" ] && install -Dm0644 "share/systemd/user/$u" "$BR_TUNA/usr/lib/systemd/user/$u"
done
for svc in org.tunaos.Identity1.service org.tunaos.Assist1.service org.tuna.ReadAloud.service org.tuna.Extensions.service org.tunaos.portal.Accounts.service org.kde.StatusNotifierWatcher.service; do
  [ -f "share/dbus-1/services/$svc" ] && install -Dm0644 "share/dbus-1/services/$svc" "$BR_TUNA/usr/share/dbus-1/services/$svc"
done
for app in org.tuna.Extensions.desktop org.tuna.CloudDrive.desktop org.tuna.CloudDrive.Open.desktop org.tunaos.AssistApp.desktop org.tunaos.TransferApp.desktop org.tunaos.Settings.desktop; do
  [ -f "share/applications/$app" ] && install -Dm0644 "share/applications/$app" "$BR_TUNA/usr/share/applications/$app"
done
if [ -f share/icons/hicolor/scalable/apps/org.tunaos.TransferApp.svg ]; then
  install -Dm0644 share/icons/hicolor/scalable/apps/org.tunaos.TransferApp.svg \
    "$BR_TUNA/usr/share/icons/hicolor/scalable/apps/org.tunaos.TransferApp.svg"
fi
# Tuna Settings' desktop entry lives in rune-adwaita, not the tuna-desktop
# tree. Without it Runa has no Settings entry in the app grid and its
# quick-settings Settings button falls back to (hidden) GNOME Settings.
runa_settings_desktop="$RUNA/.deps/rune-adwaita/apps/tuna-settings/data/org.tunaos.Settings.desktop"
if [ -f "$runa_settings_desktop" ]; then
  install -Dm0644 "$runa_settings_desktop" "$BR_TUNA/usr/share/applications/org.tunaos.Settings.desktop"
else
  echo "ERROR: missing Tuna Settings desktop entry at $runa_settings_desktop" >&2
  exit 1
fi
if [ -f share/icons/hicolor/scalable/apps/org.tuna.Extensions.svg ]; then
  install -Dm0644 share/icons/hicolor/scalable/apps/org.tuna.Extensions.svg \
    "$BR_TUNA/usr/share/icons/hicolor/scalable/apps/org.tuna.Extensions.svg"
fi
for sp in org.tuna.Extensions.search-provider.ini org.tuna.CloudDrive.search-provider.ini; do
  [ -f "share/gnome-shell/search-providers/$sp" ] && install -Dm0644 "share/gnome-shell/search-providers/$sp" "$BR_TUNA/usr/share/gnome-shell/search-providers/$sp"
done
install -Dm0644 share/xdg-desktop-portal/portals/tuna.portal "$BR_TUNA/usr/share/xdg-desktop-portal/portals/tuna.portal"
install -Dm0644 packaging/marlin/tuna-portals.conf "$BR_TUNA/usr/share/xdg-desktop-portal/tuna-portals.conf"
install -Dm0644 share/mime/packages/org.tuna.CloudDrive.xml "$BR_TUNA/usr/share/mime/packages/org.tuna.CloudDrive.xml"
for schema in share/glib-2.0/schemas/org.tuna.*.gschema.xml; do
  [ -e "$schema" ] || continue
  install -Dm0644 "$schema" "$BR_TUNA/usr/share/glib-2.0/schemas/$(basename "$schema")"
done
# tuna-tailscale.py moved to Ohio in e51b49b3a; only clouddrive remains.
install -Dm0644 share/nautilus-python/extensions/tuna-clouddrive.py "$BR_TUNA/usr/share/nautilus-python/extensions/tuna-clouddrive.py"
install -Dm0644 share/greeter/gnome-login.session.conf "$BR_TUNA/usr/share/tuna-desktop/greeter/gnome-login.session.conf"
install -Dm0644 share/initial-setup/gnome-initial-setup.conf "$BR_TUNA/usr/share/tuna-desktop/initial-setup/gnome-initial-setup.conf"
install -Dm0644 share/gnome-control-center/keybindings/50-tuna-shell.xml "$BR_TUNA/usr/share/gnome-control-center/keybindings/50-tuna-shell.xml"
install -Dm0644 share/ibus/component/tuna-dictation.xml "$BR_TUNA/usr/share/ibus/component/tuna-dictation.xml"
if [ -x "$REL_DIR/tuna-dictation-engine" ]; then
  install -Dm0755 "$REL_DIR/tuna-dictation-engine" "$BR_TUNA/usr/libexec/tuna-dictation-engine"
fi
# Audio DSP LADSPA plugins (PipeWire filter-chain) + login-passkeys helper,
# mirroring spec %install.
mkdir -p "$BR_TUNA/usr/libexec/tuna-audio"
for so in libtuna_speaker_dsp.so libtuna_mic_dsp.so; do
  if [ -f "$REL_DIR/$so" ]; then
    install -Dm0755 "$REL_DIR/$so" "$BR_TUNA/usr/libexec/tuna-audio/$so"
  fi
done
if [ -x "$REL_DIR/tuna-login-passkeys" ]; then
  install -Dm0755 "$REL_DIR/tuna-login-passkeys" "$BR_TUNA/usr/libexec/tuna-login-passkeys"
fi
mkdir -p "$BR_TUNA/usr/share/polkit-1/actions" "$BR_TUNA/usr/lib/pam.d" "$BR_TUNA/etc/shadow-maint/userdel-post.d"
[ -f share/polkit-1/actions/org.tuna.LoginPasskeys.policy ] && \
  install -Dm0644 share/polkit-1/actions/org.tuna.LoginPasskeys.policy \
    "$BR_TUNA/usr/share/polkit-1/actions/org.tuna.LoginPasskeys.policy"
[ -f share/pam.d/gdm-passkey ] && \
  install -Dm0644 share/pam.d/gdm-passkey "$BR_TUNA/usr/lib/pam.d/gdm-passkey"
[ -f share/shadow-maint/userdel-post.d/50-tuna-login-passkeys ] && \
  install -Dm0755 share/shadow-maint/userdel-post.d/50-tuna-login-passkeys \
    "$BR_TUNA/etc/shadow-maint/userdel-post.d/50-tuna-login-passkeys"
install -Dm0755 packaging/marlin/tuna-geoclue-agent-policy "$BR_TUNA/usr/libexec/tuna-geoclue-agent-policy"
[ -d share/tuna-desktop/icons ] && cp -a share/tuna-desktop/icons/. "$BR_TUNA/usr/share/tuna-desktop/icons/"
for pam in share/pam.d/tuna-lock share/pam.d/tuna-lock-fingerprint share/pam.d/tuna-lock-smartcard; do
  [ -f "$pam" ] && install -Dm0644 "$pam" "$BR_TUNA/usr/lib/pam.d/$(basename "$pam")"
done

# --- libseat + gtk4-layer-shell runtime libs (absent on stock Utah) ---
# Copy from whichever libdir the distro uses and FAIL if nothing was
# copied: a silent empty copy here surfaces much later as unresolved
# DT_NEEDED entries in the ABI check.
copy_runtime_lib() {
  local pattern="$1" dest="$2" copied=""
  mkdir -p "$dest"
  for dir in /usr/lib64 /usr/lib; do
    for f in "$dir"/$pattern; do
      [ -e "$f" ] || [ -L "$f" ] || continue
      # -L dereferences: the soname (e.g. libgtk4-layer-shell.so.0) is a
      # symlink to libgtk4-layer-shell.so.1.3.0, which the glob does NOT
      # match; copying the symlink alone would leave it dangling.
      cp -aL "$f" "$dest/"
      copied=1
    done
  done
  [ -n "$copied" ] || { echo "ERROR: no file matching $pattern in /usr/lib64 or /usr/lib" >&2; exit 1; }
}
copy_runtime_lib 'libseat.so.1*' "$BR_SEAT/usr/lib64"
cp -a /usr/lib64/pkgconfig/libseat.pc "$BR_SEAT/usr/lib/pkgconfig/" 2>/dev/null || true
copy_runtime_lib 'libgtk4-layer-shell.so.0*' "$BR_LAYER/usr/lib64"

echo "Payload trees ready under $OUT"
