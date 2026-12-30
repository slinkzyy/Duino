#!/usr/bin/env bash
set -euo pipefail

# Local 4-Distro Docker Verification for Duino's install.sh
# Usage: ./scripts/test-distros.sh [ubuntu|debian|fedora|arch|all]

TARGET="${1:-all}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if ! docker info >/dev/null 2>&1; then
    echo "[ERROR] Docker daemon is not running. Start it with: sudo systemctl start docker" >&2
    exit 1
fi

run_distro() {
    local label="$1"
    local image="$2"
    echo ""
    echo "================================================================"
    echo "  Testing Duino install.sh on: ${label} (${image})"
    echo "================================================================"
    docker run --rm -v "${REPO_ROOT}:/src:ro" "${image}" bash -lc '
        set -euo pipefail
        mkdir -p /work
        cp -a /src/. /work/
        rm -rf /work/gui/build /work/gui/tests/build /work/bin/duino
        cd /work
        ./install.sh --yes
        export PATH="$HOME/.local/bin:$PATH"
        duino --help >/dev/null
        dub test --compiler=ldc2
        test -x "$HOME/.local/bin/duino-gui"
        QMAKE_BIN="$(command -v qmake6 || command -v qmake-qt6)"
        mkdir -p gui/tests/build
        cd gui/tests/build
        "$QMAKE_BIN" ../plotter_tests.pro
        make -j"$(nproc)"
        QT_QPA_PLATFORM=offscreen ./plotter_tests
        echo "[PASS] '"${label}"'"
    '
}

case "$TARGET" in
    ubuntu) run_distro "Ubuntu 24.04" "ubuntu:24.04" ;;
    debian) run_distro "Debian 12 Bookworm" "debian:bookworm" ;;
    fedora) run_distro "Fedora 41" "fedora:41" ;;
    arch|cachyos) run_distro "Arch / CachyOS Base" "archlinux:latest" ;;
    all)
        run_distro "Ubuntu 24.04" "ubuntu:24.04"
        run_distro "Debian 12 Bookworm" "debian:bookworm"
        run_distro "Fedora 41" "fedora:41"
        run_distro "Arch / CachyOS Base" "archlinux:latest"
        ;;
    *)
        echo "Usage: $0 [ubuntu|debian|fedora|arch|all]" >&2
        exit 1
        ;;
esac
