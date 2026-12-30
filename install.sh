#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Duino Installer — Dlang (-betterC) Microcontroller CLI & Qt 6 Quick IDE
# Supports: Arch / CachyOS / Omarchy (pacman), Ubuntu / Debian (apt),
#           Fedora (dnf), and SteamOS / Steam Deck (via Distrobox guidance).
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/slinkzyy/Duino/master/install.sh | bash
#   git clone https://github.com/slinkzyy/Duino.git && cd Duino && ./install.sh
# Options:
#   -y, --yes         Accept dependency installation prompts automatically
#   --no-gui          Install CLI only (skip Qt 6 GUI build)
#   --dir <path>      Install/clone directory (default: ~/.local/share/duino)
#   --force-steamos   Proceed with pacman on SteamOS (requires steamos-readonly disable)
# ==============================================================================

REPO_URL="${DUINO_REPO_URL:-https://github.com/slinkzyy/Duino.git}"
INSTALL_DIR="${DUINO_HOME:-$HOME/.local/share/duino}"
AUTO_YES=0
BUILD_GUI=1
FORCE_STEAMOS=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        -y|--yes)        AUTO_YES=1; shift ;;
        --no-gui)        BUILD_GUI=0; shift ;;
        --dir)           INSTALL_DIR="$2"; shift 2 ;;
        --force-steamos) FORCE_STEAMOS=1; shift ;;
        -h|--help)
            sed -n '3,16p' "$0"
            exit 0
            ;;
        *)
            echo "[ERROR] Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

BOLD='\033[1m'
TEAL='\033[36m'
GREEN='\033[32m'
YELLOW='\033[33m'
RED='\033[31m'
RESET='\033[0m'

info()  { printf "${TEAL}[*]${RESET} %s\n" "$*"; }
ok()    { printf "${GREEN}[OK]${RESET} %s\n" "$*"; }
warn()  { printf "${YELLOW}[!]${RESET} %s\n" "$*"; }
err()   { printf "${RED}[ERROR]${RESET} %s\n" "$*" >&2; }

SUDO=()
if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    if command -v sudo >/dev/null 2>&1; then
        SUDO=(sudo)
    fi
fi

confirm() {
    local prompt="$1"
    if [[ "$AUTO_YES" -eq 1 ]]; then
        return 0
    fi
    if [[ -r /dev/tty ]]; then
        printf "%s [Y/n]: " "$prompt"
        local ans=""
        read -r ans < /dev/tty || true
        [[ -z "$ans" || "$ans" =~ ^[Yy] ]]
    else
        return 1
    fi
}

printf "\n${BOLD}${TEAL}============================================================${RESET}\n"
printf "${BOLD}   DUINO INSTALLER — Dlang (-betterC) MCU CLI & IDE${RESET}\n"
printf "${BOLD}${TEAL}============================================================${RESET}\n\n"

# 0. Detect distro & guard SteamOS immutable rootfs
IS_TERMUX=0
if [[ -n "${TERMUX_VERSION:-}" || -d /data/data/com.termux/files/usr ]]; then
    IS_TERMUX=1
fi

DISTRO_ID="linux"
DISTRO_NAME="Linux"
if [[ "$IS_TERMUX" -eq 1 ]]; then
    DISTRO_ID="termux"
    DISTRO_NAME="Android Termux (${TERMUX_VERSION:-unknown})"
    BUILD_GUI=0
elif [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    DISTRO_ID="${ID:-linux}"
    DISTRO_NAME="${PRETTY_NAME:-$DISTRO_ID}"
fi
info "Detected OS: ${DISTRO_NAME}"

if [[ "$DISTRO_ID" == "steamos" && "$FORCE_STEAMOS" -eq 0 ]]; then
    warn "SteamOS uses a read-only /usr filesystem that wipes pacman packages on OS updates."
    echo ""
    info "Recommended Steam Deck install (persists across SteamOS updates via Distrobox):"
    printf "  1) distrobox create --name duino --image archlinux:latest --yes\n"
    printf "  2) distrobox enter duino -- bash -c 'curl -fsSL https://raw.githubusercontent.com/slinkzyy/Duino/master/install.sh | bash -s -- --yes && distrobox-export --app duino-gui && distrobox-export --bin ~/.local/bin/duino'\n\n"
    info "If you intentionally unlocked SteamOS ('sudo steamos-readonly disable'), re-run with --force-steamos."
    exit 0
fi

# 1. Detect Linux package manager & serial group
PKG_MGR="unknown"
SERIAL_GRP="dialout"
if [[ "$IS_TERMUX" -eq 1 ]] && command -v pkg >/dev/null 2>&1; then
    PKG_MGR="termux"
    SERIAL_GRP="none"
elif command -v pacman >/dev/null 2>&1; then
    PKG_MGR="pacman"
    SERIAL_GRP="uucp"
elif command -v apt-get >/dev/null 2>&1; then
    PKG_MGR="apt"
    SERIAL_GRP="dialout"
elif command -v dnf >/dev/null 2>&1; then
    PKG_MGR="dnf"
    SERIAL_GRP="dialout"
fi
info "Detected package manager: ${PKG_MGR} (USB serial group: ${SERIAL_GRP})"

# 2. Check & optionally install system dependencies
MISSING_PKGS=()
NEED_ARDUINO_CLI_SCRIPT=0

need_cmd() { ! command -v "$1" >/dev/null 2>&1; }
add_missing() {
    local pkg="$1"
    for existing in "${MISSING_PKGS[@]:-}"; do
        [[ "$existing" == "$pkg" ]] && return 0
    done
    MISSING_PKGS+=("$pkg")
}

if [[ "$PKG_MGR" == "termux" ]]; then
    # Android Termux (CLI-only; uses prebuilt python-cryptography, termux-api + libusb for OTG USB, glibc-repo + patchelf for native-speed GCC/esptool)
    need_cmd git                   && add_missing git
    need_cmd curl                  && add_missing curl
    need_cmd ldc2                  && add_missing ldc
    need_cmd dub                   && add_missing dub
    (need_cmd opt || need_cmd llc) && add_missing llvm
    need_cmd python3               && add_missing python
    dpkg -s python-cryptography >/dev/null 2>&1 || add_missing python-cryptography
    need_cmd termux-usb            && add_missing termux-api
    dpkg -s libusb >/dev/null 2>&1 || add_missing libusb
    need_cmd patchelf              && add_missing patchelf
    need_cmd proot                 && add_missing proot
    need_cmd proot-distro          && add_missing proot-distro
    dpkg -s glibc-repo >/dev/null 2>&1 || add_missing glibc-repo
    need_cmd arduino-cli           && NEED_ARDUINO_CLI_SCRIPT=1
elif [[ "$PKG_MGR" == "pacman" ]]; then
    # Arch Linux, CachyOS, Omarchy, EndeavourOS, Manjaro
    need_cmd git                   && add_missing git
    need_cmd curl                  && add_missing curl
    need_cmd ldc2                  && add_missing ldc
    need_cmd dub                   && add_missing dub
    (need_cmd opt || need_cmd llc) && add_missing llvm
    need_cmd python3               && add_missing python
    pacman -Q python-pyserial >/dev/null 2>&1 || add_missing python-pyserial
    need_cmd arduino-cli           && add_missing arduino-cli
    (need_cmd esptool && need_cmd esptool.py) && add_missing esptool
    if [[ "$BUILD_GUI" -eq 1 ]]; then
        need_cmd g++  && add_missing gcc
        need_cmd make && add_missing make
        pacman -Q qt6-base >/dev/null 2>&1        || add_missing qt6-base
        pacman -Q qt6-declarative >/dev/null 2>&1 || add_missing qt6-declarative
    fi
elif [[ "$PKG_MGR" == "apt" ]]; then
    # Ubuntu & Debian
    APT_PKGS=(git curl ca-certificates ldc dub llvm python3 python3-serial)
    if [[ "$DISTRO_ID" == "debian" ]]; then
        APT_PKGS+=(python3-venv)
    else
        APT_PKGS+=(esptool)
    fi
    if [[ "$BUILD_GUI" -eq 1 ]]; then
        APT_PKGS+=(
            build-essential
            qmake6
            qt6-base-dev
            qt6-declarative-dev
            libgl-dev
            qml6-module-qtquick
            qml6-module-qtquick-window
            qml6-module-qtquick-controls
            qml6-module-qtquick-templates
            qml6-module-qtquick-layouts
            qml6-module-qtquick-dialogs
            qml6-module-qtqml-workerscript
        )
    fi
    for pkg in "${APT_PKGS[@]}"; do
        dpkg -s "$pkg" >/dev/null 2>&1 || add_missing "$pkg"
    done
    need_cmd arduino-cli && NEED_ARDUINO_CLI_SCRIPT=1
elif [[ "$PKG_MGR" == "dnf" ]]; then
    # Fedora
    DNF_PKGS=(git curl ca-certificates ldc dub llvm python3 python3-pyserial esptool)
    if [[ "$BUILD_GUI" -eq 1 ]]; then
        DNF_PKGS+=(
            gcc-c++
            make
            qt6-qtbase-devel
            qt6-qtdeclarative-devel
            mesa-libGL-devel
        )
    fi
    for pkg in "${DNF_PKGS[@]}"; do
        rpm -q "$pkg" >/dev/null 2>&1 || add_missing "$pkg"
    done
    need_cmd arduino-cli && NEED_ARDUINO_CLI_SCRIPT=1
else
    warn "Unsupported package manager. Ensure git, ldc2, dub, llvm (opt/llc), python3, pyserial, esptool, arduino-cli, and Qt 6 are installed."
fi

if [[ "${#MISSING_PKGS[@]}" -gt 0 ]]; then
    echo ""
    warn "Missing system packages: ${MISSING_PKGS[*]}"
    if [[ "$PKG_MGR" == "termux" ]]; then
        INSTALL_CMD=(pkg install -y "${MISSING_PKGS[@]}")
    elif [[ "$PKG_MGR" == "pacman" ]]; then
        if [[ "$AUTO_YES" -eq 1 ]]; then
            INSTALL_CMD=("${SUDO[@]}" pacman -Syu --needed --noconfirm "${MISSING_PKGS[@]}")
        else
            INSTALL_CMD=("${SUDO[@]}" pacman -Syu --needed "${MISSING_PKGS[@]}")
        fi
    elif [[ "$PKG_MGR" == "apt" ]]; then
        INSTALL_CMD=("${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y "${MISSING_PKGS[@]}")
    elif [[ "$PKG_MGR" == "dnf" ]]; then
        INSTALL_CMD=("${SUDO[@]}" dnf install -y "${MISSING_PKGS[@]}")
    fi
    info "Will run: ${INSTALL_CMD[*]}"
    if confirm "Install missing packages?"; then
        if [[ "$PKG_MGR" == "apt" ]]; then
            "${SUDO[@]}" apt-get update
        fi
        "${INSTALL_CMD[@]}"
        ok "Dependencies installed."
    else
        warn "Skipped package installation — build may fail if required tools are missing."
    fi
else
    ok "All system dependencies are already installed."
fi

mkdir -p "$HOME/.local/bin" "$HOME/.local/share/duino"
export PATH="$HOME/.local/bin:$PATH"

if ! command -v esptool >/dev/null 2>&1 && ! command -v esptool.py >/dev/null 2>&1; then
    info "Installing esptool into ~/.local/share/duino/venv (PEP 668 safe)..."
    if [[ "$IS_TERMUX" -eq 1 ]]; then
        python3 -m venv --system-site-packages "$HOME/.local/share/duino/venv"
    else
        python3 -m venv "$HOME/.local/share/duino/venv"
    fi
    "$HOME/.local/share/duino/venv/bin/pip" install --quiet --upgrade esptool pyserial
    ln -sfn "$HOME/.local/share/duino/venv/bin/esptool" "$HOME/.local/bin/esptool"
    ok "esptool installed -> $HOME/.local/bin/esptool"
fi

# Patch pyserial 3.5 for Android Python 3.14+ (sys.platform == 'android')
if [[ "$IS_TERMUX" -eq 1 ]]; then
    for lpp in "$HOME/.local/share/duino/venv"/lib/python*/site-packages/serial/tools/list_ports_posix.py; do
        if [[ -f "$lpp" ]] && grep -q "if plat\[:5\] == 'linux':" "$lpp"; then
            sed -i "s/if plat\[:5\] == 'linux':/if plat[:5] == 'linux' or plat == 'android':/" "$lpp"
            ok "Patched pyserial Android platform check in $lpp"
        fi
    done

    # Ensure proot-distro Debian rootfs exists so arduino-cli DNS, ldc2 (AVR/RISC-V/ARM), & glibc MCU toolchains run cleanly on Android
    TERMUX_PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
    if [[ ! -d "$TERMUX_PREFIX/var/lib/proot-distro/containers/debian" && ! -d "$TERMUX_PREFIX/var/lib/proot-distro/installed-rootfs/debian" ]]; then
        info "Installing proot-distro Debian runtime for arduino-cli & MCU cross-compilers..."
        proot-distro install debian
        ok "proot-distro Debian installed."
    fi

    # Install modern LDC + matching LLVM (AVR/RISC-V/ARM targets) inside Debian proot
    if ! proot-distro login debian -- /usr/bin/env bash -c 'test -x /usr/bin/ldc2 && test -x /usr/bin/opt && test -x /usr/bin/llc' >/dev/null 2>&1; then
        info "Installing cross-target ldc + llvm inside proot-distro Debian..."
        proot-distro login debian -- /usr/bin/env bash -c 'apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq ldc llvm'
        ok "Cross-target ldc + llvm installed in Debian runtime."
    fi

    # Create cross-bin wrappers (ldc2, opt, llc) used by duino build for MCU targets
    CROSS_BIN_DIR="$HOME/.local/share/duino/cross-bin"
    mkdir -p "$CROSS_BIN_DIR"
    for ctool in ldc2 opt llc; do
        cat > "$CROSS_BIN_DIR/$ctool" <<EOF
#!/data/data/com.termux/files/usr/bin/sh
TERMUX_HOME="\${HOME:-/data/data/com.termux/files/home}"
exec proot-distro login debian --shared-tmp --work-dir "\$PWD" -- /usr/bin/env HOME="\$TERMUX_HOME" /usr/bin/$ctool "\$@"
EOF
        chmod +x "$CROSS_BIN_DIR/$ctool"
    done
    ok "Cross-compiler wrappers ready -> $CROSS_BIN_DIR/{ldc2,opt,llc}"

    # Ensure Termux native glibc runtime packages exist so vendor GCC/esptool run natively without proot
    if [[ ! -x "$TERMUX_PREFIX/glibc/lib/ld-linux-aarch64.so.1" ]]; then
        info "Installing Termux native glibc runtime (glibc, gcc-libs-glibc, zlib-glibc)..."
        pkg install -y glibc gcc-libs-glibc zlib-glibc
        ok "Termux native glibc runtime installed."
    fi

    # Install/wrap arduino-cli: 100% native compile & upload (zero proot overhead), lightweight resolv.conf bind for network commands + auto patchelf on core install
    ARDUINO_RAW="$HOME/.local/share/duino/arduino-cli-bin"
    if [[ ! -x "$ARDUINO_RAW" ]]; then
        if [[ -f "$HOME/.local/bin/arduino-cli" ]] && head -c 4 "$HOME/.local/bin/arduino-cli" 2>/dev/null | grep -q $'\x7fELF'; then
            mv "$HOME/.local/bin/arduino-cli" "$ARDUINO_RAW"
        else
            info "Installing arduino-cli into ~/.local/share/duino via official Arduino installer..."
            TMP_ACLI="$(mktemp -d)"
            curl -fsSL https://raw.githubusercontent.com/arduino/arduino-cli/master/install.sh | BINDIR="$TMP_ACLI" sh
            mv "$TMP_ACLI/arduino-cli" "$ARDUINO_RAW"
            rm -rf "$TMP_ACLI"
        fi
    fi
    cat > "$HOME/.local/bin/arduino-cli" <<'EOF'
#!/data/data/com.termux/files/usr/bin/sh
TERMUX_HOME="${HOME:-/data/data/com.termux/files/home}"
TERMUX_PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
RAW_BIN="$TERMUX_HOME/.local/share/duino/arduino-cli-bin"
export HOME="$TERMUX_HOME"
export ARDUINO_DIRECTORIES_DATA="$TERMUX_HOME/.arduino15"
export ARDUINO_DIRECTORIES_DOWNLOADS="$TERMUX_HOME/.arduino15/staging"
export ARDUINO_DIRECTORIES_USER="$TERMUX_HOME/Arduino"
export TMPDIR="${TMPDIR:-$TERMUX_PREFIX/tmp}"

patch_arduino_termux() {
    python3 - "$TERMUX_HOME/.arduino15/packages" "$TERMUX_PREFIX" <<'PY'
import os, shutil, stat, subprocess, sys
root, prefix = sys.argv[1], sys.argv[2]
if not os.path.isdir(root):
    sys.exit(0)
glibc_ld = os.path.join(prefix, "glibc/lib/ld-linux-aarch64.so.1")
glibc_lib = os.path.join(prefix, "glibc/lib")
env_bin = os.path.join(prefix, "bin/env")
has_glibc = os.path.isfile(glibc_ld) and shutil.which("patchelf") is not None
seen = set()
for dirpath, dirnames, filenames in os.walk(root):
    dirnames[:] = [d for d in dirnames if d not in ("include", "share", "doc", "docs", "examples", "tests")]
    for fn in filenames:
        p = os.path.join(dirpath, fn)
        if fn == "platform.txt" and os.path.isfile(p):
            try:
                txt = open(p, "r", encoding="utf-8", errors="ignore").read()
                if "/usr/bin/env" in txt:
                    open(p, "w", encoding="utf-8").write(txt.replace("/usr/bin/env", env_bin))
            except OSError:
                pass
            continue
        if fn == "ctags" and "builtin/tools/ctags" in dirpath and os.path.isfile(p):
            try:
                with open(p, "rb") as f:
                    if f.read(4) == b"\x7fELF":
                        raw = p + ".bin"
                        if not os.path.exists(raw):
                            os.rename(p, raw)
                            with open(p, "w", encoding="utf-8") as w:
                                w.write(f"#!{prefix}/bin/sh\nexec proot \"$(dirname \"$0\")/ctags.bin\" \"$@\"\n")
                            os.chmod(p, 0o755)
            except OSError:
                pass
            continue
        if not has_glibc or fn.endswith((".h", ".hpp", ".c", ".cpp", ".a", ".o", ".ld", ".py", ".txt", ".json", ".md", ".csv", ".bin", ".elf")):
            continue
        real = os.path.realpath(p)
        if real in seen or not os.path.isfile(real):
            continue
        seen.add(real)
        try:
            with open(real, "rb") as f:
                if f.read(4) != b"\x7fELF":
                    continue
        except OSError:
            continue
        r = subprocess.run(["patchelf", "--print-interpreter", real], capture_output=True, text=True)
        if r.stdout.strip() in ("/lib/ld-linux-aarch64.so.1", "/lib64/ld-linux-aarch64.so.1"):
            subprocess.run(["patchelf", "--set-interpreter", glibc_ld, "--add-rpath", glibc_lib, real], capture_output=True)
PY
}

NEEDS_NET=0
NEEDS_PATCH=0
case "$1:$2" in
    core:update-index|core:search|lib:update-index|lib:search|lib:install|lib:upgrade)
        NEEDS_NET=1
        ;;
    core:install|core:upgrade)
        NEEDS_NET=1
        NEEDS_PATCH=1
        ;;
esac

if [ "$NEEDS_NET" -eq 1 ]; then
    proot -b "$TERMUX_PREFIX/etc/resolv.conf:/etc/resolv.conf" -b "$TERMUX_PREFIX/etc/tls:/etc/ssl" "$RAW_BIN" "$@"
    RC=$?
    if [ "$RC" -eq 0 ] && [ "$NEEDS_PATCH" -eq 1 ]; then
        patch_arduino_termux
    fi
    exit "$RC"
fi

exec "$RAW_BIN" "$@"
EOF
    chmod +x "$HOME/.local/bin/arduino-cli"
    ok "arduino-cli configured (100% native compile & upload) -> $HOME/.local/bin/arduino-cli"
elif [[ "$NEED_ARDUINO_CLI_SCRIPT" -eq 1 ]] && ! command -v arduino-cli >/dev/null 2>&1; then
    info "Installing arduino-cli into ~/.local/bin via official Arduino installer..."
    curl -fsSL https://raw.githubusercontent.com/arduino/arduino-cli/master/install.sh | BINDIR="$HOME/.local/bin" sh
    ok "arduino-cli installed."
fi

# 3. Locate or clone the Duino repository
SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi

if [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/dub.sdl" && -f "$SCRIPT_DIR/runtime/duino.d" ]]; then
    DUINO_DIR="$SCRIPT_DIR"
    info "Using local Duino checkout: $DUINO_DIR"
elif [[ -f "$PWD/dub.sdl" && -f "$PWD/runtime/duino.d" ]]; then
    DUINO_DIR="$PWD"
    info "Using current Duino checkout: $DUINO_DIR"
else
    DUINO_DIR="$INSTALL_DIR"
    if [[ -d "$DUINO_DIR/.git" ]]; then
        info "Updating existing Duino repo in $DUINO_DIR..."
        git -C "$DUINO_DIR" pull --ff-only
    else
        info "Cloning Duino into $DUINO_DIR..."
        mkdir -p "$(dirname "$DUINO_DIR")"
        git clone "$REPO_URL" "$DUINO_DIR"
    fi
fi

# 4. Build CLI (`duino`)
info "Building Duino CLI (dub build --compiler=ldc2)..."
(cd "$DUINO_DIR" && dub build --compiler=ldc2)
ln -sfn "$DUINO_DIR/bin/duino" "$HOME/.local/bin/duino"
ok "Installed CLI -> $HOME/.local/bin/duino"
if [[ "$IS_TERMUX" -eq 1 && -f "$DUINO_DIR/scripts/duino_termux_usb.py" ]]; then
    chmod +x "$DUINO_DIR/scripts/duino_termux_usb.py"
    ln -sfn "$DUINO_DIR/scripts/duino_termux_usb.py" "$HOME/.local/share/duino/duino_termux_usb.py"
    ok "Installed Termux USB bridge -> $HOME/.local/share/duino/duino_termux_usb.py"
fi

# 5. Build Qt 6 Quick GUI (`duino-gui`) + Desktop Launcher Entry
if [[ "$BUILD_GUI" -eq 1 ]]; then
    QMAKE_BIN=""
    if command -v qmake6 >/dev/null 2>&1; then
        QMAKE_BIN="qmake6"
    elif command -v qmake-qt6 >/dev/null 2>&1; then
        QMAKE_BIN="qmake-qt6"
    fi

    if [[ -n "$QMAKE_BIN" && -f "$DUINO_DIR/gui/duino-gui.pro" ]]; then
        info "Building Duino GUI ($QMAKE_BIN + make)..."
        mkdir -p "$DUINO_DIR/gui/build"
        (cd "$DUINO_DIR/gui/build" && "$QMAKE_BIN" ../duino-gui.pro DESTDIR=. && make -j"$(nproc)")
        ln -sfn "$DUINO_DIR/gui/build/duino-gui" "$HOME/.local/bin/duino-gui"
        ok "Installed GUI -> $HOME/.local/bin/duino-gui"

        # Install desktop entry & icon for app launchers
        mkdir -p "$HOME/.local/share/applications" "$HOME/.local/share/icons/hicolor/512x512/apps" "$HOME/.local/share/icons/hicolor/scalable/apps"
        if [[ -f "$DUINO_DIR/gui/pkgbuild/duino-gui.png" ]]; then
            cp "$DUINO_DIR/gui/pkgbuild/duino-gui.png" "$HOME/.local/share/icons/hicolor/512x512/apps/duino-gui.png"
        fi
        if [[ -f "$DUINO_DIR/gui/pkgbuild/duino-gui.svg" ]]; then
            cp "$DUINO_DIR/gui/pkgbuild/duino-gui.svg" "$HOME/.local/share/icons/hicolor/scalable/apps/duino-gui.svg"
        fi
        cat > "$HOME/.local/share/applications/duino-gui.desktop" <<EOF
[Desktop Entry]
Version=1.0
Type=Application
Name=Duino
GenericName=Dlang Microcontroller IDE
Comment=Dlang microcontroller IDE and flasher for AVR, ARM, RISC-V, and ESP32
Exec=$HOME/.local/bin/duino-gui %f
Icon=duino-gui
Terminal=false
Categories=Development;IDE;Electronics;
Keywords=arduino;dlang;esp32;avr;microcontroller;duino;
StartupWMClass=duino-gui
StartupNotify=true
EOF
        command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$HOME/.local/share/applications" >/dev/null 2>&1 || true
        ok "Installed desktop launcher entry (Duino)"
    else
        warn "qmake6 / qmake-qt6 not found — skipped GUI build (re-run after installing Qt 6 to build duino-gui)."
    fi
fi

# 6. Check USB serial group membership (skip on Termux or when running as root in containers)
ADDED_SERIAL_GROUP=0
if [[ "$IS_TERMUX" -eq 0 && "${EUID:-$(id -u)}" -ne 0 ]]; then
    if ! id -Gn | tr ' ' '\n' | grep -qxE "^(${SERIAL_GRP}|uucp|dialout)$"; then
        echo ""
        warn "Your user '$USER' is not in the '${SERIAL_GRP}' USB serial group (required to flash microcontrollers)."
        info "Will run: ${SUDO[*]} usermod -aG ${SERIAL_GRP} $USER"
        if confirm "Add $USER to '${SERIAL_GRP}' now?"; then
            "${SUDO[@]}" usermod -aG "$SERIAL_GRP" "$USER"
            ADDED_SERIAL_GROUP=1
            ok "Added $USER to '${SERIAL_GRP}'. Log out and back in (or run 'newgrp ${SERIAL_GRP}') to activate."
        fi
    fi
fi

# 7. Ensure ~/.local/bin is on PATH
if [[ "$IS_TERMUX" -eq 1 ]]; then
    if [[ ! -f "$HOME/.bashrc" ]] || ! grep -q '\.local/bin' "$HOME/.bashrc"; then
        printf '\nexport PATH="$HOME/.local/bin:$PATH"\n' >> "$HOME/.bashrc"
        ok "Added ~/.local/bin to ~/.bashrc"
    fi
elif [[ ":${PATH}:" != *":$HOME/.local/bin:"* ]]; then
    warn "$HOME/.local/bin is not in your PATH yet. Add this to your ~/.bashrc or ~/.zshrc:"
    printf '    export PATH="$HOME/.local/bin:$PATH"\n'
fi

echo ""
info "Running environment diagnostics (duino doctor)..."
"$HOME/.local/bin/duino" doctor || true

printf "\n${GREEN}${BOLD}Duino installation complete!${RESET}\n"
printf "  CLI    : duino --help\n"
if [[ "$BUILD_GUI" -eq 1 ]]; then
    printf "  IDE    : duino-gui\n"
fi
printf "  Update : duino update\n"
if [[ "$IS_TERMUX" -eq 1 ]]; then
    printf "\n${YELLOW}${BOLD}  Termux OTG USB note:${RESET} Make sure the Termux:API Android companion app (F-Droid / GitHub) is installed so USB permission prompts appear when plugging in boards.\n"
fi
if [[ "$ADDED_SERIAL_GROUP" -eq 1 ]]; then
    printf "\n${YELLOW}${BOLD}  Next step:${RESET} Log out and back in (or reboot) so '${SERIAL_GRP}' USB serial permissions take effect in both CLI and GUI.\n"
fi
printf "\n"
