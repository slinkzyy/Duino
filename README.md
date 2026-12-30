<p align="center">
  <img src="gui/pkgbuild/duino-gui.png" alt="Duino Icon" width="128" height="128" />
</p>

# Duino

**Duino** (**D**lang + Ard**uino**) is a microcontroller build system, CLI (`duino`), and native Qt 6 Quick IDE (`duino-gui`) powered by **Dlang (`-betterC`)** and `arduino-cli`.

Write fast, chainable microcontroller firmware using Dlang's Uniform Function Call Syntax (UFCS), zero-GC `-betterC` compilation, and `scope(exit)` cleanup—while keeping full compatibility with official Arduino board cores and C/C++ libraries. Works on **Desktop Linux** and **unrooted Android phones/tablets via Termux USB OTG**.

---

## Quick Example

```d
import duino;

auto led = pin(2);
auto sensor = adc(34);

void setup() {
    serial(115200).println("Booting Duino...");
    led.output;
    espNow.init;
}

void loop() {
    if (every(500.ms))  led.toggle;
    if (every(2000.ms)) sensor.read.toVolts.log("Volts: ").broadcast;
}

mixin DuinoMain;
```

---

## Key Features

- **Fluent UFCS Chaining:** Hardware and data actions return their handle/value so you can chain commands cleanly:
  ```d
  pin(2).output.high.wait(200).low.wait(200);
  ```
- **Non-Blocking Timers (`every`):** Run multiple timed tasks without freezing `loop()` or writing `previousMillis` boilerplate:
  ```d
  void loop() {
      if (every(500.ms))           led.toggle;
      if (every(2.seconds))        sensor.read.broadcast;
      if (button.debounced(25.ms)) motor.off;
  }
  ```
- **Non-Blocking Hardware Defaults:** `0ms` Serial TX/RX timeouts, `5ms` I2C hardware bus timeout, `25ms` default ultrasonic pulse timeout, and non-blocking Wi-Fi by default (`wifi.connect("MySSID", "MyPass")`).
- **Automatic Resource Cleanup (`scope(exit)`):**
  ```d
  spiBus.lock(1_000_000);
  cs.low;
  scope(exit) { cs.high; spiBus.unlock; }
  ```
- **Hardware-ID Flash Lock:** Locks each project to your board's unique MAC address or USB Serial number so `duino flash` never flashes the wrong board when multiple boards are plugged in.
- **Auto-Reconnecting Serial Monitor + ESP32 Crash Decoder:** `duino monitor` automatically reconnects across board resets and decodes raw ESP32 `Backtrace:` / RISC-V `MEPC:` hex addresses into source file + line numbers.
- **Host Simulator & Unit Testing:** Run `duino sim` and `duino test` natively on your CPU in milliseconds without hardware attached.
- **Visual Library Manager & 2D/3D Serial Plotter (Linux Desktop IDE):** Browse curated plug-and-play UFCS libraries with `[Tutorial | TL;DR]` examples, voltage safety badges (`3.3V ONLY`), and a live 2D/3D IMU waveform & board orientation plotter.
- **Automatic CircuitPython Backup:** Automatically backs up `.py` files from mounted `CIRCUITPY` volumes to `backups/` before flashing.

---

## Supported Platforms & Distros

| Platform / Distro | Package Manager | CLI (`duino`) | GUI (`duino-gui`) | USB Access |
| :--- | :--- | :---: | :---: | :--- |
| **Arch Linux / CachyOS / Omarchy / Manjaro / EndeavourOS** | `pacman` | Yes | Yes | `uucp` group (`/dev/ttyACM*`, `/dev/ttyUSB*`) |
| **Ubuntu 24.04+** | `apt` | Yes | Yes | `dialout` group (`/dev/ttyACM*`, `/dev/ttyUSB*`) |
| **Debian 12 / 13** | `apt` | Yes | Yes | `dialout` group (`/dev/ttyACM*`, `/dev/ttyUSB*`) |
| **Fedora 41+** | `dnf` | Yes | Yes | `dialout` group (`/dev/ttyACM*`, `/dev/ttyUSB*`) |
| **Android Termux (aarch64, Rootless)** | `pkg` | Yes | CLI-only | Rootless USB OTG via `termux-usb` + `libusb` |

> **SteamOS / Bazzite / Immutable Linux:** Run the installer inside a `distrobox` container (Ubuntu, Fedora, or Arch). The installer automatically detects immutable SteamOS rootfs and guides you.

## Supported Microcontroller Boards

| Board / Family | MCU Architecture | Build Backend |
| :--- | :--- | :--- |
| **Arduino UNO R3** (and AVR compatibles) | 8-bit AVR (`ATmega328P`) | `ldc2 -betterC` -> AVR assembly -> `arduino-cli` |
| **ESP32 DevKit V1** | Xtensa LX6 | `ldc2 -betterC` -> LLVM IR -> C99 -> `arduino-cli` |
| **ESP32-S3** (DevKit / native USB-CDC) | Xtensa LX7 | `ldc2 -betterC` -> LLVM IR -> C99 -> `arduino-cli` |
| **ESP32-C3** (SuperMini / DevKit) | 32-bit RISC-V | `ldc2 -betterC` -> static no-TLS RISC-V asm -> `arduino-cli` |
| **Raspberry Pi Pico** | ARM Cortex-M0+ (`RP2040`) | `ldc2 -betterC` -> static ARM asm -> `arduino-cli` / UF2 |

*USB-Serial bridge chips supported on both Linux and rootless Termux OTG: **Native USB CDC-ACM** (`ESP32-S3/C3`, `UNO R3 16U2`, `Pico`), **CP210x** (`ESP32 DevKit V1`), **CH340/CH341**, and **FTDI FT232R/FT231X**.*

---

## Installation — Desktop Linux

### One-Line Install
```bash
curl -fsSL https://raw.githubusercontent.com/slinkzyy/Duino/master/install.sh | bash
```

Or clone and run locally:
```bash
git clone https://github.com/slinkzyy/Duino.git
cd Duino
bash install.sh
```

What the installer does:
1. Detects your distro (`pacman`, `apt`, or `dnf`) and prompts before running `sudo` to install missing dependencies (`git`, `curl`, `ldc`, `dub`, `llvm`, `python3`, `pyserial`, `esptool`, `arduino-cli`, and Qt 6).
2. Builds `duino` (CLI) and `duino-gui` (IDE) and symlinks them into `~/.local/bin/`.
3. Installs the **Duino** desktop application launcher entry.
4. Offers to add your user to the USB serial group (`uucp` on Arch, `dialout` on Ubuntu/Debian/Fedora) and runs `duino doctor`.

> **Important:** If the installer added you to `uucp` or `dialout`, **log out and back in** (or reboot) before flashing so USB serial permissions take effect.

---

## Installation — Android Termux (Step-by-Step, No Root Required)

Duino runs natively on unrooted Android phones and tablets over USB-C OTG: detect boards, simulate on-device, compile Dlang + Arduino cores at native ARM64 speed, flash over USB, and open the live serial monitor.

### Prerequisites
- An Android phone or tablet (ARM64 / `aarch64`) with **USB OTG** support.
- A **data-capable** USB-C to USB-C (or USB-C OTG adapter + USB-A) cable. Charge-only cables will not detect boards.
- ~1.5 GB free storage if compiling ESP32 projects (Espressif's Arduino core + toolchains).

### Step 1: Install Termux AND Termux:API (Do NOT Use Google Play)
> **Critical:** Do **not** install Termux from the Google Play Store (it is outdated and breaks `pkg`). Both **Termux** and **Termux:API** **must** be installed from the **same source** (both from F-Droid, or both from GitHub Releases) so their Android signing keys match.

1. Download and install **Termux** from:
   - **F-Droid:** https://f-droid.org/en/packages/com.termux/
   - **or GitHub Releases:** https://github.com/termux/termux-app/releases
2. Download and install the **Termux:API** companion app from the **same source**:
   - **F-Droid:** https://f-droid.org/en/packages/com.termux.api/
   - **or GitHub Releases:** https://github.com/termux/termux-api/releases
3. Open **Termux:API** once (or check Android App Info -> Permissions) so Android allows it to show USB OTG permission prompts.

### Step 2: Bootstrap Fresh Termux
Open **Termux** and update base packages + install `curl` and `git`:
```bash
pkg update -y && pkg upgrade -y
pkg install -y curl git
```
*(If prompted about keeping modified config files during `pkg upgrade`, press Enter to accept defaults.)*

### Step 3: Run the One-Line Duino Installer
```bash
curl -fsSL https://raw.githubusercontent.com/slinkzyy/Duino/master/install.sh | bash
```
Or clone and run locally:
```bash
git clone https://github.com/slinkzyy/Duino.git
cd Duino
bash install.sh
```

What the Termux installer sets up automatically:
- **Core Termux packages:** `git`, `curl`, `ldc`, `dub`, `llvm`, `python`, `python-cryptography`, `termux-api`, `libusb`, `patchelf`, `proot`, `proot-distro`, `glibc-repo`, plus `glibc`, `gcc-libs-glibc`, `zlib-glibc`.
- **Python `esptool` + `pyserial`** in `~/.local/share/duino/venv` (automatically patched for Android Python 3.14+).
- **Cross-target Dlang compiler (`ldc 1.40` + `llvm 19`)** for AVR, RISC-V, ARM, and Xtensa targets.
- **Native-speed `arduino-cli` wrapper (`~/.local/bin/arduino-cli`):** Compiles and uploads natively on ARM64 using Termux's `glibc-repo` + `patchelf` (no slow `proot` overhead during GCC compilation or flashing), and automatically patches newly installed board cores.
- **Rootless USB-Serial bridge (`scripts/duino_termux_usb.py`):** Bridges Android `termux-usb` file descriptors via `libusb-1.0` for `duino detect`, `duino flash`, and `duino monitor`.
- Adds `~/.local/bin` to `~/.bashrc`.

Reload your shell environment after installation finishes:
```bash
source ~/.bashrc
```

*(Optional — Manual Prerequisite Install: If you prefer installing Termux packages yourself before running `bash install.sh`:)*
```bash
pkg install -y git curl ldc dub llvm python python-cryptography termux-api libusb patchelf proot proot-distro glibc-repo
pkg install -y glibc gcc-libs-glibc zlib-glibc
```

### Step 4: Verify Your Termux Environment
```bash
duino doctor
```
Confirm every check shows `[OK]`.

### Step 5: Plug In Your Microcontroller & Detect It
1. Connect your microcontroller (e.g., ESP32-C3, ESP32-S3, ESP32, or Arduino UNO R3) to your phone using a **data-capable** USB-C / OTG cable.
2. Run:
   ```bash
   duino detect
   ```
3. When Android pops up **"Allow Termux:API to access USB device?"**, tap **OK**.
4. Duino will probe the board and print its chip model, FQBN, and MAC/Serial ID.

### Step 6: Create, Simulate, Flash & Monitor Your First Project
```bash
duino init my_blink
cd my_blink
duino sim --steps 3     # Simulate setup() + 3 loop() passes on-device
duino flash             # Compiles & flashes over USB OTG (auto-installs Arduino board core on first build)
duino monitor           # Live serial monitor (type :q + Enter or Ctrl+C to exit)
```

### Termux Troubleshooting
- **Board not showing up in `duino detect` / `termux-usb -l` returns `[]`:**
  - Verify you are using a **data** USB cable (not charge-only).
  - On OnePlus, Oppo, Realme, and Vivo phones, enable **Settings -> System/Additional Settings -> OTG connection** (it auto-disables after 10 minutes of inactivity).
- **`termux-usb` hangs or never shows a permission dialog:**
  - Confirm **Termux** and **Termux:API** were installed from the **exact same source** (both F-Droid or both GitHub) and disable battery optimization for **Termux:API**.
- **First build for a new board family takes a few minutes:**
  - On the very first `duino build` / `duino flash` for a new chip (such as `esp32:esp32`), `arduino-cli` downloads and installs that board core once and populates `.build/cache/`. Subsequent builds are incremental and fast.

---

## How to Use Duino

### Typical Workflow
```bash
# 1. Check toolchains & USB permissions
duino doctor

# 2. See connected boards
duino detect

# 3. Create a new project locked to your connected board
duino init hello_board
cd hello_board

# 4. Edit source/sketch.d, then test on host CPU (no board required)
duino sim --steps 5
duino test

# 5. Compile & flash to your board
duino flash

# 6. Watch live serial output (with auto-reconnect & ESP32 crash decoding)
duino monitor
```

On Desktop Linux, you can also launch the graphical IDE from your app menu or terminal:
```bash
duino-gui
```

### CLI Command Reference

- `duino` — Open the interactive project menu inside an active project folder (`duino.sdl`).
- `duino init [dir]` — Create a new project (`duino.sdl`, `source/sketch.d`, auto-generated `dub.sdl`), choose a starter template or curated library example (`--example <slug> [--tldr]`), and lock the target board's MAC / Serial ID.
- `duino build` — Compile active project (`--target <profile>`, `--json`) with incremental `.build/cache` caching.
- `duino flash` — Verify connected board MAC / Serial ID matches `duino.sdl`, back up mounted `.py` files if present, compile `source/sketch.d`, and flash (`--target <profile>`, `--yes`, `--json`).
- `duino monitor` — Auto-reconnecting serial monitor with automatic ESP32 `Backtrace:` / RISC-V `MEPC:` crash decoding (`--baud <rate>`, `--timestamp`, `--log <file>`).
- `duino test` — Compile and execute sketch `unittest { ... }` blocks + `setup()`/`loop()` smoke test natively on the host CPU (`--json`).
- `duino sim` — Run `setup()` + `N` `loop()` passes on the host CPU (`--steps <N>`, `--pin <id>=<0|1>`, `--adc <id>=<0..4095>`, `--json`) without hardware attached.
- `duino size` — Inspect ELF / object Flash & RAM symbol size breakdown (`--json`).
- `duino fmt` — Format Dlang source files in `source/` (`--check`, `--json`).
- `duino export` — Export standalone Arduino sketch (`sketch.ino` + lowered C99/assembly + C++ bridges) and compiled binaries (`--dir <out>`, `--zip <file>`, `--json`).
- `duino lib search|add|remove|list|info|update` (or `duino add [lib]`) — Manage curated UFCS hardware wrappers (`source/lib_<slug>.d` + `source/lib_<slug>_bridge.cpp`), Arduino registry libraries, Git repositories (`--git`), and local path libraries (`--path`).
- `duino status` / `duino info` / `duino targets` — Inspect board lock status, Flash/RAM gauges, and named multi-board target profiles (`--json`, `--quick`).
- `duino lock [target]` / `duino unlock` / `duino set-fqbn <fqbn>` / `duino set-baud <baud>` — Manage hardware lock and board configuration across `duino.sdl`, `duino.json`, and inline `@duino:` headers.
- `duino detect` / `duino catalog [query]` — Detect connected USB boards (`--quick`, `--json`) or search the Arduino board index.
- `duino doctor` — Diagnose USB serial permissions, `ModemManager`/`brltty` interference, Termux OTG bridge status, and required compiler toolchains (`--json`).
- `duino docs [anchor]` — Generate and open the offline searchable HTML documentation hub (Lessons, Voltage & Power Safety Guide, Pin & Protocol Diagrams, Dlang `-betterC` Reference, UFCS API Dictionary, and Curated Library Catalog).
- `duino completions [bash|zsh|fish]` — Print shell tab-completion script.
- `duino clean` — Remove `.build/` build artifacts (`--json`).

---

## Updating Duino

```bash
duino update          # Pulls latest commits & rebuilds CLI (+ GUI on Linux)
duino update --check  # Check if updates are available without modifying anything
```

---

## License & Disclaimer

- **License:** [GNU General Public License v3.0 (GPL-3.0)](LICENSE) — free and open source; any distributed modifications must remain open source under GPL-3.0.
- **Disclaimer:** Duino is an independent open-source project and is not affiliated with, sponsored by, or endorsed by Arduino S.r.l. Arduino is a registered trademark of Arduino S.r.l.

