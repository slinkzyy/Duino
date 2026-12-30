module detect;

import std.algorithm : canFind, endsWith, filter, map, sort, startsWith;
import std.array : array, join;
import std.conv : octal, to;
import std.file : dirEntries, exists, isDir, mkdirRecurse, readText, remove, rmdirRecurse, SpanMode, tempDir, thisExePath, writeFile = write;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : baseName, buildNormalizedPath, buildPath, dirName;
import std.process : Config, environment, execute, Pid, spawnProcess, thisProcessID, tryWait, wait;
import std.stdio : File, stdout, write, writef, writefln, writeln;
import std.string : indexOf, lineSplitter, replace, split, strip, toLower, toStringz;

struct DetectedBoard {
    string port;
    string vendorId;
    string modelId;
    string vendor;
    string model;
    string usbDescriptor;
    string serial;
    string fqbn;
    string chip;
    string features;
    string mac;
    string runtime = "Unknown / Custom";
    string mountPoint;
    int userFileCount;
    bool hasUserFiles;
    bool requiresCountdown;
}

struct CatalogBoard {
    string name;
    string fqbn;
    string platformId;
}

struct MountInfo {
    string label;
    string mountPoint;
    string serial;
    string vendorId;
    string modelId;
}

string findEsptool() {
    import core.sys.posix.unistd : access, X_OK;

    auto pathEnv = environment.get("PATH", "");
    foreach (binName; ["esptool", "esptool.py"]) {
        foreach (dir; pathEnv.split(':')) {
            if (dir.length == 0) continue;
            auto cand = buildPath(dir, binName);
            if (exists(cand) && !isDir(cand) && access(cand.toStringz, X_OK) == 0) {
                return cand;
            }
        }
    }

    auto homeDir = environment.get("HOME", "").strip;
    if (homeDir.length > 0) {
        foreach (binName; ["esptool", "esptool.py"]) {
            auto localCand = buildPath(homeDir, ".local", "bin", binName);
            if (exists(localCand) && !isDir(localCand) && access(localCand.toStringz, X_OK) == 0) {
                return localCand;
            }
        }
        // Fallback: Arduino ESP32 core ships its own esptool binary
        auto espToolsRoot = buildPath(homeDir, ".arduino15", "packages", "esp32", "tools", "esptool_py");
        if (exists(espToolsRoot) && isDir(espToolsRoot)) {
            try {
                foreach (verDir; dirEntries(espToolsRoot, SpanMode.shallow)) {
                    if (!verDir.isDir) continue;
                    foreach (binName; ["esptool", "esptool.py"]) {
                        auto cand = buildPath(verDir.name, binName);
                        if (exists(cand) && !isDir(cand) && access(cand.toStringz, X_OK) == 0) {
                            return cand;
                        }
                    }
                }
            } catch (Exception) {}
        }
    }
    return "";
}

string findArduinoCli() {
    import core.sys.posix.unistd : access, X_OK;

    auto envCli = environment.get("DUINO_ARDUINO_CLI", "").strip;
    if (envCli.length > 0 && exists(envCli) && !isDir(envCli)) {
        return envCli;
    }

    auto pathEnv = environment.get("PATH", "");
    foreach (dir; pathEnv.split(':')) {
        if (dir.length == 0) continue;
        auto cand = buildPath(dir, "arduino-cli");
        if (exists(cand) && !isDir(cand) && access(cand.toStringz, X_OK) == 0) {
            return cand;
        }
    }

    auto homeDir = environment.get("HOME", "").strip;
    if (homeDir.length > 0) {
        auto localCli = buildPath(homeDir, ".local", "bin", "arduino-cli");
        if (exists(localCli) && !isDir(localCli)) {
            return localCli;
        }
    }

    enum bundled = "/opt/arduino-ide/resources/app/lib/backend/resources/arduino-cli";
    if (exists(bundled) && !isDir(bundled)) return bundled;
    return "arduino-cli";
}

bool isTermuxHost() {
    if (environment.get("DUINO_MOCK_DEV_DIR", "").length > 0) return false;
    return environment.get("TERMUX_VERSION", "").length > 0 ||
           exists("/data/data/com.termux/files/usr");
}

bool isTermuxUsbPort(string port) {
    return port.startsWith("termux-usb:");
}

string stripTermuxUsbPrefix(string port) {
    if (port.startsWith("termux-usb:")) {
        return port["termux-usb:".length .. $];
    }
    return port;
}

string findTermuxUsbScript() {
    import core.sys.posix.unistd : access, R_OK;

    auto envScript = environment.get("DUINO_TERMUX_USB_SCRIPT", "").strip;
    if (envScript.length > 0 && exists(envScript) && !isDir(envScript)) {
        return envScript;
    }

    string[] candidates;
    try {
        auto exeDir = dirName(thisExePath());
        candidates ~= buildNormalizedPath(exeDir, "..", "scripts", "duino_termux_usb.py");
        candidates ~= buildNormalizedPath(exeDir, "scripts", "duino_termux_usb.py");
    } catch (Exception) {}

    candidates ~= buildPath("scripts", "duino_termux_usb.py");

    auto homeDir = environment.get("HOME", "").strip;
    if (homeDir.length > 0) {
        candidates ~= buildPath(homeDir, ".local", "share", "duino", "duino_termux_usb.py");
        candidates ~= buildPath(homeDir, "Duino", "scripts", "duino_termux_usb.py");
    }

    foreach (cand; candidates) {
        if (cand.length > 0 && exists(cand) && !isDir(cand) && access(cand.toStringz, R_OK) == 0) {
            return cand;
        }
    }
    return "";
}

struct TermuxUsbBridge {
    Pid wrapperPid;
    int helperPid = -1;
    string endpoint;
    string readyFile;
    bool active;

    void stop() {
        import core.sys.posix.signal : kill, SIGKILL, SIGTERM;
        import core.thread : Thread;
        import core.time : msecs;

        if (helperPid > 0) {
            kill(helperPid, SIGTERM);
            foreach (_; 0 .. 15) {
                if (kill(helperPid, 0) != 0) break;
                Thread.sleep(20.msecs);
            }
            if (kill(helperPid, 0) == 0) {
                kill(helperPid, SIGKILL);
            }
            helperPid = -1;
        }
        if (wrapperPid !is null) {
            try {
                auto st = tryWait(wrapperPid);
                if (!st.terminated) {
                    foreach (_; 0 .. 15) {
                        Thread.sleep(20.msecs);
                        st = tryWait(wrapperPid);
                        if (st.terminated) break;
                    }
                    if (!st.terminated) {
                        kill(wrapperPid.processID, SIGTERM);
                        Thread.sleep(50.msecs);
                        tryWait(wrapperPid);
                    }
                }
            } catch (Exception) {}
            wrapperPid = null;
        }
        if (readyFile.length > 0 && exists(readyFile)) {
            try { remove(readyFile); } catch (Exception) {}
        }
        readyFile = "";
        endpoint = "";
        active = false;
    }
}

TermuxUsbBridge startTermuxUsbBridge(
    string port,
    string mode,
    uint baud = 115200,
    bool dtrPulse = false,
    bool monitorMode = false,
    uint waitTimeoutMs = 20_000
) {
    import core.thread : Thread;
    import core.time : msecs;
    import std.datetime.systime : Clock;

    TermuxUsbBridge bridge;
    string usbDev = stripTermuxUsbPrefix(port);
    string scriptPath = findTermuxUsbScript();
    if (usbDev.length == 0 || scriptPath.length == 0) return bridge;

    auto stamp = Clock.currStdTime();
    bridge.readyFile = buildPath(tempDir(), "duino_tusb_" ~ to!string(thisProcessID()) ~ "_" ~ to!string(stamp) ~ ".json");
    if (exists(bridge.readyFile)) {
        try { remove(bridge.readyFile); } catch (Exception) {}
    }

    string[string] env;
    env["DUINO_USB_MODE"] = mode;
    env["DUINO_USB_BAUD"] = to!string(baud);
    env["DUINO_RFC_PORT"] = "0";
    env["DUINO_RFC_ONESHOT"] = "1";
    env["DUINO_USB_DTR_PULSE"] = dtrPulse ? "1" : "0";
    env["DUINO_USB_MONITOR"] = monitorMode ? "1" : "0";
    env["DUINO_USB_READY_FILE"] = bridge.readyFile;

    try {
        auto devNullIn = File("/dev/null", "r");
        auto devNullOut = File("/dev/null", "w");
        auto devNullErr = File("/dev/null", "w");
        bridge.wrapperPid = spawnProcess(
            ["termux-usb", "-r", "-e", scriptPath, usbDev],
            devNullIn, devNullOut, devNullErr, env, Config.none
        );
    } catch (Exception) {
        bridge.stop();
        return bridge;
    }

    uint elapsed = 0;
    while (elapsed < waitTimeoutMs) {
        if (exists(bridge.readyFile)) {
            try {
                auto root = parseJSON(readText(bridge.readyFile));
                if (root.type == JSONType.object) {
                    if ("endpoint" in root && root["endpoint"].type == JSONType.string) {
                        bridge.endpoint = root["endpoint"].str;
                    }
                    if ("pid" in root && (root["pid"].type == JSONType.integer || root["pid"].type == JSONType.uinteger)) {
                        bridge.helperPid = cast(int)root["pid"].integer;
                    }
                }
                if (bridge.endpoint.length > 0) {
                    bridge.active = true;
                    return bridge;
                }
            } catch (Exception) {}
        }
        try {
            auto st = tryWait(bridge.wrapperPid);
            if (st.terminated) {
                break;
            }
        } catch (Exception) {
            break;
        }
        Thread.sleep(25.msecs);
        elapsed += 25;
    }

    bridge.stop();
    return bridge;
}

string boardHardwareId(DetectedBoard b) {
    if (b.mac.length > 0) return b.mac.toLower;
    if (b.serial.length > 0) return b.serial.toLower;
    if (b.vendorId.length > 0 || b.modelId.length > 0) {
        return (b.vendorId ~ ":" ~ b.modelId).toLower;
    }
    return "";
}

string stripMacDelimiters(string s) {
    return s.strip.toLower.replace(":", "").replace("-", "");
}

bool isHex12(string s) {
    if (s.length != 12) return false;
    foreach (char c; s) {
        bool ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
        if (!ok) return false;
    }
    return true;
}

bool isMacAddressString(string s) {
    auto t = s.strip.toLower;
    if (t.length == 12) return isHex12(t);
    if (t.length == 17) {
        char sep = t[2];
        if (sep != ':' && sep != '-') return false;
        foreach (i, char c; t) {
            if (i == 2 || i == 5 || i == 8 || i == 11 || i == 14) {
                if (c != sep) return false;
            } else {
                bool ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
                if (!ok) return false;
            }
        }
        return true;
    }
    return false;
}

bool hardwareTokensEqual(string a, string b) {
    auto sa = a.strip.toLower;
    auto sb = b.strip.toLower;
    if (sa.length == 0 || sb.length == 0) return false;
    if (sa == sb) return true;
    auto ha = stripMacDelimiters(sa);
    auto hb = stripMacDelimiters(sb);
    if (isHex12(ha) && isHex12(hb)) {
        return ha == hb;
    }
    return false;
}

bool boardMatchesHardwareId(const ref DetectedBoard b, string targetId) {
    auto t = targetId.strip.toLower;
    if (t.length == 0 || t == "any") return true;
    auto hwId = boardHardwareId(b);
    if (hardwareTokensEqual(hwId, t)) return true;
    if (b.mac.length > 0 && hardwareTokensEqual(b.mac, t)) return true;
    if (b.serial.length > 0 && hardwareTokensEqual(b.serial, t)) return true;
    return false;
}

struct LockResolution {
    bool ok;
    DetectedBoard board;
    string error;
}

LockResolution resolveBoardForLock(DetectedBoard[] boards, string target) {
    auto t = target.strip;
    if (boards.length == 0) {
        return LockResolution(false, DetectedBoard.init,
            "No microcontroller boards are currently plugged in via USB.");
    }

    if (t.length == 0) {
        if (boards.length == 1) {
            return LockResolution(true, boards[0], "");
        }
        auto summary = boards.map!(b => b.port ~ " (" ~ boardHardwareId(b) ~ ")").array.join(", ");
        return LockResolution(false, DetectedBoard.init,
            "Multiple boards connected (" ~ boards.length.to!string ~ "): " ~ summary ~
            ". Pass [port|mac|serial] to select which board to lock.");
    }

    auto tLow = t.toLower;
    auto tBase = baseName(t).toLower;

    foreach (b; boards) {
        if (b.port == t || b.port.toLower == tLow) {
            return LockResolution(true, b, "");
        }
        if (!t.canFind("/") && b.port.length > 0 && baseName(b.port).toLower == tBase) {
            return LockResolution(true, b, "");
        }
        if (boardMatchesHardwareId(b, t)) {
            return LockResolution(true, b, "");
        }
    }

    auto summary = boards.map!(b => b.port ~ " (" ~ boardHardwareId(b) ~ ")").array.join(", ");
    return LockResolution(false, DetectedBoard.init,
        "No connected board matches '" ~ t ~ "'. Connected: " ~ summary);
}

struct FlashVerifyResult {
    bool ok;
    string stage;
    string error;
    string expectedHardwareId;
    string detectedHardwareId;
    DetectedBoard matchedBoard;
}

string formatDetectedHardwareIds(DetectedBoard[] boards) {
    return boards
        .map!(b => boardHardwareId(b))
        .filter!(id => id.length > 0)
        .array
        .join(", ");
}

FlashVerifyResult verifyFlashTarget(string expectedHwId, string projectFqbn, DetectedBoard[] boards) {
    string expected = expectedHwId.strip;
    if (expected.length == 0 || expected.toLower == "any") {
        expected = "any";
    }

    if (boards.length == 0) {
        return FlashVerifyResult(false, "detect",
            "No microcontroller boards are currently plugged in via USB.",
            expected, "", DetectedBoard.init);
    }

    if (expected.toLower == "any") {
        DetectedBoard chosen = boards[0];
        if (projectFqbn.length > 0 && !projectFqbn.canFind("esp32_family")) {
            chosen.fqbn = projectFqbn;
        }
        return FlashVerifyResult(true, "verify", "", expected, boardHardwareId(chosen), chosen);
    }

    foreach (b; boards) {
        if (boardMatchesHardwareId(b, expected)) {
            DetectedBoard chosen = b;
            if (projectFqbn.length > 0 && !projectFqbn.canFind("esp32_family")) {
                chosen.fqbn = projectFqbn;
            }
            return FlashVerifyResult(true, "verify", "", expected, boardHardwareId(chosen), chosen);
        }
    }

    string detected = formatDetectedHardwareIds(boards);
    string detectedLabel = detected.length > 0
        ? detected
        : "unknown USB device (no VID/PID/serial)";

    string err = "TARGET BOARD MISMATCH — FLASH ABORTED! Expected " ~ expected ~
        ", detected " ~ detectedLabel ~
        ". Please make sure the target board is plugged in, or enter the correct project directory for this board.";
    return FlashVerifyResult(false, "verify", err, expected, detected, DetectedBoard.init);
}

string decodeUdevHexEscapes(string s) {
    return s.replace(`\x20`, " ").replace(`\x2f`, "/").replace(`_`, " ").strip;
}

void lookupUsbIdsDatabase(string vid, string pid, ref string vendorOut, ref string productOut) {
    if (vid.length == 0) return;
    string usbIdsPath;
    foreach (cand; ["/usr/share/hwdata/usb.ids", "/usr/share/misc/usb.ids", "/var/lib/usbutils/usb.ids"]) {
        if (exists(cand)) {
            usbIdsPath = cand;
            break;
        }
    }
    if (usbIdsPath.length == 0) return;

    auto vLow = vid.toLower;
    auto pLow = pid.toLower;
    bool inVendor = false;

    try {
        foreach (line; readText(usbIdsPath).lineSplitter) {
            if (line.length == 0 || line[0] == '#') continue;
            if (line[0] != '\t') {
                if (inVendor) break;
                if (line.length > 6 && line[0 .. 4].toLower == vLow && line[4] == ' ') {
                    vendorOut = line[4 .. $].strip;
                    inVendor = true;
                }
            } else if (inVendor && line.length > 7 && line[1] != '\t') {
                if (line[1 .. 5].toLower == pLow && line[5] == ' ') {
                    productOut = line[5 .. $].strip;
                    break;
                }
            }
        }
    } catch (Exception) {}
}

void queryArduinoCliBoardList(ref DetectedBoard[string] byPort) {
    try {
        auto res = execute([findArduinoCli(), "board", "list", "--format", "json"]);
        if (res.status != 0) return;

        auto root = parseJSON(res.output);
        if ("detected_ports" !in root || root["detected_ports"].type != JSONType.array) return;

        foreach (item; root["detected_ports"].array) {
            if ("port" !in item) continue;
            auto pObj = item["port"];
            if ("address" !in pObj) continue;
            string addr = pObj["address"].str;
            if (addr !in byPort) continue;

            if ("matching_boards" in item && item["matching_boards"].type == JSONType.array) {
                auto mb = item["matching_boards"].array;
                if (mb.length > 0) {
                    if ("name" in mb[0]) byPort[addr].chip = mb[0]["name"].str;
                    if ("fqbn" in mb[0]) {
                        auto f = mb[0]["fqbn"].str;
                        if (!f.canFind("esp32_family")) byPort[addr].fqbn = f;
                    }
                }
            }
        }
    } catch (Exception) {}
}

CatalogBoard[] searchBoardCatalog(string query) {
    CatalogBoard[] results;
    auto qLow = query.strip.toLower;
    if (qLow.length == 0) return results;

    auto cli = findArduinoCli();

    // 1. Search installed board definitions (`board listall`)
    try {
        auto listAll = execute([cli, "board", "listall", query, "--format", "json"]);
        if (listAll.status == 0) {
            auto root = parseJSON(listAll.output);
            if ("boards" in root && root["boards"].type == JSONType.array) {
                foreach (b; root["boards"].array) {
                    string name = ("name" in b) ? b["name"].str : "";
                    string fqbn = ("fqbn" in b) ? b["fqbn"].str : "";
                    string pid = ("platform" in b && "metadata" in b["platform"] && "id" in b["platform"]["metadata"])
                        ? b["platform"]["metadata"]["id"].str : "";
                    if (name.length > 0) {
                        results ~= CatalogBoard(name, fqbn, pid);
                    }
                }
            }
        }
    } catch (Exception) {}

    // 2. Search global Arduino package index (`core search`)
    try {
        auto coreRes = execute([cli, "core", "search", query, "--format", "json"]);
        if (coreRes.status == 0) {
            auto root = parseJSON(coreRes.output);
            if ("platforms" in root && root["platforms"].type == JSONType.array) {
                foreach (plat; root["platforms"].array) {
                    string pid = ("id" in plat) ? plat["id"].str : "";
                    if ("releases" !in plat || plat["releases"].type != JSONType.object) continue;
                    // Inspect latest release boards
                    string latestVer;
                    foreach (k, v; plat["releases"].object) {
                        latestVer = k;
                    }
                    if (latestVer.length == 0) continue;
                    auto rel = plat["releases"].object[latestVer];
                    if ("boards" in rel && rel["boards"].type == JSONType.array) {
                        foreach (b; rel["boards"].array) {
                            string bName = ("name" in b) ? b["name"].str : "";
                            string bFqbn = ("fqbn" in b) ? b["fqbn"].str : pid;
                            if (bName.toLower.canFind(qLow) || pid.toLower.canFind(qLow)) {
                                bool dup = false;
                                foreach (r; results) {
                                    if (r.name == bName && r.platformId == pid) { dup = true; break; }
                                }
                                if (!dup) results ~= CatalogBoard(bName, bFqbn, pid);
                            }
                        }
                    }
                }
            }
        }
    } catch (Exception) {}

    return results;
}

string[] listSerialPortsOnly() {
    string[] ports;
    try {
        foreach (entry; dirEntries("/dev", SpanMode.shallow)) {
            auto name = entry.name;
            if (name.startsWith("/dev/ttyUSB") || name.startsWith("/dev/ttyACM")) {
                ports ~= name;
            }
        }
    } catch (Exception) {
        // Android / sandboxed environments deny listing /dev directly
    }
    if (ports.length == 0 && isTermuxHost()) {
        try {
            auto res = execute(["termux-usb", "-l"]);
            if (res.status == 0 && res.output.strip.length > 0) {
                auto arr = parseJSON(res.output);
                if (arr.type == JSONType.array) {
                    foreach (item; arr.array) {
                        if (item.type == JSONType.string && item.str.strip.length > 0) {
                            ports ~= "termux-usb:" ~ item.str.strip;
                        }
                    }
                }
            }
        } catch (Exception) {}
    }
    ports.sort();
    return ports;
}

MountInfo[] scanMounts() {
    MountInfo[] mounts;
    string lsblkOutput;
    try {
        auto res = execute(["lsblk", "-J", "-o", "NAME,LABEL,MOUNTPOINT"]);
        if (res.status != 0) return mounts;
        lsblkOutput = res.output;
    } catch (Exception) {
        return mounts;
    }

    try {
        auto root = parseJSON(lsblkOutput);
        if ("blockdevices" in root) {
            void collect(JSONValue node) {
                if (node.type != JSONType.object) return;
                string devName = ("name" in node && node["name"].type == JSONType.string)
                    ? node["name"].str : "";
                string label = ("label" in node && node["label"].type == JSONType.string)
                    ? node["label"].str : "";
                string mp = ("mountpoint" in node && node["mountpoint"].type == JSONType.string)
                    ? node["mountpoint"].str : "";
                if (label.length > 0 && mp.length > 0) {
                    MountInfo info = MountInfo(label, mp, "", "", "");
                    if (devName.length > 0) {
                        try {
                            auto udev = execute(["udevadm", "info", "-q", "property", "-n", "/dev/" ~ devName]);
                            if (udev.status == 0) {
                                foreach (line; udev.output.lineSplitter) {
                                    if (line.startsWith("ID_SERIAL_SHORT=")) {
                                        info.serial = line["ID_SERIAL_SHORT=".length .. $].strip;
                                    } else if (line.startsWith("ID_VENDOR_ID=")) {
                                        info.vendorId = line["ID_VENDOR_ID=".length .. $].strip;
                                    } else if (line.startsWith("ID_MODEL_ID=")) {
                                        info.modelId = line["ID_MODEL_ID=".length .. $].strip;
                                    }
                                }
                            }
                        } catch (Exception) {}
                    }
                    mounts ~= info;
                }
                if ("children" in node && node["children"].type == JSONType.array) {
                    foreach (child; node["children"].array) {
                        collect(child);
                    }
                }
            }
            foreach (dev; root["blockdevices"].array) {
                collect(dev);
            }
        }
    } catch (Exception) {}
    return mounts;
}

bool mountMatchesBoard(const ref MountInfo m, const ref DetectedBoard b) {
    if (m.serial.length > 0 && b.serial.length > 0) {
        return m.serial.toLower == b.serial.toLower;
    }
    if (m.vendorId.length > 0 && b.vendorId.length > 0) {
        return m.vendorId.toLower == b.vendorId.toLower && m.modelId.toLower == b.modelId.toLower;
    }
    return false;
}

version (CRuntime_Bionic) {
    private {
        import core.sys.posix.termios : _BionicSpeedT = speed_t, _BionicTermios = termios;
        extern (C) nothrow @nogc {
            int cfsetispeed(_BionicTermios*, _BionicSpeedT);
            int cfsetospeed(_BionicTermios*, _BionicSpeedT);
            int tcflush(int, int);
            int tcgetattr(int, _BionicTermios*);
            int tcsetattr(int, int, const scope _BionicTermios*);
        }
    }
}

string probeMicroPythonSerial(string port) {
    if (isTermuxUsbPort(port)) return "";
    import core.sys.linux.termios : B115200;
    import core.sys.posix.fcntl : O_NOCTTY, O_NONBLOCK, O_RDWR, open;
    import core.sys.posix.poll : poll, pollfd, POLLIN;
    import core.sys.posix.termios : CLOCAL, CREAD, CS8, PARENB, CSTOPB,
        speed_t, TCIOFLUSH, TCSANOW, termios;
    version (CRuntime_Bionic) {} else {
        import core.sys.posix.termios : cfsetispeed, cfsetospeed, tcflush, tcgetattr, tcsetattr;
    }
    import core.sys.posix.unistd : close, read, write;
    import std.string : toStringz;

    int fd = open(port.toStringz, O_RDWR | O_NOCTTY | O_NONBLOCK);
    if (fd < 0) return "";
    scope(exit) close(fd);

    termios tty;
    if (tcgetattr(fd, &tty) != 0) return "";

    cfsetispeed(&tty, B115200);
    cfsetospeed(&tty, B115200);
    tty.c_cflag = (tty.c_cflag & ~(PARENB | CSTOPB)) | CS8 | CLOCAL | CREAD;
    tty.c_lflag = 0;
    tty.c_iflag = 0;
    tty.c_oflag = 0;
    tcsetattr(fd, TCSANOW, &tty);
    tcflush(fd, TCIOFLUSH);

    ubyte[2] probeCmd = [0x0d, 0x02];
    write(fd, probeCmd.ptr, probeCmd.length);

    pollfd pfd;
    pfd.fd = fd;
    pfd.events = POLLIN;

    char[512] buf;
    string reply;
    if (poll(&pfd, 1, 350) > 0 && (pfd.revents & POLLIN)) {
        auto n = read(fd, buf.ptr, buf.length);
        if (n > 0) {
            reply = buf[0 .. n].idup;
        }
    }

    if (reply.canFind("MicroPython")) {
        foreach (line; reply.lineSplitter) {
            auto s = line.strip;
            if (s.canFind("MicroPython")) return s;
        }
        return "MicroPython";
    }
    if (reply.canFind("CircuitPython")) {
        return "CircuitPython";
    }
    return "";
}

void probeEspSilicon(ref DetectedBoard board) {
    // Only probe Espressif native USB or common ESP USB-UART bridges (skip AVR/Pico/etc.)
    auto vid = board.vendorId.toLower;
    auto chipLow = board.chip.toLower;
    bool maybeEsp = (vid == "303a" || vid == "10c4" || vid == "1a86" || vid == "0403" ||
                     vid.length == 0 || chipLow.canFind("esp32") || chipLow.canFind("esp8266"));
    if (!maybeEsp) return;

    string esptoolBin = findEsptool();
    if (esptoolBin.length == 0) return;

    string probePort = board.port;
    TermuxUsbBridge bridge;
    if (isTermuxUsbPort(board.port)) {
        bridge = startTermuxUsbBridge(board.port, "rfc2217", 115200);
        if (!bridge.active) return;
        probePort = bridge.endpoint;
    }
    scope(exit) {
        if (bridge.active) bridge.stop();
    }

    try {
        auto res = execute([esptoolBin, "--connect-attempts", "3", "--port", probePort, "chip-id"]);
        // Older Debian/Ubuntu esptool.py v4.x uses `chip_id` (underscore) instead of `chip-id`
        if (res.status != 0 && (res.output.toLower.canFind("invalid choice") || res.output.toLower.canFind("unrecognized"))) {
            res = execute([esptoolBin, "--connect-attempts", "3", "--port", probePort, "chip_id"]);
        }
        if (res.status != 0) return;

        foreach (line; res.output.lineSplitter) {
            auto s = line.strip;
            if (s.startsWith("Chip type:")) {
                board.chip = s["Chip type:".length .. $].strip;
            } else if (s.startsWith("Features:")) {
                board.features = s["Features:".length .. $].strip;
            } else if (s.startsWith("MAC:") && board.mac.length == 0) {
                board.mac = s["MAC:".length .. $].strip;
            }
        }

        auto c = board.chip.toLower;
        if (board.fqbn.length == 0 || board.fqbn.canFind("esp32_family")) {
            if (c.canFind("esp32-s3")) {
                board.fqbn = (vid == "303a" || board.port.canFind("ttyACM"))
                    ? "esp32:esp32:esp32s3:CDCOnBoot=cdc"
                    : "esp32:esp32:esp32s3";
            } else if (c.canFind("esp32-c3")) {
                board.fqbn = (vid == "303a" || board.port.canFind("ttyACM"))
                    ? "esp32:esp32:esp32c3:CDCOnBoot=cdc"
                    : "esp32:esp32:esp32c3";
            } else if (c.canFind("esp32-c6")) {
                board.fqbn = (vid == "303a" || board.port.canFind("ttyACM"))
                    ? "esp32:esp32:esp32c6:CDCOnBoot=cdc"
                    : "esp32:esp32:esp32c6";
            } else if (c.canFind("esp32") && !c.canFind("family")) {
                board.fqbn = "esp32:esp32:esp32";
            }
        }
    } catch (Exception) {}
}

string formatCanonicalMac(string s) {
    auto hex = stripMacDelimiters(s);
    if (!isHex12(hex)) return s.strip.toLower;
    return hex[0 .. 2] ~ ":" ~ hex[2 .. 4] ~ ":" ~ hex[4 .. 6] ~ ":" ~
           hex[6 .. 8] ~ ":" ~ hex[8 .. 10] ~ ":" ~ hex[10 .. 12];
}

void readUdevProperties(ref DetectedBoard board) {
    if (isTermuxUsbPort(board.port)) {
        string usbDev = stripTermuxUsbPrefix(board.port);
        string scriptPath = findTermuxUsbScript();
        if (usbDev.length > 0 && scriptPath.length > 0) {
            try {
                string[string] env;
                env["DUINO_USB_MODE"] = "probe";
                auto res = execute(["termux-usb", "-r", "-e", scriptPath, usbDev], env);
                if (res.status == 0) {
                    foreach (line; res.output.lineSplitter) {
                        auto s = line.strip;
                        if (!s.startsWith("{")) continue;
                        auto root = parseJSON(s);
                        if (root.type != JSONType.object) continue;
                        if ("vid" in root && root["vid"].type == JSONType.string) board.vendorId = root["vid"].str.toLower;
                        if ("pid" in root && root["pid"].type == JSONType.string) board.modelId = root["pid"].str.toLower;
                        if ("vendor" in root && root["vendor"].type == JSONType.string) board.vendor = root["vendor"].str;
                        if ("product" in root && root["product"].type == JSONType.string) board.model = root["product"].str;
                        if ("serial" in root && root["serial"].type == JSONType.string) board.serial = root["serial"].str;
                        break;
                    }
                }
            } catch (Exception) {}
        }
        // Fallback FQBN defaults for non-ESP32 boards on Termux (where arduino-cli board list cannot scan Android OTG)
        if (board.fqbn.length == 0) {
            if (board.vendorId == "2341" && (board.modelId == "0043" || board.modelId == "0001")) {
                board.fqbn = "arduino:avr:uno";
            } else if (board.vendorId == "2e8a" && board.modelId == "000a") {
                board.fqbn = "rp2040:rp2040:rpipico";
            }
        }
    } else {
        try {
            auto res = execute(["udevadm", "info", "-q", "property", "-n", board.port]);
            if (res.status == 0) {
                foreach (line; res.output.lineSplitter) {
                    auto eq = line.indexOf('=');
                    if (eq <= 0) continue;
                    auto key = line[0 .. eq];
                    auto val = line[eq + 1 .. $].strip;
                    switch (key) {
                        case "ID_VENDOR_ID":    board.vendorId = val.toLower; break;
                        case "ID_MODEL_ID":     board.modelId = val.toLower; break;
                        case "ID_VENDOR_ENC":   board.vendor = decodeUdevHexEscapes(val); break;
                        case "ID_MODEL_ENC":    board.model = decodeUdevHexEscapes(val); break;
                        case "ID_VENDOR":       if (board.vendor.length == 0) board.vendor = val; break;
                        case "ID_MODEL":        if (board.model.length == 0) board.model = val; break;
                        case "ID_SERIAL_SHORT": board.serial = val; break;
                        default: break;
                    }
                }
            }
        } catch (Exception) {}

        // Live Hardware sysfs fallback when udevadm lacks /run/udev properties (guarded on DUINO_MOCK_DEV_DIR unset)
        if (board.vendorId.length == 0 && environment.get("DUINO_MOCK_DEV_DIR", "").length == 0 && board.port.length > 0) {
            string ttyName = baseName(board.port);
            string sysDevDir = buildPath("/sys/class/tty", ttyName, "device");
            foreach (relParent; ["..", "../..", "../../.."]) {
                string usbDir = buildPath(sysDevDir, relParent);
                string vidFile = buildPath(usbDir, "idVendor");
                string pidFile = buildPath(usbDir, "idProduct");
                if (exists(vidFile) && exists(pidFile)) {
                    try { board.vendorId = readText(vidFile).strip.toLower; } catch (Exception) {}
                    try { board.modelId  = readText(pidFile).strip.toLower; } catch (Exception) {}
                    string serFile = buildPath(usbDir, "serial");
                    if (board.serial.length == 0 && exists(serFile)) {
                        try { board.serial = readText(serFile).strip; } catch (Exception) {}
                    }
                    string mfgFile = buildPath(usbDir, "manufacturer");
                    if (board.vendor.length == 0 && exists(mfgFile)) {
                        try { board.vendor = readText(mfgFile).strip; } catch (Exception) {}
                    }
                    string prodFile = buildPath(usbDir, "product");
                    if (board.model.length == 0 && exists(prodFile)) {
                        try { board.model = readText(prodFile).strip; } catch (Exception) {}
                    }
                    break;
                }
            }
        }
    }

    // Populate MAC in --quick mode when USB ID_SERIAL_SHORT / sysfs serial is a MAC address (e.g. ESP32-S3/C3 303a:1001)
    if (board.mac.length == 0 && isMacAddressString(board.serial)) {
        board.mac = formatCanonicalMac(board.serial);
    }

    // Universal fallback: look up VID:PID in /usr/share/hwdata/usb.ids
    string dbVendor, dbProduct;
    lookupUsbIdsDatabase(board.vendorId, board.modelId, dbVendor, dbProduct);
    if (dbVendor.length > 0 && board.vendor.length == 0) board.vendor = dbVendor;
    if (dbProduct.length > 0) {
        board.usbDescriptor = (dbVendor.length > 0 ? dbVendor : board.vendor) ~ " " ~ dbProduct;
    } else if (board.vendor.length > 0 || board.model.length > 0) {
        board.usbDescriptor = (board.vendor ~ " " ~ board.model).strip;
    }

    // Extract silicon family if present in USB descriptor or serial MAC format
    auto descUp = board.usbDescriptor;
    foreach (mcuTag; ["ESP32-S3", "ESP32-S2", "ESP32-C3", "ESP32-C6", "ESP32-H2", "ESP32", "RP2350", "RP2040", "STM32"]) {
        if (descUp.canFind(mcuTag)) {
            board.chip = mcuTag ~ " (Generic / OEM board)";
            break;
        }
    }
    if (board.chip.length == 0) {
        board.chip = board.usbDescriptor;
    }
}

DetectedBoard[] detectBoards(bool deepProbe = true, bool showProgress = false) {
    string[] ports = listSerialPortsOnly();

    if (showProgress) {
        writefln("\n[*] Scanning USB ports, system usb.ids, and mounted drives...");
        writefln("    Found %d serial port(s).", ports.length);
        stdout.flush();
    }

    auto mounts = scanMounts();
    DetectedBoard[string] byPort;

    // 1. Read udev kernel properties FIRST (never touches or resets the serial port)
    foreach (i, p; ports) {
        DetectedBoard b;
        b.port = p;
        if (showProgress) {
            writef("  [%d/%d] Inspecting %s: reading USB descriptors... ", i + 1, ports.length, p);
            stdout.flush();
        }
        readUdevProperties(b);
        if (showProgress) {
            writeln("ok.");
            stdout.flush();
        }
        byPort[p] = b;
    }

    // 2. Query universal arduino-cli board matching table
    if (ports.length > 0) {
        queryArduinoCliBoardList(byPort);
    }

    DetectedBoard[] boards;

    foreach (i, p; ports) {
        auto b = byPort[p];

        if (showProgress) {
            writef("  [%d/%d] Probing %s: ", i + 1, ports.length, p);
            stdout.flush();
        }

        // 2. Check mounted CircuitPython / UF2 drives (universal: reads boot_out.txt & INFO_UF2.TXT)
        foreach (m; mounts) {
            if (!mountMatchesBoard(m, b)) continue;
            if (m.label == "CIRCUITPY") {
                b.runtime = "CircuitPython";
                b.mountPoint = m.mountPoint;
                auto bootOut = m.mountPoint ~ "/boot_out.txt";
                if (exists(bootOut)) {
                    foreach (line; readText(bootOut).lineSplitter) {
                        if (line.canFind("CircuitPython")) {
                            b.runtime = line.strip;
                        } else if (line.startsWith("Board ID:")) {
                            b.chip = line["Board ID:".length .. $].strip;
                        }
                    }
                }
                int pyCount = 0;
                foreach (f; dirEntries(m.mountPoint, SpanMode.shallow)) {
                    if (f.name.endsWith(".py")) pyCount++;
                }
                b.userFileCount = pyCount;
                b.hasUserFiles = pyCount > 0;
                b.requiresCountdown = true;
            } else {
                auto uf2Info = m.mountPoint ~ "/INFO_UF2.TXT";
                if (exists(uf2Info)) {
                    b.runtime = "UF2 Bootloader (" ~ m.label ~ ")";
                    b.mountPoint = m.mountPoint;
                    foreach (line; readText(uf2Info).lineSplitter) {
                        if (line.startsWith("Model:")) {
                            b.chip = line["Model:".length .. $].strip;
                        }
                    }
                }
            }
        }

        // 3. Timed non-blocking MicroPython/CircuitPython serial probe (deep probe only so --quick never opens/resets ports)
        if (deepProbe && b.runtime == "Unknown / Custom") {
            if (showProgress) {
                write("probing runtime... ");
                stdout.flush();
            }
            auto mp = probeMicroPythonSerial(b.port);
            if (mp.length > 0) {
                b.runtime = mp;
                b.hasUserFiles = true;
                b.requiresCountdown = true;
            }
        }

        // 4. Universal bootloader silicon probe (`esptool --connect-attempts 1`)
        if (deepProbe) {
            if (showProgress) {
                write("probing silicon... ");
                stdout.flush();
            }
            probeEspSilicon(b);
        }

        if (showProgress) {
            writeln("done.");
            stdout.flush();
        }

        // Prefer canonical Raspberry Pi Pico FQBN when multiple RP2040 boards share 2e8a:000a
        if (b.vendorId.toLower == "2e8a" && b.modelId.toLower == "000a" && b.model.toLower.canFind("pico")) {
            b.fqbn = "rp2040:rp2040:rpipico";
            b.chip = "Raspberry Pi Pico (RP2040)";
        }

        boards ~= b;
    }

    // 4. Standalone UF2 BOOTSEL drives (e.g., Raspberry Pi Pico in RPI-RP2 mode with no /dev/ttyACM* yet)
    foreach (m; mounts) {
        bool alreadyAttached = false;
        foreach (b; boards) {
            if (b.mountPoint == m.mountPoint) {
                alreadyAttached = true;
                break;
            }
        }
        if (alreadyAttached) continue;
        auto uf2Info = m.mountPoint ~ "/INFO_UF2.TXT";
        if (!exists(uf2Info)) continue;

        DetectedBoard b;
        b.port = "uf2:" ~ m.mountPoint;
        b.mountPoint = m.mountPoint;
        b.vendorId = m.vendorId.length > 0 ? m.vendorId : "2e8a";
        b.modelId = m.modelId.length > 0 ? m.modelId : "0003";
        b.serial = m.serial.length > 0 ? m.serial : m.label;
        b.runtime = "UF2 Bootloader (" ~ m.label ~ ")";
        b.model = m.label;
        string boardIdLine;
        try {
            foreach (line; readText(uf2Info).lineSplitter) {
                if (line.startsWith("Model:")) {
                    b.chip = line["Model:".length .. $].strip;
                } else if (line.startsWith("Board-ID:")) {
                    boardIdLine = line["Board-ID:".length .. $].strip;
                }
            }
        } catch (Exception) {}
        if (m.label == "RPI-RP2" || boardIdLine.toLower.canFind("rpi-rp2") || b.chip.toLower.canFind("rp2")) {
            b.vendor = "Raspberry Pi";
            b.model = "Pico (BOOTSEL)";
            b.chip = "Raspberry Pi Pico (RP2040 BOOTSEL)";
            b.fqbn = "rp2040:rp2040:rpipico";
        }
        // Prefer canonical Raspberry Pi Pico FQBN when multiple RP2040 boards share 2e8a:000a
        if (b.vendorId.toLower == "2e8a" && b.modelId.toLower == "000a" && b.model.toLower.canFind("pico")) {
            b.fqbn = "rp2040:rp2040:rpipico";
            b.chip = "Raspberry Pi Pico (RP2040)";
        }

        boards ~= b;
    }

    if (showProgress) {
        writeln();
        stdout.flush();
    }

    return boards;
}

JSONValue boardsToJson(DetectedBoard[] boards) {
    JSONValue[] arr;
    foreach (b; boards) {
        JSONValue obj = [
            "port": JSONValue(b.port),
            "vendorId": JSONValue(b.vendorId),
            "modelId": JSONValue(b.modelId),
            "vendor": JSONValue(b.vendor),
            "model": JSONValue(b.model),
            "serial": JSONValue(b.serial),
            "fqbn": JSONValue(b.fqbn),
            "chip": JSONValue(b.chip),
            "features": JSONValue(b.features),
            "mac": JSONValue(b.mac),
            "runtime": JSONValue(b.runtime),
            "mountPoint": JSONValue(b.mountPoint),
            "userFileCount": JSONValue(b.userFileCount),
            "hasUserFiles": JSONValue(b.hasUserFiles),
            "requiresCountdown": JSONValue(b.requiresCountdown)
        ];
        arr ~= obj;
    }
    return JSONValue(["boards": JSONValue(arr)]);
}

unittest {
    // 1. boardHardwareId precedence: MAC -> serial -> VID:PID
    DetectedBoard bEsp;
    bEsp.port = "/dev/ttyACM0";
    bEsp.vendorId = "303a";
    bEsp.modelId = "1001";
    bEsp.serial = "3C0F02DFEA90";
    bEsp.mac = "02:00:00:00:00:01";
    assert(boardHardwareId(bEsp) == "02:00:00:00:00:01");

    DetectedBoard bUno;
    bUno.port = "/dev/ttyACM1";
    bUno.vendorId = "2341";
    bUno.modelId = "0043";
    bUno.serial = "00112233445566778899";
    assert(boardHardwareId(bUno) == "00112233445566778899");

    DetectedBoard bRaw;
    bRaw.port = "/dev/ttyUSB0";
    bRaw.vendorId = "1a86";
    bRaw.modelId = "7523";
    assert(boardHardwareId(bRaw) == "1a86:7523");

    // 2. resolveBoardForLock
    assert(!resolveBoardForLock([], "").ok);
    assert(resolveBoardForLock([bEsp], "").ok);
    assert(!resolveBoardForLock([bEsp, bUno], "").ok);
    assert(resolveBoardForLock([bEsp, bUno], "/dev/ttyACM1").board.serial == bUno.serial);
    assert(resolveBoardForLock([bEsp, bUno], "ttyACM0").board.mac == bEsp.mac);
    assert(resolveBoardForLock([bEsp, bUno], "02:00:00:00:00:01").board.port == "/dev/ttyACM0");
    assert(resolveBoardForLock([bEsp, bUno], "3C-0F-02-DF-EA-90").board.port == "/dev/ttyACM0");
    assert(resolveBoardForLock([bEsp, bUno], "3c0f02dfea90").board.port == "/dev/ttyACM0");
    assert(resolveBoardForLock([bEsp, bUno], "00112233445566778899").board.port == "/dev/ttyACM1");
    assert(!resolveBoardForLock([bEsp, bUno], "deadbeef").ok);

    // 3. verifyFlashTarget
    auto noBrd = verifyFlashTarget("02:00:00:00:00:01", "esp32:esp32:esp32s3", []);
    assert(!noBrd.ok && noBrd.stage == "detect");
    assert(noBrd.expectedHardwareId == "02:00:00:00:00:01");
    assert(noBrd.detectedHardwareId == "");

    auto anyPass = verifyFlashTarget("", "esp32:esp32:esp32s3:CDCOnBoot=cdc", [bEsp]);
    assert(anyPass.ok);
    assert(anyPass.expectedHardwareId == "any");
    assert(anyPass.matchedBoard.fqbn == "esp32:esp32:esp32s3:CDCOnBoot=cdc");

    DetectedBoard bEspMoved = bEsp;
    bEspMoved.port = "/dev/ttyACM2";
    bEspMoved.fqbn = "esp32:esp32:esp32_family";
    auto movedOk = verifyFlashTarget("3C-0F-02-DF-EA-90", "esp32:esp32:esp32s3:CDCOnBoot=cdc", [bUno, bEspMoved]);
    assert(movedOk.ok);
    assert(movedOk.matchedBoard.port == "/dev/ttyACM2");
    assert(movedOk.matchedBoard.fqbn == "esp32:esp32:esp32s3:CDCOnBoot=cdc");

    DetectedBoard bConcrete = bEspMoved;
    bConcrete.fqbn = "esp32:esp32:esp32s3";
    auto familyIgnored = verifyFlashTarget("any", "esp32:esp32:esp32_family", [bConcrete]);
    assert(familyIgnored.ok);
    assert(familyIgnored.matchedBoard.fqbn == "esp32:esp32:esp32s3");

    auto mismatch1 = verifyFlashTarget("aa:bb:cc:dd:ee:ff", "esp32:esp32:esp32s3", [bEsp]);
    assert(!mismatch1.ok && mismatch1.stage == "verify");
    assert(mismatch1.expectedHardwareId == "aa:bb:cc:dd:ee:ff");
    assert(mismatch1.detectedHardwareId == "02:00:00:00:00:01");

    auto mismatch2 = verifyFlashTarget("aa:bb:cc:dd:ee:ff", "esp32:esp32:esp32s3", [bEsp, bUno]);
    assert(!mismatch2.ok && mismatch2.stage == "verify");
    assert(mismatch2.detectedHardwareId.canFind("02:00:00:00:00:01"));
    assert(mismatch2.detectedHardwareId.canFind("00112233445566778899"));

    // 4. findArduinoCli priority (DUINO_ARDUINO_CLI > PATH)
    import core.sys.posix.sys.stat : chmod;
    auto td = buildPath(tempDir(), "duino_detect_test");
    if (exists(td)) rmdirRecurse(td);
    mkdirRecurse(td);
    scope(exit) { if (exists(td)) rmdirRecurse(td); }

    auto envScript = buildPath(td, "env-cli");
    auto pathScript = buildPath(td, "arduino-cli");
    writeFile(envScript, "#!/bin/sh\nexit 0\n");
    writeFile(pathScript, "#!/bin/sh\nexit 0\n");
    chmod(envScript.toStringz, octal!755);
    chmod(pathScript.toStringz, octal!755);

    auto prevEnv = environment.get("DUINO_ARDUINO_CLI", "");
    auto prevPath = environment.get("PATH", "");
    scope(exit) {
        if (prevEnv.length > 0) environment["DUINO_ARDUINO_CLI"] = prevEnv;
        else environment.remove("DUINO_ARDUINO_CLI");
        environment["PATH"] = prevPath;
    }

    environment["PATH"] = td ~ ":" ~ prevPath;
    environment.remove("DUINO_ARDUINO_CLI");
    assert(findArduinoCli() == pathScript);

    environment["DUINO_ARDUINO_CLI"] = envScript;
    assert(findArduinoCli() == envScript);

    // 5. isMacAddressString & searchBoardCatalog missing arduino-cli guard
    assert(isMacAddressString("02:00:00:00:00:01"));
    assert(isMacAddressString("3C-0F-02-DF-EA-90"));
    assert(isMacAddressString("3c0f02dfea90"));
    assert(!isMacAddressString("1a86:7523"));
    assert(!isMacAddressString("00112233445566778899"));

    environment["DUINO_ARDUINO_CLI"] = buildPath(td, "nonexistent-arduino-cli");
    assert(searchBoardCatalog("uno").length == 0);

    // 6. Empty DetectedBoard hardware ID must return "" (never ":") and never match locked ID
    DetectedBoard bEmpty;
    bEmpty.port = "/dev/ttyACM0";
    assert(boardHardwareId(bEmpty) == "");
    assert(!boardMatchesHardwareId(bEmpty, "02:00:00:00:00:01"));
    assert(!boardMatchesHardwareId(bEmpty, ":"));
    assert(boardMatchesHardwareId(bEmpty, "any"));

    // 7. verifyFlashTarget & formatDetectedHardwareIds with empty-ID USB tty
    assert(formatDetectedHardwareIds([]) == "");
    assert(formatDetectedHardwareIds([bEmpty]) == "");
    assert(formatDetectedHardwareIds([bEmpty, bUno]) == "00112233445566778899");

    auto emptyMismatch2 = verifyFlashTarget("aa:bb:cc:dd:ee:ff", "esp32:esp32:esp32s3", [bEmpty, bUno]);
    assert(!emptyMismatch2.ok && emptyMismatch2.stage == "verify");
    assert(emptyMismatch2.detectedHardwareId == "00112233445566778899");
    assert(emptyMismatch2.error.canFind("detected 00112233445566778899."));

    auto emptyMismatch1 = verifyFlashTarget("aa:bb:cc:dd:ee:ff", "esp32:esp32:esp32s3", [bEmpty]);
    assert(!emptyMismatch1.ok && emptyMismatch1.stage == "verify");
    assert(emptyMismatch1.detectedHardwareId == "");
    assert(emptyMismatch1.error.canFind("unknown USB device (no VID/PID/serial)"));
}

