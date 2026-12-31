# utah-tuna

Signed `systemd-sysext` (EROFS + `dm-verity` DDI) of [Tuna Desktop](https://tuna-os.github.io/tuna-desktop/) for [Project Bluefin Utah](https://github.com/projectbluefin/utah) (`x86-64`) — the Fedora Hummingbird-native sibling of [`dakota-tuna`](https://github.com/castrojo/dakota-tuna) (which targets Dakota, Bluefin on GNOME OS).

Drop it onto an existing Utah system to select **Tuna Desktop** (Runa shell with automatic GTK4 fallback) or **Tuna Desktop (GTK fallback)** right from GDM — without replacing GNOME, touching `/etc`, or rebasing your OS image.

> **Status:** Tuna Desktop is beta software (`v1.0.0-beta.4+main`, pinned by `TUNA_COMMIT`). GNOME Shell extensions do not run under Tuna Desktop, and hardware/GPU acceleration is still actively maturing upstream. See [tuna-os/tuna-desktop](https://github.com/tuna-os/tuna-desktop) for upstream status. Utah itself is pre-alpha.

## How this differs from dakota-tuna

Same payload idea, different host contract. The differences are forced by the host, not by preference:

|  | dakota-tuna (Dakota / GNOME OS) | utah-tuna (Utah / Fedora Hummingbird) |
|---|---|---|
| Build system | BuildStream 2 against Dakota's `freedesktop-sdk-26.08.6` junctions | Container rooted on Utah's repos (Fedora 44 + public-hummingbird + utah-packages), the same root `tunaos-packages` uses for its Hummingbird RPM |
| Libdir | `%{libdir}` → `x86_64-linux-gnu` | `/usr/lib64` (Fedora) |
| `extension-release` | `ID=_any` by default; catalog mode emits `ID=bluefin-dakota` + `SYSEXT_LEVEL=26.08` | `ID=_any`, **no `IMAGE_ID`/`IMAGE_VERSION` pin ever** (see below) |
| Bundled libs | `libseat.so.1` only (Dakota ships `gtk4-layer-shell`) | `libseat.so.1` **and** `libgtk4-layer-shell.so.0` (Utah ships neither) |
| `xprop` | Bundled (stock Dakota lacks it; the Xwayland at-spi hook needs it) | Not bundled — Utah already ships `/usr/bin/xprop` |
| Signing | dm-verity + OpenPGP + Cosign/SLSA in CI | dm-verity + OpenPGP in CI; Cosign attestation optional follow-up |

### Why no `IMAGE_ID` pin (the load-bearing difference)

`extension_release_validate()` (systemd) rejects an extension whose `IMAGE_ID=` does not match the host's. Utah sets `IMAGE_ID=utah` (and `IMAGE_VERSION=testing-<calver>-<sha>`, which changes on every rebase). dakota-tuna's `IMAGE_ID=tuna-desktop` + `IMAGE_VERSION=<its own>` would therefore be **silently skipped** on Utah (`No suitable extensions found (1 ignored due to incompatible image(s))`). With `ID=_any`, systemd accepts the image on any host and ABI compatibility is enforced at build time instead (`scripts/verify-utah-abi.sh`). This matches the Fedora sysexts convention (`fedora-sysexts/fedora` emits `ID="_any"` + pinned `VERSION_ID` precisely so Universal Blue derivatives whose `ID=` differs still load). `VERSION_ID` is deliberately left unpinned too: Utah's is the Hummingbird snapshot date (`20251124`), which moves on every base rebase.

## Install on Utah

Same flow as dakota-tuna, with Utah wording. `systemd-sysupdate` downloads `.raw.zst` DDIs into `/var/lib/extensions/tuna-desktop.raw.v/` and verifies `SHA256SUMS.gpg`; installing the verity cert into `/etc/verity.d/` enables `dm-verity` signature enforcement (`--image-policy=root=signed`).

```bash
RELEASE_URL="https://github.com/KiKaraage/utah-tuna/releases/latest/download"

sudo install -d /etc/verity.d /etc/sysupdate.tuna-desktop.d /etc/systemd

curl -fsSL "$RELEASE_URL/tuna-sysext-verity.crt" | sudo tee /etc/verity.d/tuna-sysext-verity.crt >/dev/null

if [ -f /etc/systemd/import-pubring.gpg ] && [ ! -f /etc/systemd/import-pubring.pgp ]; then
  KEYRING=/etc/systemd/import-pubring.gpg
else
  KEYRING=/etc/systemd/import-pubring.pgp
fi
curl -fsSL "$RELEASE_URL/tuna-sysext-gpg.pgp" | sudo tee -a "$KEYRING" >/dev/null

curl -fsSL "$RELEASE_URL/sysupdate.tuna-desktop.component" | sudo tee /etc/sysupdate.tuna-desktop.component >/dev/null
curl -fsSL "$RELEASE_URL/50-tuna-desktop.transfer" | sudo tee /etc/sysupdate.tuna-desktop.d/50-tuna-desktop.transfer >/dev/null

sudo /usr/lib/systemd/systemd-sysupdate --component=tuna-desktop update
sudo systemctl enable --now systemd-sysext.service
sudo systemd-sysext --image-policy=root=signed refresh
```

Then log out to GDM, gear icon → **Tuna Desktop** or **Tuna Desktop (GTK fallback)**. To switch back, select **GNOME**.

Run `tuna-version` to print the sysext release and the pinned `tuna-desktop`, `rune`, and `rune-adwaita`/`tuna-settings` commits baked into the image; `tuna-version --binaries` also runs each binary's stamped `--version`.

Enable automatic updates (15 min after boot, every 2–6 hours, Saturdays):

```bash
sudo systemctl enable --now systemd-sysupdate-update.timer
updatectl list
sudo updatectl update component:tuna-desktop
```

On SELinux hosts, the timer's confined `systemd-pull` (`systemd_importd_t`) may be denied reading the base image's `/usr/lib/systemd/import-pubring.pgp` (`init_exec_t`), even though the manual run works. Point it explicitly at the `/etc` keyring:

```bash
sudo install -d /etc/systemd/system/systemd-sysupdate-update.service.d
sudo tee /etc/systemd/system/systemd-sysupdate-update.service.d/10-keyring.conf >/dev/null <<'EOF'
[Service]
Environment=SYSTEMD_OPENPGP_KEYRING=/etc/systemd/import-pubring.pgp
EOF
sudo systemctl daemon-reload
sudo systemctl start systemd-sysupdate-update.service
journalctl -u systemd-sysupdate-update.service -n 30 --no-pager
```

Rollback: delete the newer `.raw` from `/var/lib/extensions/tuna-desktop.raw.v/` (`InstancesMax=2` keeps the previous DDI) and `systemd-sysext --image-policy=root=signed refresh`.

Uninstall (from a GNOME session):

```bash
sudo systemd-sysext unmerge
sudo rm -rf /var/lib/extensions/tuna-desktop.raw.v \
  /etc/sysupdate.tuna-desktop.component \
  /etc/sysupdate.tuna-desktop.d \
  /etc/verity.d/tuna-sysext-verity.crt
sudo systemd-sysext refresh
```

### Quick one-shot (`importctl pull-raw`, no auto-update)

```bash
sudo importctl pull-raw --class=sysext --verify=no \
  https://github.com/KiKaraage/utah-tuna/releases/latest/download/tuna-desktop-x86-64.raw.zst \
  tuna-desktop
sudo systemctl enable --now systemd-sysext.service
sudo systemd-sysext --image-policy=root=signed refresh
```

## Complete Utah extension transformation

Identical to dakota-tuna: Tuna's native Rust equivalents are pre-enabled via private compiled defaults under `/usr/share/tuna-desktop/glib-2.0/schemas/`, so switching back to GNOME leaves your session and extensions untouched. See dakota-tuna's README table (Dock→built-in dock, Blur→compositor blur, Caffeine→QS toggle, AppIndicator→tray, Fuzzy Search→built-in ranking, Bazaar→app-menu store pages, Gradia→screenshot actions, Tiling Shell→quarter+scrollable tiling, GSConnect→Valent, Custom Command Menu, BudsLink, Tailscale QS, Syncthing/PowerStatus opt-in).

## Architecture & compatibility notes

- **Zero `/usr` collisions with Utah:** schemas under `/usr/share/tuna-desktop/glib-2.0/schemas/` (never `/usr/share/glib-2.0/schemas/`); PAM in `/usr/lib/pam.d/` (no `/etc`, no confext); never `/usr/sbin` (Utah symlinks `/usr/sbin -> bin`).
- **`bootc` overlayfs stacking limit:** kernel `FILESYSTEM_MAX_STACK_DEPTH = 2`. Do not combine `systemd-sysext` with `bootc usr-overlay`. Utah does not enable transient overlays by default, so sysext is the supported extension path here.
- **Expected dm-verity kernel log noise:** mounting a third-party signed sysext logs `verity: Root hash verification failed (-ENOKEY)` (the kernel only trusts the Secure Boot key); `systemd-sysext` then verifies against `/etc/verity.d/` and mounts the image.

## Build & release

- **CI (`release.yml`):** every 2 hours at :23 UTC (`23 */2 * * *`), tracks `tuna-os/tuna-desktop@main` (and the `runa/` pins inside it), assigns a fresh `vYYYY.MM.DD.N` version, and bumps `TUNA_COMMIT`/`VERSION` only after the build + ABI verification pass, packs & dm-verity-signs the DDI, and publishes the GitHub Release. Manual: `gh workflow run release.yml -R KiKaraage/utah-tuna` (`-f force_release=true` to rebuild unchanged; dispatches build the committed `TUNA_COMMIT` pin). Tag push works too.
- **Local build (needs podman + disk):** `just vendor && just build-container && just assemble && just package ./keys/tuna-sysext-verity.key ./keys/tuna-sysext-verity.crt && just verify dist/*.raw ./keys/tuna-sysext-verity.crt`. ABI-check the stage against a live Utah before installing: `./scripts/verify-utah-abi.sh build/stage-...`.
- **Lint only:** `just lint` / `just test-repart` (packaging smoke test; never run a full build on the daily workstation).

Relationship to upstream packaging: `tuna-os/tunaos-packages` publishes `tuna-desktop-1.0.0~beta.4-1.bfin1` for Hummingbird (`src/hummingbird/tuna-desktop/tuna-desktop.spec`), but that RPM ships only the GTK shell — no Runa, no extension ports. This repo builds the fuller payload from the same pinned sources on the same repo root.
