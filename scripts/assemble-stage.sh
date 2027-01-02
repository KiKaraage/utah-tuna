#!/usr/bin/env bash
# Assemble the tuna-desktop sysext payload tree ($STAGE_DIR/usr/...) from a
# container build tree ($BUILDROOT, the rpmbuild %{buildroot} of the
# tuna-desktop + libseat + gtk4-layer-shell RPMs built by build-container.sh)
# and the vendored runa/ tree. Runs on the host (no root, no network).
#
# Utah differences from dakota-tuna's BuildStream element
# (elements/sysext/tuna-desktop.bst), kept deliberate:
#  - libdir is /usr/lib64 (Fedora), not %{libdir} x86_64-linux-gnu.
#  - extension-release carries ID=_any and NO IMAGE_ID pin: this host is
#    IMAGE_ID=utah, so an IMAGE_ID=tuna-desktop pin (dakota-tuna's) makes
#    systemd-sysext silently skip the image. See README.md.
#  - xprop is not bundled: Utah already ships /usr/bin/xprop
#    (xprop-1.2.8-1.hum1.bfin), so the Xwayland-session at-spi hook works.
#    dakota-tuna bundles it because stock Dakota lacks it.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILDROOT="${BUILDROOT:?BUILDROOT (rpmbuild buildroot dir) is required}"
# build-container.sh emits three sibling trees under the rpmroot
# (tuna-desktop/, libseat/, gtk4-layer-shell/); merge them into one
# flat buildroot so the /usr/... lookups below work. A flat buildroot
# (with usr/bin at its top) is also accepted unchanged.
if [ ! -e "$BUILDROOT/usr/bin/tuna-compositor" ] && [ -e "$BUILDROOT/tuna-desktop/usr/bin/tuna-compositor" ]; then
  MERGED_ROOT="$(mktemp -d)"
  trap 'rm -rf "$MERGED_ROOT"' EXIT
  for tree in tuna-desktop libseat gtk4-layer-shell; do
    if [ -d "$BUILDROOT/$tree" ]; then
      cp -a "$BUILDROOT/$tree/." "$MERGED_ROOT/"
    fi
  done
  BUILDROOT="$MERGED_ROOT"
fi
RUNA_SRC="${RUNA_SRC:-$REPO_ROOT/vendor/runa}"
ADW_SRC="${ADW_SRC:-$REPO_ROOT/vendor/rune-adwaita}"
VERSION="${TUNA_SYSEXT_VERSION:-$(tr -d '[:space:]' < "$REPO_ROOT/VERSION")}"
VERSION_NO_V="${VERSION#v}"
STAGE_DIR="${STAGE_DIR:-$REPO_ROOT/build/stage-${VERSION_NO_V}-x86-64}"
EXTENSION="tuna-desktop"

rm -rf "$STAGE_DIR"
usr="$STAGE_DIR/usr"
lib="$usr/lib64"
mkdir -p "$usr/bin" "$usr/libexec" "$lib" \
  "$usr/lib/pam.d" \
  "$usr/lib/environment.d" \
  "$usr/lib/systemd/user/localsearch-3.service.d" \
  "$usr/lib/extension-release.d" \
  "$usr/share/wayland-sessions" \
  "$usr/share/applications" \
  "$usr/share/dbus-1/services" \
  "$usr/share/xdg-desktop-portal/portals" \
  "$usr/share/gnome-control-center/keybindings" \
  "$usr/share/tuna-desktop/glib-2.0/schemas" \
  "$usr/share/licenses"

die() { echo "ERROR: $*" >&2; exit 1; }
need() { [ -e "$BUILDROOT$1" ] || die "missing buildroot path $1 (build-container.sh output?)"; }

# --- Required Tuna + Runa binaries (copr spec %install list + runa) ---
for bin in \
  tuna-compositor tuna-session tuna-shell-gtk tuna-ibus-bridge \
  tuna-wallpaper-svg tuna-x11-frames tuna-greeter tuna-identityd \
  tuna-extensions runa-tuna tuna-settings
do
  need "/usr/bin/$bin"
  install -Dm0755 "$BUILDROOT/usr/bin/$bin" "$usr/bin/$bin"
done

# --- Optional binaries built by newer tuna-desktop commits ---
for bin in tuna-mcp tuna-crash-agent tuna-read-aloud tuna-assisted tuna-assist-app tuna-transfer-app tuna-clouddrive tuna-portal-accounts tuna-dictation-engine; do
  if [ -e "$BUILDROOT/usr/bin/$bin" ]; then
    install -Dm0755 "$BUILDROOT/usr/bin/$bin" "$usr/bin/$bin"
  fi
done

# --- Libexec helpers and session wrapper ---
install -Dm0755 "$REPO_ROOT/files/tuna-sysext-session" "$usr/libexec/tuna-sysext-session"
install -Dm0755 "$REPO_ROOT/files/tuna-version" "$usr/bin/tuna-version"
for helper in tuna-geoclue-agent-policy tuna-dictation-engine tuna-login-passkeys; do
  if [ -e "$BUILDROOT/usr/libexec/$helper" ]; then
    install -Dm0755 "$BUILDROOT/usr/libexec/$helper" "$usr/libexec/$helper"
  fi
done
if [ -d "$BUILDROOT/usr/libexec/tuna-audio" ]; then
  cp -a "$BUILDROOT/usr/libexec/tuna-audio" "$usr/libexec/"
fi
if [ -d "$BUILDROOT/usr/libexec/tuna-extensions" ]; then
  cp -a "$BUILDROOT/usr/libexec/tuna-extensions" "$usr/libexec/"
fi

# --- Bundle libseat + gtk4-layer-shell (absent on stock Utah) ---
# Both are hard requirements (tuna-shell-gtk / tuna-greeter link
# libgtk4-layer-shell.so.0); require each explicitly so a missing one
# fails here instead of in the ABI check. Use find (matches dangling
# symlinks too, unlike a [ -e ] glob test) and copy with cp -a so
# symlink+target pairs stay intact.
for so in 'libseat.so.1*' 'libgtk4-layer-shell.so.0*'; do
  found=0
  while IFS= read -r -d '' f; do
    # -L dereferences soname symlinks (libgtk4-layer-shell.so.0 ->
    # .so.1.3.0, which the pattern above does not match) so the stage
    # gets real files the loader can resolve.
    cp -aL "$f" "$lib/"
    found=1
  done < <(find "$BUILDROOT/usr/lib64" "$BUILDROOT/usr/lib" -maxdepth 1 -name "$so" -print0 2>/dev/null)
  if [ "$found" -eq 0 ]; then
    echo "ERROR: required runtime library $so not found in buildroot; buildroot contents:" >&2
    find "$BUILDROOT" -maxdepth 4 \( -name '*.so*' -o -name 'usr' \) -print 2>/dev/null | head -40 >&2
    die "required runtime library $so not found in buildroot (build-container.sh output?)"
  fi
done

# --- Wayland sessions (Runa default + GTK fallback; never touch gnome*) ---
cat >"$usr/share/wayland-sessions/tuna.desktop" <<'EOF'
[Desktop Entry]
Name=Tuna Desktop
Comment=Tuna Desktop, with its shell and settings drawn by Rune
Exec=env TUNA_SHELL_BIN=runa-tuna /usr/libexec/tuna-sysext-session
TryExec=/usr/libexec/tuna-sysext-session
Type=Application
DesktopNames=Runa;Tuna;GNOME;
X-GDM-SessionRegisters=true
EOF

cat >"$usr/share/wayland-sessions/tuna-gtk.desktop" <<'EOF'
[Desktop Entry]
Name=Tuna Desktop (GTK fallback)
Comment=Tuna Desktop (GNOME-style shell with optional scrollable tiling)
Exec=/usr/libexec/tuna-sysext-session
TryExec=/usr/libexec/tuna-sysext-session
Type=Application
DesktopNames=Tuna;GNOME;
X-GDM-SessionRegisters=true
EOF

# --- Private GSettings schemas (never shadow host /usr/share/glib-2.0) ---
if [ -d "$BUILDROOT/usr/share/glib-2.0/schemas" ]; then
  for schema in "$BUILDROOT"/usr/share/glib-2.0/schemas/org.tuna.*.gschema.xml; do
    [ -e "$schema" ] || continue
    install -Dm0644 "$schema" "$usr/share/tuna-desktop/glib-2.0/schemas/$(basename "$schema")"
  done
fi
install -Dm0644 "$REPO_ROOT/files/zz3-dakota-tuna-defaults.gschema.override" \
  "$usr/share/tuna-desktop/glib-2.0/schemas/zz3-dakota-tuna-defaults.gschema.override"
glib-compile-schemas --strict "$usr/share/tuna-desktop/glib-2.0/schemas"

# --- Tuna extension ports: manifests, icons, screenshots, private schemas ---
if [ -d "$BUILDROOT/usr/share/tuna/extensions" ]; then
  mkdir -p "$usr/share/tuna"
  cp -a "$BUILDROOT/usr/share/tuna/extensions" "$usr/share/tuna/"
  if [ -d "$usr/share/tuna/extensions/schemas" ]; then
    glib-compile-schemas --strict "$usr/share/tuna/extensions/schemas"
  fi
fi

# --- Vendor PAM files in /usr/lib/pam.d (no /etc, no confext) ---
# Source of truth is the copr spec install: share/pam.d/tuna-lock{,-fingerprint,-smartcard}
# resolved from the buildroot's %{_sysconfdir}/pam.d, falling back to
# vendor/tuna-desktop/share/pam.d.
pam_src=""
for cand in "$BUILDROOT/etc/pam.d" "$REPO_ROOT/vendor/tuna-desktop/share/pam.d"; do
  if [ -f "$cand/tuna-lock" ]; then pam_src="$cand"; break; fi
done
[ -n "$pam_src" ] || die "cannot find tuna-lock PAM service (buildroot etc/pam.d or vendor source)"
for pam in tuna-lock tuna-lock-fingerprint tuna-lock-smartcard; do
  if [ -f "$pam_src/$pam" ]; then
    install -Dm0644 "$pam_src/$pam" "$usr/lib/pam.d/$pam"
  fi
done

# --- Systemd user units ---
if [ -d "$BUILDROOT/usr/lib/systemd/user" ]; then
  for unit in "$BUILDROOT"/usr/lib/systemd/user/tuna-*; do
    [ -e "$unit" ] || continue
    install -Dm0644 "$unit" "$usr/lib/systemd/user/$(basename "$unit")"
  done
fi

# --- Environment + LocalSearch session-class drop-ins ---
install -Dm0644 "$REPO_ROOT/files/60-tuna-desktop.conf" "$usr/lib/environment.d/60-tuna-desktop.conf"
install -Dm0644 "$REPO_ROOT/files/50-tuna-session-class.conf" \
  "$usr/lib/systemd/user/localsearch-3.service.d/50-tuna-session-class.conf"

# --- D-Bus activation services ---
for svc in org.tunaos.Identity1.service org.kde.StatusNotifierWatcher.service org.tuna.ReadAloud.service org.tunaos.Assist1.service org.tuna.Extensions.service org.tunaos.portal.Accounts.service; do
  if [ -f "$BUILDROOT/usr/share/dbus-1/services/$svc" ]; then
    install -Dm0644 "$BUILDROOT/usr/share/dbus-1/services/$svc" "$usr/share/dbus-1/services/$svc"
  fi
done

# --- XDG desktop portals ---
for portal in tuna.portal tuna-portals.conf; do
  if [ -e "$BUILDROOT/usr/share/xdg-desktop-portal/portals/$portal" ]; then
    install -Dm0644 "$BUILDROOT/usr/share/xdg-desktop-portal/portals/$portal" \
      "$usr/share/xdg-desktop-portal/portals/$portal"
  elif [ -e "$BUILDROOT/usr/share/xdg-desktop-portal/$portal" ]; then
    install -Dm0644 "$BUILDROOT/usr/share/xdg-desktop-portal/$portal" \
      "$usr/share/xdg-desktop-portal/$portal"
  fi
done

# --- Keybindings & applications ---
if [ -f "$BUILDROOT/usr/share/gnome-control-center/keybindings/50-tuna-shell.xml" ]; then
  install -Dm0644 "$BUILDROOT/usr/share/gnome-control-center/keybindings/50-tuna-shell.xml" \
    "$usr/share/gnome-control-center/keybindings/50-tuna-shell.xml"
fi
for app in org.tuna.Extensions.desktop org.tunaos.Settings.desktop org.tunaos.AssistApp.desktop org.tunaos.TransferApp.desktop org.tuna.CloudDrive.desktop org.tuna.CloudDrive.Open.desktop; do
  if [ -f "$BUILDROOT/usr/share/applications/$app" ]; then
    install -Dm0644 "$BUILDROOT/usr/share/applications/$app" "$usr/share/applications/$app"
  fi
done
if [ -f "$BUILDROOT/usr/share/icons/hicolor/scalable/apps/org.tuna.Extensions.svg" ]; then
  install -Dm0644 "$BUILDROOT/usr/share/icons/hicolor/scalable/apps/org.tuna.Extensions.svg" \
    "$usr/share/icons/hicolor/scalable/apps/org.tuna.Extensions.svg"
fi
if [ -f "$BUILDROOT/usr/share/icons/hicolor/scalable/apps/org.tunaos.TransferApp.svg" ]; then
  install -Dm0644 "$BUILDROOT/usr/share/icons/hicolor/scalable/apps/org.tunaos.TransferApp.svg" \
    "$usr/share/icons/hicolor/scalable/apps/org.tunaos.TransferApp.svg"
fi
mkdir -p "$usr/share/polkit-1/actions" "$usr/lib/pam.d"
if [ -f "$BUILDROOT/usr/share/polkit-1/actions/org.tuna.LoginPasskeys.policy" ]; then
  install -Dm0644 "$BUILDROOT/usr/share/polkit-1/actions/org.tuna.LoginPasskeys.policy" \
    "$usr/share/polkit-1/actions/org.tuna.LoginPasskeys.policy"
fi
if [ -f "$BUILDROOT/usr/lib/pam.d/gdm-passkey" ]; then
  install -Dm0644 "$BUILDROOT/usr/lib/pam.d/gdm-passkey" "$usr/lib/pam.d/gdm-passkey"
fi
if [ -d "$BUILDROOT/usr/share/nautilus-python/extensions" ]; then
  mkdir -p "$usr/share/nautilus-python/extensions"
  cp -a "$BUILDROOT/usr/share/nautilus-python/extensions/." "$usr/share/nautilus-python/extensions/"
fi
for sp in org.tuna.Extensions.search-provider.ini org.tuna.CloudDrive.search-provider.ini; do
  if [ -f "$BUILDROOT/usr/share/gnome-shell/search-providers/$sp" ]; then
    install -Dm0644 "$BUILDROOT/usr/share/gnome-shell/search-providers/$sp" \
      "$usr/share/gnome-shell/search-providers/$sp"
  fi
done

# --- Session-scoped desktop entry overrides ---
mkdir -p \
  "$usr/share/tuna-desktop/session-overrides/applications" \
  "$usr/share/tuna-desktop/runa-overrides/applications"
cat >"$usr/share/tuna-desktop/session-overrides/applications/com.mattjakeman.ExtensionManager.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Extension Manager
NoDisplay=true
Hidden=true
EOF
cat >"$usr/share/tuna-desktop/runa-overrides/applications/org.gnome.Settings.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Settings
NoDisplay=true
Hidden=true
EOF
cat >"$usr/share/tuna-desktop/runa-overrides/applications/gnome-about-panel.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=About
Comment=View information about your system
Exec=tuna-settings system about
Icon=org.gnome.Settings-about-symbolic
Terminal=false
Categories=Settings;System;
Keywords=about;system;hardware;os;version;device;
OnlyShowIn=Runa;Tuna;GNOME;
StartupNotify=true
EOF

# --- Optional IBus dictation component ---
if [ -f "$BUILDROOT/usr/share/ibus/component/tuna-dictation.xml" ]; then
  install -Dm0644 "$BUILDROOT/usr/share/ibus/component/tuna-dictation.xml" \
    "$usr/share/ibus/component/tuna-dictation.xml"
fi

# --- Tuna desktop data (icons, greeter/initial-setup metadata, agent-skill) ---
if [ -d "$BUILDROOT/usr/share/tuna-desktop" ]; then
  cp -a "$BUILDROOT/usr/share/tuna-desktop/." "$usr/share/tuna-desktop/"
fi

# --- Licenses ---
if [ -f "$BUILDROOT/usr/share/licenses/tuna-desktop/LICENSE" ]; then
  mkdir -p "$usr/share/licenses/tuna-desktop"
  cp -a "$BUILDROOT/usr/share/licenses/tuna-desktop/LICENSE" "$usr/share/licenses/tuna-desktop/"
fi
if [ -f "$RUNA_SRC/LICENSE" ]; then
  mkdir -p "$usr/share/licenses/runa-tuna"
  install -Dm0644 "$RUNA_SRC/LICENSE" "$usr/share/licenses/runa-tuna/LICENSE"
fi
if [ -f "$ADW_SRC/NOTICE.md" ]; then
  mkdir -p "$usr/share/licenses/runa-tuna"
  install -Dm0644 "$ADW_SRC/NOTICE.md" "$usr/share/licenses/runa-tuna/NOTICE.tuna-settings.md"
fi

# --- Build/component version metadata ---
# The sysext CalVer (VERSION) is the utah-tuna release; these fields record
# the upstream component revisions it was built from, so `tuna-version`
# answers "which tuna-desktop/runa/settings is this?" without inspecting CI.
TUNA_COMMIT="$(tr -d '[:space:]' < "$REPO_ROOT/TUNA_COMMIT")"
rune_rev="$(sed -n 's|^rune = .*rev = "\([0-9a-f]\{40\}\)".*|\1|p' "$RUNA_SRC/Cargo.toml" 2>/dev/null | head -1)"
adw_rev="$(sed -n 's|^adw = .*rev = "\([0-9a-f]\{40\}\)".*|\1|p' "$RUNA_SRC/Cargo.toml" 2>/dev/null | head -1)"
settings_rev="$(sed -n 's|^tuna-settings = .*rev = "\([0-9a-f]\{40\}\)".*|\1|p' "$RUNA_SRC/Cargo.toml" 2>/dev/null | head -1)"
upstream_semver="unknown"
semver_spec="$REPO_ROOT/vendor/tuna-desktop/packaging/copr/tuna-desktop.spec"
if [ -f "$semver_spec" ]; then
  semver_line="$(grep -m1 '^%global semver' "$semver_spec" || true)"
  case "$semver_line" in
    *'!'*) upstream_semver="$(printf '%s' "$semver_line" | sed -E 's/.*:([^}:]+)\}.*/\1/')" ;;
    *) upstream_semver="$(printf '%s' "$semver_line" | awk '{print $NF}')" ;;
  esac
fi
cat >"$usr/share/tuna-desktop/BUILD-INFO" <<EOF
SYSEXT_ID=tuna-desktop
SYSEXT_VERSION=$VERSION_NO_V
TUNA_DESKTOP_COMMIT=$TUNA_COMMIT
TUNA_DESKTOP_SEMVER=$upstream_semver
RUNE_REV=$rune_rev
RUNE_ADWAITA_REV=$adw_rev
TUNA_SETTINGS_REV=$settings_rev
EOF

# --- extension-release metadata ---
# ID=_any with no IMAGE_ID/IMAGE_VERSION pin is deliberate (see header):
# host IMAGE_ID=utah would make a tuna-desktop pin fail validation, and
# VERSION_ID=20251124 would break on the next Hummingbird rebase. ABI is
# enforced at build time by verify-utah-abi.sh instead.
cat >"$usr/lib/extension-release.d/extension-release.$EXTENSION" <<EOF
ID=_any
ARCHITECTURE=x86-64
SYSEXT_SCOPE=system
SYSEXT_ID=$EXTENSION
SYSEXT_VERSION_ID=$VERSION_NO_V
EXTENSION_RELOAD_MANAGER=1
EOF

# --- Safety invariants ---
for forbidden in \
  "$STAGE_DIR/etc" \
  "$usr/sbin" \
  "$usr/lib/os-release" \
  "$usr/share/glib-2.0/schemas"
do
  if [ -e "$forbidden" ]; then
    echo "ERROR: Forbidden path in sysext tree: $forbidden" >&2
    exit 1
  fi
done

chmod -R go-w "$STAGE_DIR"
chmod -R u=rwX,go=rX "$usr"

echo "Staged Utah sysext tree at $STAGE_DIR (version $VERSION_NO_V)"
