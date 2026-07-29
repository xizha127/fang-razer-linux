#!/usr/bin/env bash
# Build and install Fang from source on Debian/Ubuntu or Arch Linux.
# Usage: sudo ./packaging/install-from-source.sh   (run from the repo root)
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
    echo "run as root: sudo $0" >&2
    exit 1
fi

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REAL_USER="${SUDO_USER:-root}"
USER_HOME="$(getent passwd "$REAL_USER" | cut -d: -f6)"
VERSION="$(sed -n 's/^version = "\([^"]*\)"/\1/p' "$REPO_ROOT/Cargo.toml" | head -n 1)"
[[ -n "$VERSION" ]]

# Run a command as the invoking user with their Rust toolchain on PATH.
# rustup installs cargo under ~/.cargo/bin, which sudo's secure_path drops —
# so a plain `sudo -u user cargo` would fail to find cargo (and the Tauri
# build shells out to cargo as well).
run_user() {
    sudo -u "$REAL_USER" env "PATH=$USER_HOME/.cargo/bin:$PATH" "$@"
}

OS_ID="$(. /etc/os-release && printf '%s' "$ID")"
OS_ID_LIKE="$(. /etc/os-release && printf '%s' "${ID_LIKE:-}")"

echo "==> installing build dependencies"
if [[ "$OS_ID" == "arch" || "$OS_ID_LIKE" == *arch* ]]; then
    DISTRO_FAMILY=arch
    pacman -S --needed --noconfirm \
        base-devel pkgconf curl systemd \
        webkit2gtk-4.1 gtk3 librsvg libayatana-appindicator \
        nodejs npm
else
    DISTRO_FAMILY=deb
    apt-get update
    apt-get install -y --no-install-recommends \
        build-essential pkg-config curl \
        libudev-dev \
        libwebkit2gtk-4.1-dev libgtk-3-dev librsvg2-dev \
        libayatana-appindicator3-dev \
        nodejs npm
fi

if ! run_user sh -c 'command -v cargo >/dev/null'; then
    echo "==> rust toolchain not found for $REAL_USER; install rustup first:" >&2
    echo "    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh" >&2
    exit 1
fi

cd "$REPO_ROOT"
if [[ "$DISTRO_FAMILY" == arch ]]; then
    echo "==> building fangd"
    run_user cargo build --release --locked -p fangd
else
    echo "==> building the fangd .deb"
    if ! run_user sh -c 'command -v cargo-deb >/dev/null'; then
        echo "==> installing cargo-deb (one-time; this compiles, give it a minute)"
        run_user cargo install cargo-deb --locked
    fi
    run_user cargo deb -p fangd
    FANGD_DEB="target/debian/fangd_${VERSION}-1_amd64.deb"
    [[ -f "$FANGD_DEB" ]]
    echo "==> installing $FANGD_DEB"
    apt-get install -y "$FANGD_DEB"
fi

echo "==> building the Fang app (Tauri)"
cd "$REPO_ROOT/app"
run_user npm ci
if [[ "$DISTRO_FAMILY" == arch ]]; then
    run_user npm run tauri build -- --no-bundle

    echo "==> installing Fang"
    systemctl stop fangd.service 2>/dev/null || true
    install -Dpm0755 "$REPO_ROOT/target/release/fangd" /usr/bin/fangd
    install -Dpm0755 "$REPO_ROOT/app/src-tauri/target/release/fang" /usr/bin/fang
    install -Dpm0644 "$REPO_ROOT/packaging/fangd.service" /usr/lib/systemd/system/fangd.service
    install -Dpm0644 "$REPO_ROOT/packaging/rpm/fang.sysusers" /usr/lib/sysusers.d/fang.conf
    install -Dpm0644 "$REPO_ROOT/packaging/rpm/fang.desktop" /usr/share/applications/fang.desktop
    install -Dpm0644 "$REPO_ROOT/app/src-tauri/icons/32x32.png" \
        /usr/share/icons/hicolor/32x32/apps/fang.png
    install -Dpm0644 "$REPO_ROOT/app/src-tauri/icons/128x128.png" \
        /usr/share/icons/hicolor/128x128/apps/fang.png
    install -Dpm0644 "$REPO_ROOT/app/src-tauri/icons/128x128@2x.png" \
        /usr/share/icons/hicolor/256x256/apps/fang.png
    install -Dpm0644 "$REPO_ROOT/LICENSE" /usr/share/licenses/fang/LICENSE
    install -Dpm0644 "$REPO_ROOT/LICENSE" /usr/share/licenses/fangd/LICENSE
    systemd-sysusers /usr/lib/sysusers.d/fang.conf
    systemctl daemon-reload
    systemctl enable --now fangd.service
else
    run_user npm run tauri build
    DEB="src-tauri/target/release/bundle/deb/Fang_${VERSION}_amd64.deb"
    [[ -f "$DEB" ]]
    echo "==> installing $DEB"
    apt-get install -y "$DEB"
fi

if [ "$REAL_USER" != "root" ]; then
    usermod -aG fang "$REAL_USER"
    echo "==> added $REAL_USER to the 'fang' group (log out and back in once)"
fi

echo
echo "Done. Launch 'Fang' from your app menu."
echo "Daemon logs: journalctl -u fangd -f"
