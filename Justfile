set shell := ["bash", "-euo", "pipefail", "-c"]

version := `tr -d '[:space:]' < VERSION`

default:
    @just --list

# Static shell validation (safe on localhost; never builds here)
lint:
    bash -n scripts/*.sh _container/*.sh
    if command -v shellcheck >/dev/null 2>&1; then shellcheck scripts/*.sh _container/*.sh; fi

# Vendor the pinned tuna-desktop checkout into vendor/
vendor:
    ./scripts/vendor-sources.sh

# Build payload RPM trees in a Utah-rooted container (see _container/)
build-container:
    ./scripts/build-container.sh

# Assemble the sysext stage tree from the container buildroot
assemble:
    BUILDROOT="${BUILDROOT:-build/rpmroot}" ./scripts/assemble-stage.sh

# Pack the stage into a signed (if keys set) or unsigned EROFS+verity DDI
package key="" cert="":
    VERITY_SIGNING_KEY="{{key}}" VERITY_SIGNING_CERT="{{cert}}" ./scripts/pack-sysext.sh

# Verify a built .raw sysext image
verify raw cert="":
    ./scripts/verify-sysext.sh "{{raw}}" "{{cert}}"

# Ephemeral dm-verity packaging smoke test (run in CI, never on a live host)
test-repart:
    #!/usr/bin/env bash
    set -euo pipefail
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    mkdir -p \
      "$tmp/stage/usr/bin" \
      "$tmp/stage/usr/libexec/tuna-extensions" \
      "$tmp/stage/usr/lib64" \
      "$tmp/stage/usr/lib/pam.d" \
      "$tmp/stage/usr/lib/environment.d" \
      "$tmp/stage/usr/lib/systemd/user/localsearch-3.service.d" \
      "$tmp/stage/usr/lib/extension-release.d" \
      "$tmp/stage/usr/share/applications" \
      "$tmp/stage/usr/share/wayland-sessions" \
      "$tmp/stage/usr/share/tuna/extensions" \
      "$tmp/stage/usr/share/tuna-desktop/glib-2.0/schemas" \
      "$tmp/stage/usr/share/xdg-desktop-portal/portals"
    for f in tuna-compositor tuna-session tuna-shell-gtk runa-tuna tuna-settings; do
      printf '#!/bin/sh\n' > "$tmp/stage/usr/bin/$f"
      chmod 0755 "$tmp/stage/usr/bin/$f"
    done
    cp files/tuna-sysext-session "$tmp/stage/usr/libexec/tuna-sysext-session"
    chmod 0755 "$tmp/stage/usr/libexec/tuna-sysext-session"
    install -m0755 files/tuna-version "$tmp/stage/usr/bin/tuna-version"
    printf '%s\n' \
      'SYSEXT_ID=tuna-desktop' \
      'SYSEXT_VERSION=0.0.0' \
      'TUNA_DESKTOP_COMMIT=0000000000000000000000000000000000000000' \
      'TUNA_DESKTOP_SEMVER=0.0.0-test' \
      'RUNE_REV=0000000000000000000000000000000000000000' \
      'RUNE_ADWAITA_REV=0000000000000000000000000000000000000000' \
      'TUNA_SETTINGS_REV=0000000000000000000000000000000000000000' \
      > "$tmp/stage/usr/share/tuna-desktop/BUILD-INFO"
    printf '#!/bin/sh\n' > "$tmp/stage/usr/libexec/tuna-extensions/tuna-ext-command-menu"
    chmod 0755 "$tmp/stage/usr/libexec/tuna-extensions/tuna-ext-command-menu"
    touch "$tmp/stage/usr/share/tuna/extensions/org.tuna.extensions.Tailscale.toml"
    touch "$tmp/stage/usr/lib64/libseat.so.1"
    touch "$tmp/stage/usr/share/applications/org.tunaos.Settings.desktop"
    touch "$tmp/stage/usr/share/wayland-sessions/tuna.desktop"
    touch "$tmp/stage/usr/share/wayland-sessions/tuna-gtk.desktop"
    touch "$tmp/stage/usr/lib/pam.d/tuna-lock"
    cp files/60-tuna-desktop.conf "$tmp/stage/usr/lib/environment.d/60-tuna-desktop.conf"
    touch "$tmp/stage/usr/lib/systemd/user/tuna-session.target"
    cp files/50-tuna-session-class.conf "$tmp/stage/usr/lib/systemd/user/localsearch-3.service.d/50-tuna-session-class.conf"
    cp files/zz3-dakota-tuna-defaults.gschema.override "$tmp/stage/usr/share/tuna-desktop/glib-2.0/schemas/zz3-dakota-tuna-defaults.gschema.override"
    touch "$tmp/stage/usr/share/tuna-desktop/glib-2.0/schemas/gschemas.compiled"
    touch "$tmp/stage/usr/share/xdg-desktop-portal/portals/tuna.portal"
    printf 'ID=_any\nARCHITECTURE=x86-64\nSYSEXT_SCOPE=system\nSYSEXT_ID=tuna-desktop\nSYSEXT_VERSION_ID=0.0.0\nEXTENSION_RELOAD_MANAGER=1\n' \
      > "$tmp/stage/usr/lib/extension-release.d/extension-release.tuna-desktop"
    openssl req -x509 -newkey rsa:3072 -sha256 -days 1 -nodes \
      -subj '/CN=Test Verity' -keyout "$tmp/test.key" -out "$tmp/test.crt" 2>/dev/null
    TUNA_SYSEXT_VERSION=v0.0.0 STAGE_DIR="$tmp/stage" OUT_DIR="$tmp/out" \
      OUT_RAW="$tmp/out/tuna-desktop-0.0.0-x86-64.raw" \
      VERITY_SIGNING_KEY="$tmp/test.key" VERITY_SIGNING_CERT="$tmp/test.crt" \
      ./scripts/pack-sysext.sh
    ./scripts/verify-sysext.sh "$tmp/out/tuna-desktop-0.0.0-x86-64.raw" "$tmp/test.crt"
