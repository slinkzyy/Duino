module project;

public import detect : boardHardwareId;
import detect : DetectedBoard;
import std.algorithm : canFind, endsWith, sort, startsWith;
import std.conv : to;
import std.file : dirEntries, exists, isDir, isFile, mkdirRecurse, readText, remove, rmdirRecurse, SpanMode, tempDir, thisExePath, writeFile = write;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : absolutePath, baseName, buildNormalizedPath, buildPath, dirName;
import std.process : environment;
import std.stdio : writefln, writeln;
import std.string : indexOf, lineSplitter, replace, split, strip, toLower;

enum ConfigFormat {
    none,
    sdl,
    json,
    inline
}

string formatConfigLabel(ConfigFormat fmt) {
    final switch (fmt) {
        case ConfigFormat.none:   return "none";
        case ConfigFormat.sdl:    return "duino.sdl";
        case ConfigFormat.json:   return "duino.json";
        case ConfigFormat.inline: return "inline @duino:";
    }
}

string normalizeHardwareId(string hw) {
    auto s = hw.strip;
    if (s.length == 0 || s.toLower == "any") return "any";
    return s;
}

// --- 4-Category Library Taxonomy ---

enum LibraryCategory : string {
    sensors        = "Sensors",
    physicalOutput = "Physical Output",
    display        = "Display",
    communication  = "Communication"
}

static immutable string[4] canonicalLibraryCategories = [
    LibraryCategory.sensors,
    LibraryCategory.physicalOutput,
    LibraryCategory.display,
    LibraryCategory.communication
];

string classifyLibraryCategory(string name, string description = "", string rawCategory = "") {
    auto combined = (name ~ " " ~ description ~ " " ~ rawCategory).toLower;

    // 1. Display
    if (combined.canFind("ssd1306") || combined.canFind("sh1106") ||
        combined.canFind("liquidcrystal") || combined.canFind("st7735") ||
        combined.canFind("st7789") || combined.canFind("ili9341") ||
        combined.canFind("md_parola") || combined.canFind("ledcontrol") ||
        combined.canFind("max7219") || combined.canFind("u8g2") ||
        combined.canFind("tft") || combined.canFind("oled") ||
        combined.canFind("lcd") || combined.canFind("display") ||
        combined.canFind("matrix") || combined.canFind("epaper") ||
        combined.canFind("e-ink") || combined.canFind("screen") ||
        combined.canFind("gfx")) {
        return LibraryCategory.display;
    }

    // 2. Physical Output
    if (combined.canFind("servo") || combined.canFind("neopixel") ||
        combined.canFind("fastled") || combined.canFind("ws2812") ||
        combined.canFind("stepper") || combined.canFind("accelstepper") ||
        combined.canFind("buzzer") || combined.canFind("melody") ||
        combined.canFind("tone") || combined.canFind("motor") ||
        combined.canFind("actuator") || combined.canFind("relay") ||
        combined.canFind("pwm") || combined.canFind("led strip")) {
        return LibraryCategory.physicalOutput;
    }

    // 3. Sensors
    if (combined.canFind("dht") || combined.canFind("bme280") ||
        combined.canFind("bmp280") || combined.canFind("bme680") ||
        combined.canFind("dallastemperature") || combined.canFind("ds18b20") ||
        combined.canFind("mpu6050") || combined.canFind("imu") ||
        combined.canFind("vl53l") || combined.canFind("ina219") ||
        combined.canFind("aht") || combined.canFind("sht3") ||
        combined.canFind("ads1115") || combined.canFind("hx711") ||
        combined.canFind("ultrasonic") || combined.canFind("hc-sr04") ||
        combined.canFind("temperature") || combined.canFind("humidity") ||
        combined.canFind("accelerometer") || combined.canFind("gyro") ||
        combined.canFind("barometer") || combined.canFind("pressure") ||
        combined.canFind("sensor")) {
        return LibraryCategory.sensors;
    }

    // 4. Communication (and default fallback for protocol/data/network libraries)
    return LibraryCategory.communication;
}

string duinoRootDir() {
    auto envRoot = environment.get("DUINO_HOME", "");
    if (envRoot.length > 0 && exists(buildPath(envRoot, "runtime", "duino.d"))) {
        return envRoot;
    }
    try {
        auto exeDir = dirName(thisExePath());
        auto parentDir = dirName(exeDir);
        if (exists(buildPath(parentDir, "runtime", "duino.d"))) {
            return parentDir;
        }
        if (exists(buildPath(exeDir, "runtime", "duino.d"))) {
            return exeDir;
        }
    } catch (Exception) {}
    if (exists("/usr/share/duino/runtime/duino.d")) {
        return "/usr/share/duino";
    }
    auto homeDir = environment.get("HOME", "").strip;
    if (homeDir.length > 0 && exists(buildPath(homeDir, "Projects", "Duino", "runtime", "duino.d"))) {
        return buildPath(homeDir, "Projects", "Duino");
    }
    return ".";
}

struct GitLibSpec {
    string url;
    string tag;
}

struct TargetProfile {
    string name;
    string boardName;
    string fqbn;
    string hardwareId = "any";
    string port = "auto";
    uint baud = 0;
}

struct DuinoProject {
    bool loaded;
    string name;
    string boardName;
    string fqbn;
    string hardwareId = "any"; // MAC address (ESP) or USB Serial number (AVR/Pico/etc.)
    string port = "auto";
    string sourceFile = "source/sketch.d";
    uint baud = 115200;
    string[string] libs;       // name -> version (registry)
    GitLibSpec[string] gitLibs; // name -> {url, tag} (git repository)
    string[string] pathLibs;   // name -> relative/absolute path (local folder)
    TargetProfile[string] targets; // named target profiles (`target "sender" { ... }`)
    string activeTarget;
    ConfigFormat configFormat = ConfigFormat.none;
    string configPath;
}

bool applyTargetProfile(ref DuinoProject proj, string targetName) {
    string key = targetName.strip;
    if (key.length == 0) return true;
    foreach (k, prof; proj.targets) {
        if (k.toLower == key.toLower) {
            proj.activeTarget = k;
            if (prof.boardName.length > 0) proj.boardName = prof.boardName;
            if (prof.fqbn.length > 0) proj.fqbn = prof.fqbn;
            if (prof.hardwareId.length > 0) proj.hardwareId = normalizeHardwareId(prof.hardwareId);
            if (prof.port.length > 0) proj.port = prof.port;
            if (prof.baud > 0) proj.baud = prof.baud;
            return true;
        }
    }
    return false;
}

string[] extractAllQuoted(string line) {
    string[] outVals;
    size_t i = 0;
    while (i < line.length) {
        if (line[i] == '"') {
            i++;
            size_t start = i;
            while (i < line.length && line[i] != '"') {
                if (line[i] == '\\' && i + 1 < line.length) i++;
                i++;
            }
            outVals ~= line[start .. i];
            if (i < line.length && line[i] == '"') i++;
        } else {
            i++;
        }
    }
    return outVals;
}

bool isProjectLocked(DuinoProject proj) {
    auto hw = proj.hardwareId.strip.toLower;
    return hw.length > 0 && hw != "any";
}

string extractQuoted(string line) {
    auto first = line.indexOf('"');
    if (first < 0) return "";
    auto rest = line[first + 1 .. $];
    auto second = rest.indexOf('"');
    if (second < 0) return "";
    return rest[0 .. second];
}

private struct InlineKeySpan {
    string key;
    string val;
    size_t start;
    size_t end;
}

private InlineKeySpan[] parseInlinePairs(string bodyPart) {
    InlineKeySpan[] spans;
    size_t i = 0;
    while (i < bodyPart.length) {
        while (i < bodyPart.length && (bodyPart[i] == ' ' || bodyPart[i] == '\t' || bodyPart[i] == ',')) {
            i++;
        }
        if (i >= bodyPart.length) break;

        size_t keyStart = i;
        while (i < bodyPart.length && bodyPart[i] != '=' && bodyPart[i] != ' ' && bodyPart[i] != '\t' && bodyPart[i] != ',') {
            i++;
        }
        string key = bodyPart[keyStart .. i].strip;
        if (key.length == 0) break;

        while (i < bodyPart.length && (bodyPart[i] == ' ' || bodyPart[i] == '\t')) {
            i++;
        }
        if (i >= bodyPart.length || bodyPart[i] != '=') {
            continue;
        }
        i++; // skip '='
        while (i < bodyPart.length && (bodyPart[i] == ' ' || bodyPart[i] == '\t')) {
            i++;
        }
        if (i >= bodyPart.length) break;

        string val;
        if (bodyPart[i] == '"' || bodyPart[i] == '\'') {
            char q = bodyPart[i];
            i++;
            size_t valStart = i;
            while (i < bodyPart.length && bodyPart[i] != q) {
                if (bodyPart[i] == '\\' && i + 1 < bodyPart.length) i++;
                i++;
            }
            val = bodyPart[valStart .. i];
            if (i < bodyPart.length && bodyPart[i] == q) i++;
        } else {
            size_t valStart = i;
            while (i < bodyPart.length && bodyPart[i] != ' ' && bodyPart[i] != '\t' && bodyPart[i] != ',') {
                i++;
            }
            val = bodyPart[valStart .. i];
        }
        spans ~= InlineKeySpan(key.toLower, val, keyStart, i);
    }
    return spans;
}

private struct DLexerState {
    bool inBlockComment;
    int nestedCommentDepth;
    bool inDoubleString;
    bool inWysiwygQuote;
    bool inBacktick;
    bool inDelimitedString;
    char delimOpen;
    char delimClose;
    int delimDepth;
    string delimIdent;
    bool inTokenString;
    int tokenBraceDepth;
}

private bool isDIdentChar(char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
           (c >= '0' && c <= '9') || c == '_';
}

private bool isDIdentStart(char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
}

private ptrdiff_t findAsciiTagInsensitive(string haystack, string lowerNeedle) {
    if (lowerNeedle.length == 0 || haystack.length < lowerNeedle.length) return -1;
    size_t limit = haystack.length - lowerNeedle.length;
    for (size_t i = 0; i <= limit; i++) {
        bool match = true;
        foreach (j; 0 .. lowerNeedle.length) {
            char c = haystack[i + j];
            if (c >= 'A' && c <= 'Z') c = cast(char)(c + ('a' - 'A'));
            if (c != lowerNeedle[j]) {
                match = false;
                break;
            }
        }
        if (match) return cast(ptrdiff_t)i;
    }
    return -1;
}

private bool extractInlineDirective(string line, ref DLexerState state, out string prefix, out string bodyPart, out string suffix) {
    bool found = false;
    size_t i = 0;

    void checkSegment(size_t segStart, size_t segEnd, bool hasCloseSuffix) {
        if (found) return;
        auto seg = line[segStart .. segEnd];
        auto tagPos = findAsciiTagInsensitive(seg, "@duino:");
        if (tagPos < 0) return;

        size_t bodyStart = segStart + cast(size_t)tagPos + "@duino:".length;
        prefix = line[0 .. bodyStart];
        bodyPart = line[bodyStart .. segEnd];
        suffix = hasCloseSuffix ? line[segEnd .. $] : "";
        found = true;
    }

    while (i < line.length) {
        if (state.inBlockComment) {
            size_t segStart = i;
            auto closeRel = line[i .. $].indexOf("*/");
            if (closeRel >= 0) {
                size_t closeIdx = i + cast(size_t)closeRel;
                if (!state.inTokenString) checkSegment(segStart, closeIdx, true);
                state.inBlockComment = false;
                i = closeIdx + 2;
            } else {
                if (!state.inTokenString) checkSegment(segStart, line.length, false);
                i = line.length;
            }
            continue;
        }

        if (state.nestedCommentDepth > 0) {
            while (i < line.length) {
                if (line[i] == '/' && i + 1 < line.length && line[i + 1] == '+') {
                    state.nestedCommentDepth++;
                    i += 2;
                } else if (line[i] == '+' && i + 1 < line.length && line[i + 1] == '/') {
                    state.nestedCommentDepth--;
                    i += 2;
                    if (state.nestedCommentDepth == 0) break;
                } else {
                    i++;
                }
            }
            continue;
        }

        if (state.inDoubleString) {
            while (i < line.length) {
                if (line[i] == '\\' && i + 1 < line.length) {
                    i += 2;
                } else if (line[i] == '"') {
                    state.inDoubleString = false;
                    i++;
                    break;
                } else {
                    i++;
                }
            }
            continue;
        }

        if (state.inWysiwygQuote) {
            while (i < line.length) {
                if (line[i] == '"') {
                    state.inWysiwygQuote = false;
                    i++;
                    break;
                }
                i++;
            }
            continue;
        }

        if (state.inBacktick) {
            while (i < line.length) {
                if (line[i] == '`') {
                    state.inBacktick = false;
                    i++;
                    break;
                }
                i++;
            }
            continue;
        }

        if (state.inDelimitedString) {
            if (state.delimIdent.length > 0) {
                if (i == 0 && line.length >= state.delimIdent.length + 1 &&
                    line[0 .. state.delimIdent.length] == state.delimIdent &&
                    line[state.delimIdent.length] == '"') {
                    i = state.delimIdent.length + 1;
                    state.inDelimitedString = false;
                    state.delimIdent = "";
                } else {
                    i = line.length;
                }
            } else if (state.delimDepth > 0) {
                while (i < line.length) {
                    char ch = line[i];
                    if (ch == state.delimOpen) {
                        state.delimDepth++;
                        i++;
                    } else if (ch == state.delimClose) {
                        state.delimDepth--;
                        i++;
                        if (state.delimDepth == 0) {
                            if (i < line.length && line[i] == '"') {
                                state.inDelimitedString = false;
                                i++;
                                break;
                            }
                            state.delimDepth = 1;
                        }
                    } else {
                        i++;
                    }
                }
            } else {
                while (i < line.length) {
                    if (line[i] == state.delimClose && i + 1 < line.length && line[i + 1] == '"') {
                        state.inDelimitedString = false;
                        i += 2;
                        break;
                    }
                    i++;
                }
            }
            continue;
        }

        char c = line[i];
        bool prevIsIdent = i > 0 && isDIdentChar(line[i - 1]);

        if (!prevIsIdent && c == 'r' && i + 1 < line.length && line[i + 1] == '"') {
            state.inWysiwygQuote = true;
            i += 2;
        } else if (!prevIsIdent && c == 'q' && i + 1 < line.length && line[i + 1] == '{') {
            if (!state.inTokenString) {
                state.inTokenString = true;
                state.tokenBraceDepth = 1;
            } else {
                state.tokenBraceDepth++;
            }
            i += 2;
        } else if (!prevIsIdent && c == 'q' && i + 1 < line.length && line[i + 1] == '"') {
            i += 2;
            if (i < line.length) {
                char d = line[i];
                if (d == '(' || d == '[' || d == '{' || d == '<') {
                    state.inDelimitedString = true;
                    state.delimOpen = d;
                    state.delimClose = d == '(' ? ')' : (d == '[' ? ']' : (d == '{' ? '}' : '>'));
                    state.delimDepth = 1;
                    state.delimIdent = "";
                    i++;
                } else if (isDIdentStart(d)) {
                    size_t identStart = i;
                    while (i < line.length && isDIdentChar(line[i])) {
                        i++;
                    }
                    state.inDelimitedString = true;
                    state.delimIdent = line[identStart .. i];
                    state.delimDepth = 0;
                    i = line.length;
                } else if (d != ' ' && d != '\t') {
                    state.inDelimitedString = true;
                    state.delimOpen = d;
                    state.delimClose = d;
                    state.delimDepth = 0;
                    state.delimIdent = "";
                    i++;
                }
            }
        } else if (c == '"') {
            state.inDoubleString = true;
            i++;
        } else if (c == '`') {
            state.inBacktick = true;
            i++;
        } else if (c == '\'') {
            i++;
            while (i < line.length) {
                if (line[i] == '\\' && i + 1 < line.length) {
                    i += 2;
                } else if (line[i] == '\'') {
                    i++;
                    break;
                } else {
                    i++;
                }
            }
        } else if (c == '/' && i + 1 < line.length && line[i + 1] == '/') {
            if (!state.inTokenString) checkSegment(i, line.length, false);
            break;
        } else if (c == '/' && i + 1 < line.length && line[i + 1] == '*') {
            state.inBlockComment = true;
            i += 2;
        } else if (c == '/' && i + 1 < line.length && line[i + 1] == '+') {
            state.nestedCommentDepth = 1;
            i += 2;
        } else if (state.inTokenString && c == '{') {
            state.tokenBraceDepth++;
            i++;
        } else if (state.inTokenString && c == '}') {
            state.tokenBraceDepth--;
            i++;
            if (state.tokenBraceDepth <= 0) {
                state.inTokenString = false;
                state.tokenBraceDepth = 0;
            }
        } else {
            i++;
        }
    }

    return found;
}

private void applyBoardAlias(ref DuinoProject proj, string val) {
    if (val.length == 0) return;
    if (val.canFind(":")) {
        if (proj.fqbn.length == 0) proj.fqbn = val;
        if (proj.boardName.length == 0) proj.boardName = val;
    } else {
        if (proj.boardName.length == 0) proj.boardName = val;
    }
}

private DuinoProject loadSdlProject(string dir, string sdlPath) {
    DuinoProject proj;
    proj.loaded = true;
    proj.configFormat = ConfigFormat.sdl;
    proj.configPath = "duino.sdl";

    string currentTargetBlock = "";
    foreach (rawLine; readText(sdlPath).lineSplitter) {
        auto line = rawLine.strip;
        if (line.length == 0 || line.startsWith("//") || line.startsWith("#")) continue;

        if (currentTargetBlock.length > 0) {
            if (line == "}" || line.endsWith("}")) {
                currentTargetBlock = "";
                continue;
            }
            auto tp = currentTargetBlock in proj.targets;
            if (tp !is null) {
                if (line.startsWith("board_name ")) tp.boardName = extractQuoted(line);
                else if (line.startsWith("board ")) {
                    auto bv = extractQuoted(line);
                    if (bv.canFind(":")) tp.fqbn = bv;
                    else tp.boardName = bv;
                } else if (line.startsWith("fqbn ")) tp.fqbn = extractQuoted(line);
                else if (line.startsWith("hardware_id ")) tp.hardwareId = normalizeHardwareId(extractQuoted(line));
                else if (line.startsWith("port ")) tp.port = extractQuoted(line);
                else if (line.startsWith("baud ")) {
                    auto rb = line["baud ".length .. $].strip;
                    if (rb.startsWith("\"")) rb = extractQuoted(line);
                    try { tp.baud = rb.to!uint; } catch (Exception) {}
                }
            }
            continue;
        }

        if (line.startsWith("target ")) {
            string tName = extractQuoted(line);
            if (tName.length > 0) {
                TargetProfile prof;
                prof.name = tName;
                proj.targets[tName] = prof;
                if (line.canFind("{") && !line.canFind("}")) {
                    currentTargetBlock = tName;
                }
            }
            continue;
        }

        if (line.startsWith("name ")) {
            proj.name = extractQuoted(line);
        } else if (line.startsWith("board_name ")) {
            proj.boardName = extractQuoted(line);
        } else if (line.startsWith("board ")) {
            applyBoardAlias(proj, extractQuoted(line));
        } else if (line.startsWith("fqbn ")) {
            proj.fqbn = extractQuoted(line);
        } else if (line.startsWith("hardware_id ")) {
            proj.hardwareId = extractQuoted(line);
        } else if (line.startsWith("port ")) {
            proj.port = extractQuoted(line);
        } else if (line.startsWith("source ")) {
            proj.sourceFile = extractQuoted(line);
        } else if (line.startsWith("baud ")) {
            auto rawBaud = line["baud ".length .. $].strip;
            if (rawBaud.startsWith("\"")) rawBaud = extractQuoted(line);
            try {
                uint parsed = rawBaud.to!uint;
                if (parsed > 0) proj.baud = parsed;
            } catch (Exception) {}
        } else if (line.startsWith("lib_git ")) {
            auto q = extractAllQuoted(line);
            if (q.length >= 2 && q[0].length > 0 && q[1].length > 0) {
                string tag = q.length >= 3 ? q[2] : "";
                auto hashIdx = q[1].indexOf('#');
                if (hashIdx > 0 && tag.length == 0) {
                    proj.gitLibs[q[0]] = GitLibSpec(q[1][0 .. hashIdx], q[1][hashIdx + 1 .. $]);
                } else {
                    proj.gitLibs[q[0]] = GitLibSpec(q[1], tag);
                }
            } else if (q.length == 1 && q[0].length > 0) {
                string raw = q[0];
                string tag;
                auto hashIdx = raw.indexOf('#');
                if (hashIdx > 0) {
                    tag = raw[hashIdx + 1 .. $];
                    raw = raw[0 .. hashIdx];
                }
                string nameGuess = baseName(raw);
                if (nameGuess.endsWith(".git")) nameGuess = nameGuess[0 .. $ - 4];
                if (nameGuess.length == 0) nameGuess = "git_lib";
                proj.gitLibs[nameGuess] = GitLibSpec(raw, tag);
            }
        } else if (line.startsWith("lib_path ")) {
            auto q = extractAllQuoted(line);
            if (q.length >= 2 && q[0].length > 0 && q[1].length > 0) {
                proj.pathLibs[q[0]] = q[1];
            } else if (q.length == 1 && q[0].length > 0) {
                string p = q[0];
                string nameGuess = baseName(buildNormalizedPath(p));
                if (nameGuess.length == 0) nameGuess = "local_lib";
                proj.pathLibs[nameGuess] = p;
            }
        } else if (line.startsWith("lib ")) {
            auto q = extractAllQuoted(line);
            if (q.length >= 1 && q[0].length > 0) {
                string libName = q[0];
                string libVer = q.length >= 2 ? q[1] : "";
                auto atIdx = libName.indexOf('@');
                if (atIdx > 0 && libVer.length == 0) {
                    libVer = libName[atIdx + 1 .. $];
                    libName = libName[0 .. atIdx];
                }
                proj.libs[libName] = libVer;
            }
        }
    }

    if (proj.name.length == 0) proj.name = baseName(buildNormalizedPath(absolutePath(dir)));
    proj.hardwareId = normalizeHardwareId(proj.hardwareId);
    if (proj.port.strip.length == 0) proj.port = "auto";
    if (proj.sourceFile.strip.length == 0) proj.sourceFile = "source/sketch.d";
    return proj;
}

private DuinoProject loadJsonProject(string dir, string jsonPath) {
    DuinoProject proj;
    try {
        auto root = parseJSON(readText(jsonPath));
        if (root.type != JSONType.object) return proj;

        proj.loaded = true;
        proj.configFormat = ConfigFormat.json;
        proj.configPath = "duino.json";

        if ("name" in root && root["name"].type == JSONType.string) {
            proj.name = root["name"].str;
        }
        if ("board_name" in root && root["board_name"].type == JSONType.string) {
            proj.boardName = root["board_name"].str;
        }
        if ("fqbn" in root && root["fqbn"].type == JSONType.string) {
            proj.fqbn = root["fqbn"].str;
        }
        if ("board" in root && root["board"].type == JSONType.string) {
            applyBoardAlias(proj, root["board"].str);
        }
        if ("hardware_id" in root && root["hardware_id"].type == JSONType.string) {
            proj.hardwareId = root["hardware_id"].str;
        }
        if ("port" in root && root["port"].type == JSONType.string) {
            proj.port = root["port"].str;
        }
        if ("source" in root && root["source"].type == JSONType.string) {
            proj.sourceFile = root["source"].str;
        }
        if ("baud" in root) {
            auto bVal = root["baud"];
            if (bVal.type == JSONType.integer && bVal.integer > 0) {
                proj.baud = cast(uint)bVal.integer;
            } else if (bVal.type == JSONType.uinteger && bVal.uinteger > 0) {
                proj.baud = cast(uint)bVal.uinteger;
            } else if (bVal.type == JSONType.string) {
                try {
                    uint parsed = bVal.str.strip.to!uint;
                    if (parsed > 0) proj.baud = parsed;
                } catch (Exception) {}
            }
        }
        if ("libs" in root && root["libs"].type == JSONType.object) {
            foreach (k, v; root["libs"].object) {
                if (v.type == JSONType.string) {
                    proj.libs[k] = v.str;
                } else if (v.type == JSONType.object) {
                    if ("git" in v && v["git"].type == JSONType.string) {
                        string tag = ("tag" in v && v["tag"].type == JSONType.string) ? v["tag"].str :
                                     (("branch" in v && v["branch"].type == JSONType.string) ? v["branch"].str : "");
                        proj.gitLibs[k] = GitLibSpec(v["git"].str, tag);
                    } else if ("path" in v && v["path"].type == JSONType.string) {
                        proj.pathLibs[k] = v["path"].str;
                    } else if ("version" in v && v["version"].type == JSONType.string) {
                        proj.libs[k] = v["version"].str;
                    }
                }
            }
        }
        foreach (gitKey; ["lib_git", "git_libs"]) {
            if (gitKey in root && root[gitKey].type == JSONType.object) {
                foreach (k, v; root[gitKey].object) {
                    if (v.type == JSONType.string) {
                        auto raw = v.str;
                        auto hashIdx = raw.indexOf('#');
                        if (hashIdx > 0) {
                            proj.gitLibs[k] = GitLibSpec(raw[0 .. hashIdx], raw[hashIdx + 1 .. $]);
                        } else {
                            proj.gitLibs[k] = GitLibSpec(raw, "");
                        }
                    } else if (v.type == JSONType.object && "url" in v && v["url"].type == JSONType.string) {
                        string tag = ("tag" in v && v["tag"].type == JSONType.string) ? v["tag"].str :
                                     (("branch" in v && v["branch"].type == JSONType.string) ? v["branch"].str : "");
                        proj.gitLibs[k] = GitLibSpec(v["url"].str, tag);
                    }
                }
            }
        }
        foreach (pathKey; ["lib_path", "path_libs"]) {
            if (pathKey in root && root[pathKey].type == JSONType.object) {
                foreach (k, v; root[pathKey].object) {
                    if (v.type == JSONType.string) {
                        proj.pathLibs[k] = v.str;
                    }
                }
            }
        }
        if ("targets" in root && root["targets"].type == JSONType.object) {
            foreach (tName, tVal; root["targets"].object) {
                if (tVal.type != JSONType.object) continue;
                TargetProfile prof;
                prof.name = tName;
                if ("board_name" in tVal && tVal["board_name"].type == JSONType.string) prof.boardName = tVal["board_name"].str;
                if ("fqbn" in tVal && tVal["fqbn"].type == JSONType.string) prof.fqbn = tVal["fqbn"].str;
                if ("hardware_id" in tVal && tVal["hardware_id"].type == JSONType.string) prof.hardwareId = normalizeHardwareId(tVal["hardware_id"].str);
                if ("port" in tVal && tVal["port"].type == JSONType.string) prof.port = tVal["port"].str;
                if ("baud" in tVal && tVal["baud"].type == JSONType.integer) prof.baud = cast(uint)tVal["baud"].integer;
                proj.targets[tName] = prof;
            }
        }

        if (proj.name.length == 0) proj.name = baseName(buildNormalizedPath(absolutePath(dir)));
        proj.hardwareId = normalizeHardwareId(proj.hardwareId);
        if (proj.port.strip.length == 0) proj.port = "auto";
        if (proj.sourceFile.strip.length == 0) proj.sourceFile = "source/sketch.d";
    } catch (Exception) {
        return DuinoProject.init;
    }
    return proj;
}

private string[] inlineCandidateFiles(string dir) {
    string[] candidates;
    bool[string] seen;
    void addIfExists(string rel) {
        if (rel in seen) return;
        auto full = buildPath(dir, rel);
        if (exists(full) && isFile(full)) {
            seen[rel] = true;
            candidates ~= rel;
        }
    }

    addIfExists("source/sketch.d");
    addIfExists("source/app.d");
    addIfExists("sketch.d");
    addIfExists("app.d");

    string srcDir = buildPath(dir, "source");
    if (exists(srcDir) && isDir(srcDir)) {
        string[] extraSrc;
        foreach (entry; dirEntries(srcDir, SpanMode.shallow)) {
            if (entry.isFile && entry.name.endsWith(".d")) {
                extraSrc ~= buildPath("source", baseName(entry.name));
            }
        }
        extraSrc.sort();
        foreach (rel; extraSrc) addIfExists(rel);
    }

    if (exists(dir) && isDir(dir)) {
        string[] extraRoot;
        foreach (entry; dirEntries(dir, SpanMode.shallow)) {
            if (entry.isFile && entry.name.endsWith(".d")) {
                extraRoot ~= baseName(entry.name);
            }
        }
        extraRoot.sort();
        foreach (rel; extraRoot) addIfExists(rel);
    }

    return candidates;
}

private DuinoProject loadInlineProject(string dir, string relPath) {
    DuinoProject proj;
    string fullPath = buildPath(dir, relPath);
    if (!exists(fullPath) || !isFile(fullPath)) return proj;

    bool foundDirective = false;
    DLexerState lexState;
    string explicitSource = "";
    string explicitBoardAlias = "";

    foreach (rawLine; readText(fullPath).lineSplitter) {
        string prefix, bodyPart, suffix;
        if (!extractInlineDirective(rawLine, lexState, prefix, bodyPart, suffix)) {
            continue;
        }
        foundDirective = true;
        foreach (pair; parseInlinePairs(bodyPart)) {
            switch (pair.key) {
                case "name":        proj.name = pair.val; break;
                case "board_name":  proj.boardName = pair.val; break;
                case "board":       explicitBoardAlias = pair.val; break;
                case "fqbn":        proj.fqbn = pair.val; break;
                case "hardware_id": proj.hardwareId = pair.val; break;
                case "port":        proj.port = pair.val; break;
                case "source":      explicitSource = pair.val; break;
                case "baud":
                    try {
                        uint parsed = pair.val.strip.to!uint;
                        if (parsed > 0) proj.baud = parsed;
                    } catch (Exception) {}
                    break;
                case "lib":
                    auto atIdx = pair.val.indexOf('@');
                    if (atIdx > 0) {
                        proj.libs[pair.val[0 .. atIdx]] = pair.val[atIdx + 1 .. $];
                    } else if (pair.val.length > 0) {
                        proj.libs[pair.val] = "";
                    }
                    break;
                case "lib_git":
                    if (pair.val.length > 0) {
                        string raw = pair.val;
                        string name;
                        string url = raw;
                        string tag;
                        auto eqIdx = raw.indexOf('@');
                        // Allow `Name@https://...#tag` or `https://...#tag`
                        if (eqIdx > 0 && !raw[0 .. eqIdx].canFind("://") && !raw[0 .. eqIdx].canFind("/")) {
                            name = raw[0 .. eqIdx];
                            url = raw[eqIdx + 1 .. $];
                        }
                        auto hashIdx = url.indexOf('#');
                        if (hashIdx > 0) {
                            tag = url[hashIdx + 1 .. $];
                            url = url[0 .. hashIdx];
                        }
                        if (name.length == 0) {
                            name = baseName(url);
                            if (name.endsWith(".git")) name = name[0 .. $ - 4];
                            if (name.length == 0) name = "git_lib";
                        }
                        proj.gitLibs[name] = GitLibSpec(url, tag);
                    }
                    break;
                case "lib_path":
                    if (pair.val.length > 0) {
                        string raw = pair.val;
                        string name;
                        string p = raw;
                        auto atIdx = raw.indexOf('@');
                        if (atIdx > 0) {
                            name = raw[0 .. atIdx];
                            p = raw[atIdx + 1 .. $];
                        } else {
                            name = baseName(buildNormalizedPath(p));
                            if (name.length == 0) name = "local_lib";
                        }
                        proj.pathLibs[name] = p;
                    }
                    break;
                default: break;
            }
        }
    }

    if (!foundDirective) return proj;

    if (explicitBoardAlias.length > 0) {
        applyBoardAlias(proj, explicitBoardAlias);
    }
    proj.loaded = true;
    proj.configFormat = ConfigFormat.inline;
    proj.configPath = relPath;
    proj.sourceFile = explicitSource.length > 0 ? explicitSource : relPath;
    if (proj.name.length == 0) proj.name = baseName(buildNormalizedPath(absolutePath(dir)));
    proj.hardwareId = normalizeHardwareId(proj.hardwareId);
    if (proj.port.strip.length == 0) proj.port = "auto";
    return proj;
}

DuinoProject loadProject(string dir = ".") {
    string sdlPath = buildPath(dir, "duino.sdl");
    if (exists(sdlPath) && isFile(sdlPath)) {
        return loadSdlProject(dir, sdlPath);
    }

    string jsonPath = buildPath(dir, "duino.json");
    if (exists(jsonPath) && isFile(jsonPath)) {
        return loadJsonProject(dir, jsonPath);
    }

    foreach (rel; inlineCandidateFiles(dir)) {
        auto ip = loadInlineProject(dir, rel);
        if (ip.loaded) return ip;
    }

    return DuinoProject.init;
}

JSONValue projectToJson(DuinoProject proj) {
    JSONValue libsJson = JSONValue(cast(JSONValue[string]) null);
    foreach (k, v; proj.libs) {
        libsJson[k] = JSONValue(v);
    }
    JSONValue gitJson = JSONValue(cast(JSONValue[string]) null);
    foreach (k, g; proj.gitLibs) {
        JSONValue gObj = JSONValue(cast(JSONValue[string]) null);
        gObj["url"] = JSONValue(g.url);
        gObj["tag"] = JSONValue(g.tag);
        gitJson[k] = gObj;
    }
    JSONValue pathJson = JSONValue(cast(JSONValue[string]) null);
    foreach (k, p; proj.pathLibs) {
        pathJson[k] = JSONValue(p);
    }
    JSONValue targetsJson = JSONValue(cast(JSONValue[string]) null);
    foreach (tName, tp; proj.targets) {
        JSONValue tObj = JSONValue(cast(JSONValue[string]) null);
        tObj["board_name"] = JSONValue(tp.boardName);
        tObj["fqbn"] = JSONValue(tp.fqbn);
        tObj["hardware_id"] = JSONValue(normalizeHardwareId(tp.hardwareId));
        tObj["port"] = JSONValue(tp.port);
        if (tp.baud > 0) tObj["baud"] = JSONValue(tp.baud);
        targetsJson[tName] = tObj;
    }
    JSONValue obj = JSONValue(cast(JSONValue[string]) null);
    obj["name"] = JSONValue(proj.name);
    obj["board_name"] = JSONValue(proj.boardName);
    obj["fqbn"] = JSONValue(proj.fqbn);
    obj["hardware_id"] = JSONValue(normalizeHardwareId(proj.hardwareId));
    obj["port"] = JSONValue(proj.port);
    obj["source"] = JSONValue(proj.sourceFile);
    obj["source_abs"] = JSONValue(absolutePath(proj.sourceFile));
    obj["baud"] = JSONValue(proj.baud);
    obj["config_format"] = JSONValue(formatConfigLabel(proj.configFormat));
    obj["libs"] = libsJson;
    obj["lib_git"] = gitJson;
    obj["lib_path"] = pathJson;
    if (proj.targets.length > 0) obj["targets"] = targetsJson;
    if (proj.activeTarget.length > 0) obj["active_target"] = JSONValue(proj.activeTarget);
    return obj;
}

private string renderDuinoSdl(DuinoProject proj) {
    string duinoSdl =
        "// Duino Project Configuration\n" ~
        "name \"" ~ proj.name ~ "\"\n" ~
        "board_name \"" ~ proj.boardName ~ "\"\n" ~
        "fqbn \"" ~ proj.fqbn ~ "\"\n" ~
        "hardware_id \"" ~ normalizeHardwareId(proj.hardwareId) ~ "\"\n" ~
        "port \"" ~ proj.port ~ "\"\n" ~
        "source \"" ~ proj.sourceFile ~ "\"\n" ~
        "baud " ~ proj.baud.to!string ~ "\n";

    foreach (libName, libVer; proj.libs) {
        duinoSdl ~= "lib \"" ~ libName ~ "\" \"" ~ libVer ~ "\"\n";
    }
    foreach (libName, gitSpec; proj.gitLibs) {
        if (gitSpec.tag.length > 0) {
            duinoSdl ~= "lib_git \"" ~ libName ~ "\" \"" ~ gitSpec.url ~ "\" \"" ~ gitSpec.tag ~ "\"\n";
        } else {
            duinoSdl ~= "lib_git \"" ~ libName ~ "\" \"" ~ gitSpec.url ~ "\"\n";
        }
    }
    foreach (libName, localPath; proj.pathLibs) {
        duinoSdl ~= "lib_path \"" ~ libName ~ "\" \"" ~ localPath ~ "\"\n";
    }
    foreach (tName, tp; proj.targets) {
        duinoSdl ~= "\ntarget \"" ~ tName ~ "\" {\n";
        if (tp.boardName.length > 0) duinoSdl ~= "    board_name \"" ~ tp.boardName ~ "\"\n";
        if (tp.fqbn.length > 0) duinoSdl ~= "    fqbn \"" ~ tp.fqbn ~ "\"\n";
        duinoSdl ~= "    hardware_id \"" ~ normalizeHardwareId(tp.hardwareId) ~ "\"\n";
        duinoSdl ~= "    port \"" ~ (tp.port.length > 0 ? tp.port : "auto") ~ "\"\n";
        if (tp.baud > 0) duinoSdl ~= "    baud " ~ tp.baud.to!string ~ "\n";
        duinoSdl ~= "}\n";
    }
    return duinoSdl;
}

private void writeDubSdl(string dir, DuinoProject proj) {
    string runtimeDir = buildPath(duinoRootDir(), "runtime");
    string dubSdl =
        "// Auto-generated by Duino for Dlang LSP (serve-d / dcd) autocomplete\n" ~
        "name \"" ~ proj.name.toLower.replace(" ", "-") ~ "\"\n" ~
        "targetType \"none\"\n" ~
        "importPaths \"source\" \"" ~ runtimeDir ~ "\"\n" ~
        "dflags \"-betterC\"\n";
    writeFile(buildPath(dir, "dub.sdl"), dubSdl);
}

private void saveJsonProject(string dir, DuinoProject proj) {
    string jsonPath = buildPath(dir, "duino.json");
    JSONValue obj = JSONValue(cast(JSONValue[string]) null);
    if (exists(jsonPath) && isFile(jsonPath)) {
        try {
            auto parsed = parseJSON(readText(jsonPath));
            if (parsed.type == JSONType.object) {
                obj = parsed;
            }
        } catch (Exception) {}
    }

    obj["name"] = JSONValue(proj.name);
    obj["board_name"] = JSONValue(proj.boardName);
    obj["fqbn"] = JSONValue(proj.fqbn);
    obj["hardware_id"] = JSONValue(normalizeHardwareId(proj.hardwareId));
    obj["port"] = JSONValue(proj.port);
    obj["source"] = JSONValue(proj.sourceFile);
    obj["baud"] = JSONValue(proj.baud);

    JSONValue libsJson = JSONValue(cast(JSONValue[string]) null);
    foreach (k, v; proj.libs) {
        libsJson[k] = JSONValue(v);
    }
    obj["libs"] = libsJson;

    if (proj.gitLibs.length > 0 || ("lib_git" in obj)) {
        JSONValue gitJson = JSONValue(cast(JSONValue[string]) null);
        foreach (k, g; proj.gitLibs) {
            if (g.tag.length > 0) {
                JSONValue gObj = JSONValue(cast(JSONValue[string]) null);
                gObj["url"] = JSONValue(g.url);
                gObj["tag"] = JSONValue(g.tag);
                gitJson[k] = gObj;
            } else {
                gitJson[k] = JSONValue(g.url);
            }
        }
        obj["lib_git"] = gitJson;
    }

    if (proj.pathLibs.length > 0 || ("lib_path" in obj)) {
        JSONValue pathJson = JSONValue(cast(JSONValue[string]) null);
        foreach (k, p; proj.pathLibs) {
            pathJson[k] = JSONValue(p);
        }
        obj["lib_path"] = pathJson;
    }

    writeFile(jsonPath, obj.toPrettyString() ~ "\n");
}

private void updateInlineDuinoHeader(string filePath, DuinoProject proj) {
    if (!exists(filePath) || !isFile(filePath)) return;
    string content = readText(filePath);
    bool trailingNewline = content.endsWith("\n");

    string[] lines;
    foreach (l; content.lineSplitter) {
        lines ~= l;
    }

    struct DirectiveLine {
        size_t lineIdx;
        string prefix;
        string bodyPart;
        string suffix;
    }

    DirectiveLine[] directives;
    DLexerState lexState;
    foreach (idx, line; lines) {
        string prefix, bodyPart, suffix;
        if (extractInlineDirective(line, lexState, prefix, bodyPart, suffix)) {
            directives ~= DirectiveLine(idx, prefix, bodyPart, suffix);
        }
    }

    if (directives.length == 0) return;

    void upsertKey(string key, string val) {
        string escaped = val.replace("\"", "");
        string formatted = key ~ "=\"" ~ escaped ~ "\"";
        foreach (ref d; directives) {
            auto spans = parseInlinePairs(d.bodyPart);
            foreach (sp; spans) {
                if (sp.key == key) {
                    d.bodyPart = d.bodyPart[0 .. sp.start] ~ formatted ~ d.bodyPart[sp.end .. $];
                    return;
                }
            }
        }
        if (val.length > 0) {
            if (directives[0].bodyPart.length > 0 && directives[0].bodyPart[$ - 1] != ' ') {
                directives[0].bodyPart ~= " ";
            }
            directives[0].bodyPart ~= formatted;
            if (directives[0].suffix.length > 0) {
                directives[0].bodyPart ~= " ";
            }
        }
    }

    upsertKey("hardware_id", normalizeHardwareId(proj.hardwareId));
    upsertKey("port", proj.port);
    if (proj.fqbn.length > 0) upsertKey("fqbn", proj.fqbn);
    if (proj.boardName.length > 0) upsertKey("board_name", proj.boardName);
    bool hasExistingBaud = false;
    foreach (d; directives) {
        foreach (sp; parseInlinePairs(d.bodyPart)) {
            if (sp.key == "baud") { hasExistingBaud = true; break; }
        }
    }
    if (hasExistingBaud || (proj.baud > 0 && proj.baud != 115200)) {
        upsertKey("baud", proj.baud.to!string);
    }

    // Prune any inline lib / lib_git / lib_path entries that were removed from proj
    foreach (ref d; directives) {
        auto spans = parseInlinePairs(d.bodyPart);
        foreach_reverse (sp; spans) {
            bool drop = false;
            if (sp.key == "lib") {
                auto atIdx = sp.val.indexOf('@');
                string lName = atIdx > 0 ? sp.val[0 .. atIdx] : sp.val;
                if (!(lName in proj.libs)) drop = true;
            } else if (sp.key == "lib_git") {
                auto atIdx = sp.val.indexOf('@');
                string lName = (atIdx > 0 && !sp.val[0 .. atIdx].canFind("://") && !sp.val[0 .. atIdx].canFind("/"))
                    ? sp.val[0 .. atIdx] : "";
                bool keep = false;
                foreach (k, g; proj.gitLibs) {
                    if (k == lName || sp.val.canFind(g.url)) { keep = true; break; }
                }
                if (!keep) drop = true;
            } else if (sp.key == "lib_path") {
                auto atIdx = sp.val.indexOf('@');
                string lName = atIdx > 0 ? sp.val[0 .. atIdx] : "";
                bool keep = false;
                foreach (k, p; proj.pathLibs) {
                    if (k == lName || sp.val == p) { keep = true; break; }
                }
                if (!keep) drop = true;
            }
            if (drop) {
                size_t rmStart = sp.start;
                while (rmStart > 0 && d.bodyPart[rmStart - 1] == ' ') rmStart--;
                d.bodyPart = d.bodyPart[0 .. rmStart] ~ d.bodyPart[sp.end .. $];
            }
        }
    }

    foreach (libName, libVer; proj.libs) {
        string spec = libVer.length > 0 ? (libName ~ "@" ~ libVer) : libName;
        bool alreadyHas = false;
        foreach (ref d; directives) {
            foreach (sp; parseInlinePairs(d.bodyPart)) {
                if (sp.key == "lib" && (sp.val == spec || sp.val.startsWith(libName ~ "@") || sp.val == libName)) {
                    d.bodyPart = d.bodyPart[0 .. sp.start] ~ "lib=\"" ~ spec ~ "\"" ~ d.bodyPart[sp.end .. $];
                    alreadyHas = true;
                    break;
                }
            }
            if (alreadyHas) break;
        }
        if (!alreadyHas) {
            auto lastIdx = directives.length - 1;
            if (directives[lastIdx].bodyPart.length > 0 && directives[lastIdx].bodyPart[$ - 1] != ' ') {
                directives[lastIdx].bodyPart ~= " ";
            }
            directives[lastIdx].bodyPart ~= "lib=\"" ~ spec ~ "\"";
            if (directives[lastIdx].suffix.length > 0) {
                directives[lastIdx].bodyPart ~= " ";
            }
        }
    }

    foreach (libName, gSpec; proj.gitLibs) {
        string spec = libName ~ "@" ~ gSpec.url ~ (gSpec.tag.length > 0 ? ("#" ~ gSpec.tag) : "");
        bool alreadyHas = false;
        foreach (d; directives) {
            foreach (sp; parseInlinePairs(d.bodyPart)) {
                if (sp.key == "lib_git" && (sp.val == spec || sp.val.startsWith(libName ~ "@") || sp.val.canFind(gSpec.url))) {
                    alreadyHas = true;
                    break;
                }
            }
            if (alreadyHas) break;
        }
        if (!alreadyHas) {
            auto lastIdx = directives.length - 1;
            if (directives[lastIdx].bodyPart.length > 0 && directives[lastIdx].bodyPart[$ - 1] != ' ') {
                directives[lastIdx].bodyPart ~= " ";
            }
            directives[lastIdx].bodyPart ~= "lib_git=\"" ~ spec ~ "\"";
            if (directives[lastIdx].suffix.length > 0) {
                directives[lastIdx].bodyPart ~= " ";
            }
        }
    }

    foreach (libName, pVal; proj.pathLibs) {
        string spec = libName ~ "@" ~ pVal;
        bool alreadyHas = false;
        foreach (d; directives) {
            foreach (sp; parseInlinePairs(d.bodyPart)) {
                if (sp.key == "lib_path" && (sp.val == spec || sp.val.startsWith(libName ~ "@") || sp.val == pVal)) {
                    alreadyHas = true;
                    break;
                }
            }
            if (alreadyHas) break;
        }
        if (!alreadyHas) {
            auto lastIdx = directives.length - 1;
            if (directives[lastIdx].bodyPart.length > 0 && directives[lastIdx].bodyPart[$ - 1] != ' ') {
                directives[lastIdx].bodyPart ~= " ";
            }
            directives[lastIdx].bodyPart ~= "lib_path=\"" ~ spec ~ "\"";
            if (directives[lastIdx].suffix.length > 0) {
                directives[lastIdx].bodyPart ~= " ";
            }
        }
    }

    foreach (d; directives) {
        lines[d.lineIdx] = d.prefix ~ d.bodyPart ~ d.suffix;
    }

    string rebuilt;
    foreach (idx, l; lines) {
        rebuilt ~= l;
        if (idx + 1 < lines.length || trailingNewline) {
            rebuilt ~= "\n";
        }
    }
    writeFile(filePath, rebuilt);
}

void saveProjectConfig(string dir, DuinoProject proj) {
    final switch (proj.configFormat) {
        case ConfigFormat.none:
        case ConfigFormat.sdl:
            writeFile(buildPath(dir, "duino.sdl"), renderDuinoSdl(proj));
            if (exists(buildPath(dir, "source")) && isDir(buildPath(dir, "source"))) {
                writeDubSdl(dir, proj);
            }
            break;
        case ConfigFormat.json:
            saveJsonProject(dir, proj);
            break;
        case ConfigFormat.inline:
            string targetPath = proj.configPath.length > 0
                ? buildPath(dir, proj.configPath)
                : buildPath(dir, proj.sourceFile);
            updateInlineDuinoHeader(targetPath, proj);
            break;
    }
}

void saveProjectFiles(string dir, DuinoProject proj) {
    mkdirRecurse(buildPath(dir, "source"));
    writeFile(buildPath(dir, "duino.sdl"), renderDuinoSdl(proj));
    writeDubSdl(dir, proj);

    string sketchPath = buildPath(dir, proj.sourceFile);
    if (!exists(sketchPath)) {
        string starterSketch =
`module sketch;

import duino;

auto led = pin(13);

void setup() {
    serial(115200).println("Hello From Dlang Duino");
    led.output;
}

void loop() {
    if (every(500.ms)) {
        led.toggle;
        serial(115200).println("Hello From Dlang Duino");
    }
}

mixin DuinoMain;
`;
        writeFile(sketchPath, starterSketch);
    }
}

unittest {
    auto td = buildPath(tempDir(), "duino_project_test");
    if (exists(td)) rmdirRecurse(td);
    mkdirRecurse(td);
    scope(exit) { if (exists(td)) rmdirRecurse(td); }

    // 1. Missing project
    assert(!loadProject(td).loaded);

    // 2. Inline @duino: project (no duino.sdl or duino.json)
    auto inlineDir = buildPath(td, "inline_proj");
    mkdirRecurse(buildPath(inlineDir, "source"));
    writeFile(buildPath(inlineDir, "source", "sketch.d"),
        "// @duino: board=\"esp32:esp32:esp32s3\" baud=921600\n" ~
        "import duino;\n" ~
        "void loop() {}\n");
    auto ip = loadProject(inlineDir);
    assert(ip.loaded);
    assert(ip.configFormat == ConfigFormat.inline);
    assert(ip.configPath == "source/sketch.d");
    assert(ip.fqbn == "esp32:esp32:esp32s3");
    assert(ip.baud == 921600);
    assert(ip.hardwareId == "any");
    assert(!isProjectLocked(ip));

    // Lock in-place on inline project -> must NOT create duino.sdl
    ip.hardwareId = "02:00:00:00:00:01";
    ip.port = "/dev/ttyACM0";
    ip.boardName = "ESP32-S3";
    saveProjectConfig(inlineDir, ip);
    assert(!exists(buildPath(inlineDir, "duino.sdl")));
    assert(!exists(buildPath(inlineDir, "dub.sdl")));
    auto ipReloaded = loadProject(inlineDir);
    assert(ipReloaded.loaded);
    assert(ipReloaded.configFormat == ConfigFormat.inline);
    assert(ipReloaded.hardwareId == "02:00:00:00:00:01");
    assert(ipReloaded.port == "/dev/ttyACM0");
    assert(ipReloaded.boardName == "ESP32-S3");
    assert(isProjectLocked(ipReloaded));
    assert(readText(buildPath(inlineDir, "source", "sketch.d")).canFind("void loop() {}"));

    // Unlock in-place
    ipReloaded.hardwareId = "any";
    ipReloaded.port = "auto";
    saveProjectConfig(inlineDir, ipReloaded);
    auto ipUnlocked = loadProject(inlineDir);
    assert(ipUnlocked.hardwareId == "any");
    assert(ipUnlocked.port == "auto");
    assert(!isProjectLocked(ipUnlocked));

    // 3. duino.json with extra user keys & omitted hardware_id -> "any"
    auto jsonDir = buildPath(td, "json_proj");
    mkdirRecurse(buildPath(jsonDir, "source"));
    writeFile(buildPath(jsonDir, "duino.json"),
        `{"name": "JsonBot", "board": "Arduino Uno", "fqbn": "arduino:avr:uno", "custom_flag": 42}` ~ "\n");
    auto jp = loadProject(jsonDir);
    assert(jp.loaded);
    assert(jp.configFormat == ConfigFormat.json);
    assert(jp.name == "JsonBot");
    assert(jp.boardName == "Arduino Uno");
    assert(jp.hardwareId == "any");
    assert(!isProjectLocked(jp));

    jp.hardwareId = "00112233445566778899";
    jp.port = "/dev/ttyACM1";
    saveProjectConfig(jsonDir, jp);
    assert(!exists(buildPath(jsonDir, "duino.sdl")));
    auto rawJson = parseJSON(readText(buildPath(jsonDir, "duino.json")));
    assert(rawJson["custom_flag"].integer == 42);
    auto jpReloaded = loadProject(jsonDir);
    assert(jpReloaded.hardwareId == "00112233445566778899");
    assert(isProjectLocked(jpReloaded));

    // 4. Precedence: duino.sdl > duino.json > inline
    auto precDir = buildPath(td, "prec_proj");
    mkdirRecurse(buildPath(precDir, "source"));
    writeFile(buildPath(precDir, "source", "sketch.d"), "// @duino: name=\"FromInline\" fqbn=\"arduino:avr:nano\"\n");
    writeFile(buildPath(precDir, "duino.json"), `{"name": "FromJson", "fqbn": "arduino:avr:mega"}`);
    auto pJsonWins = loadProject(precDir);
    assert(pJsonWins.configFormat == ConfigFormat.json);
    assert(pJsonWins.name == "FromJson");

    writeFile(buildPath(precDir, "duino.sdl"), "name \"FromSdl\"\nboard \"arduino:avr:uno\"\nhardware_id \"\"\n");
    auto pSdlWins = loadProject(precDir);
    assert(pSdlWins.configFormat == ConfigFormat.sdl);
    assert(pSdlWins.name == "FromSdl");
    assert(pSdlWins.fqbn == "arduino:avr:uno");
    assert(pSdlWins.hardwareId == "any");

    // 5. Comment-safe @duino: parsing (ignore @duino: inside D string/char literals)
    auto litDir = buildPath(td, "literal_proj");
    mkdirRecurse(buildPath(litDir, "source"));
    string litSketch =
        "// @duino: fqbn=\"arduino:avr:uno\" hardware_id=\"11:22:33:44:55:66\"\n" ~
        "void setup() {\n" ~
        `    auto s1 = "// @duino: fqbn=\"bad:bad:bad\" hardware_id=\"99:99:99:99:99:99\"";` ~ "\n" ~
        "    auto s2 = `/* @duino: fqbn=\"bad:backtick\" hardware_id=\"88:88:88:88:88:88\" */`;\n" ~
        "    auto s3 = \"@duino: fqbn=\\\"bad:tail\\\"\"; // normal trailing comment\n" ~
        "}\n" ~
        "void loop() {}\n";
    writeFile(buildPath(litDir, "source", "sketch.d"), litSketch);
    auto lp = loadProject(litDir);
    assert(lp.loaded);
    assert(lp.fqbn == "arduino:avr:uno");
    assert(lp.hardwareId == "11:22:33:44:55:66");

    lp.hardwareId = "any";
    lp.port = "auto";
    saveProjectConfig(litDir, lp);
    string litAfter = readText(buildPath(litDir, "source", "sketch.d"));
    assert(litAfter.canFind(`auto s1 = "// @duino: fqbn=\"bad:bad:bad\" hardware_id=\"99:99:99:99:99:99\"";`));
    assert(litAfter.canFind("auto s2 = `/* @duino: fqbn=\"bad:backtick\" hardware_id=\"88:88:88:88:88:88\" */`;"));
    assert(loadProject(litDir).fqbn == "arduino:avr:uno");
    assert(loadProject(litDir).hardwareId == "any");

    // 6. loadProject(".") resolves directory name instead of "." when name is omitted
    import std.file : chdir, getcwd;
    auto prevCwd = getcwd();
    scope(exit) { chdir(prevCwd); }
    auto dotDir = buildPath(td, "ActualFolderName");
    mkdirRecurse(buildPath(dotDir, "source"));
    writeFile(buildPath(dotDir, "source", "sketch.d"), "// @duino: fqbn=\"arduino:avr:uno\"\nvoid loop() {}\n");
    chdir(dotDir);
    auto dotInline = loadProject(".");
    assert(dotInline.loaded);
    assert(dotInline.name == "ActualFolderName");

    writeFile(buildPath(dotDir, "duino.json"), `{"fqbn": "arduino:avr:mega"}`);
    assert(loadProject(".").name == "ActualFolderName");

    writeFile(buildPath(dotDir, "duino.sdl"), "fqbn \"arduino:avr:uno\"\n");
    assert(loadProject(".").name == "ActualFolderName");

    // 7. Malformed duino.json must NOT silently fall back to inline @duino:
    auto badJsonDir = buildPath(td, "bad_json_proj");
    mkdirRecurse(buildPath(badJsonDir, "source"));
    writeFile(buildPath(badJsonDir, "source", "sketch.d"), "// @duino: fqbn=\"arduino:avr:uno\"\nvoid loop() {}\n");
    writeFile(buildPath(badJsonDir, "duino.json"), "{ invalid json");
    assert(!loadProject(badJsonDir).loaded);

    // 8. Multi-line D lexer edge cases (F5.2c, F5.2d1, F5.2d2, F5.2e, F5.2f)
    // 8a. Decoys only -> must NOT load
    auto decoyOnlyDir = buildPath(td, "decoy_only");
    mkdirRecurse(buildPath(decoyOnlyDir, "source"));
    string decoySketch =
        "void setup() {\n" ~
        "    auto mlBacktick = `\n" ~
        "// @duino: fqbn=\"bad:multiline:backtick\"\n" ~
        "`;\n" ~
        "    auto mlDouble = \"\n" ~
        "// @duino: fqbn=\\\"bad:multiline:double\\\"\n" ~
        "\";\n" ~
        "    auto mlRaw = r\"\n" ~
        "// @duino: fqbn=\"bad:multiline:raw\"\n" ~
        "\";\n" ~
        "    auto mlDelimBrace = q\"{\n" ~
        "    if (a) { /* inner */ }\n" ~
        "// @duino: fqbn=\"bad:delim:brace\"\n" ~
        "}\";\n" ~
        "    auto mlDelimParen = q\"(\n" ~
        "    (nested)\n" ~
        "// @duino: fqbn=\"bad:delim:paren\"\n" ~
        ")\";\n" ~
        "    auto mlDelimBracket = q\"[\n" ~
        "    [nested]\n" ~
        "// @duino: fqbn=\"bad:delim:bracket\"\n" ~
        "]\";\n" ~
        "    auto mlDelimAngle = q\"<\n" ~
        "    <nested>\n" ~
        "// @duino: fqbn=\"bad:delim:angle\"\n" ~
        ">\";\n" ~
        "    auto mlHeredoc = q\"EOS\n" ~
        "// @duino: fqbn=\"bad:delim:heredoc\"\n" ~
        "EOS\";\n" ~
        "    auto mlSlashDelim = q\"/\n" ~
        "// @duino: fqbn=\"bad:delim:slash\"\n" ~
        "/\";\n" ~
        "    /+\n" ~
        "      /+ deeply nested +/\n" ~
        "      // @duino: fqbn=\"bad:nested:comment\"\n" ~
        "    +/\n" ~
        "}\n" ~
        "void loop() {}\n";
    writeFile(buildPath(decoyOnlyDir, "source", "sketch.d"), decoySketch);
    assert(!loadProject(decoyOnlyDir).loaded);

    // 8b. Tricky valid D tokens BEFORE real @duino: directive + updateInlineDuinoHeader preservation
    auto trickyValidDir = buildPath(td, "tricky_valid");
    mkdirRecurse(buildPath(trickyValidDir, "source"));
    string trickySketch =
        "/+ \" +/ // @duino: fqbn=\"arduino:avr:uno\" hardware_id=\"11:22:33:44:55:66\"\n" ~
        "void setup() {\n" ~
        "    auto winPath = r\"C:\\\";\n" ~
        "    /* \" */ auto x = 1;\n" ~
        "    auto ml = q\"{\n" ~
        "// @duino: fqbn=\"bad:inside:q\"\n" ~
        "}\";\n" ~
        "}\n" ~
        "void loop() {}\n";
    writeFile(buildPath(trickyValidDir, "source", "sketch.d"), trickySketch);
    auto tv1 = loadProject(trickyValidDir);
    assert(tv1.loaded);
    assert(tv1.fqbn == "arduino:avr:uno");
    assert(tv1.hardwareId == "11:22:33:44:55:66");

    // Also test r"C:\" directly preceding // @duino: on the SAME line (F5.2e)
    auto rawSameLineDir = buildPath(td, "raw_sameline");
    mkdirRecurse(buildPath(rawSameLineDir, "source"));
    writeFile(buildPath(rawSameLineDir, "source", "sketch.d"),
        "auto p = r\"C:\\\"; // @duino: fqbn=\"arduino:avr:uno\" hardware_id=\"aa:bb:cc:dd:ee:ff\"\n" ~
        "void loop() {}\n");
    auto rs = loadProject(rawSameLineDir);
    assert(rs.loaded);
    assert(rs.fqbn == "arduino:avr:uno");
    assert(rs.hardwareId == "aa:bb:cc:dd:ee:ff");

    // Ensure updateInlineDuinoHeader updates only the real directive and leaves decoys intact
    tv1.hardwareId = "any";
    tv1.port = "auto";
    saveProjectConfig(trickyValidDir, tv1);
    auto tvAfterText = readText(buildPath(trickyValidDir, "source", "sketch.d"));
    assert(tvAfterText.canFind("// @duino: fqbn=\"bad:inside:q\""));
    assert(tvAfterText.canFind("r\"C:\\\""));
    assert(loadProject(trickyValidDir).hardwareId == "any");

    // 9. UTF-8 byte-length-changing characters (İ U+0130, K U+212A) before @duino:
    auto utf8BareDir = buildPath(td, "utf8_bare");
    mkdirRecurse(buildPath(utf8BareDir, "source"));
    writeFile(buildPath(utf8BareDir, "source", "sketch.d"),
        "// İ @duino:\nvoid loop() {}\n");
    auto ub = loadProject(utf8BareDir);
    assert(ub.loaded);
    assert(ub.configFormat == ConfigFormat.inline);

    auto utf8IdotDir = buildPath(td, "utf8_idot");
    mkdirRecurse(buildPath(utf8IdotDir, "source"));
    writeFile(buildPath(utf8IdotDir, "source", "sketch.d"),
        "// İ @duino:fqbn=\"arduino:avr:uno\"\nvoid loop() {}\n");
    auto ui = loadProject(utf8IdotDir);
    assert(ui.loaded);
    assert(ui.fqbn == "arduino:avr:uno");

    auto utf8KelvinDir = buildPath(td, "utf8_kelvin");
    mkdirRecurse(buildPath(utf8KelvinDir, "source"));
    writeFile(buildPath(utf8KelvinDir, "source", "sketch.d"),
        "// K @duino:fqbn=\"arduino:avr:uno\"\nvoid loop() {}\n");
    auto uk = loadProject(utf8KelvinDir);
    assert(uk.loaded);
    assert(uk.fqbn == "arduino:avr:uno");

    auto utf8UpdDir = buildPath(td, "utf8_upd");
    mkdirRecurse(buildPath(utf8UpdDir, "source"));
    writeFile(buildPath(utf8UpdDir, "source", "sketch.d"),
        "// İİİİ @duino: fqbn=\"arduino:avr:uno\" hardware_id=\"any\"\nvoid loop() {}\n");
    auto uu = loadProject(utf8UpdDir);
    assert(uu.loaded);
    assert(uu.fqbn == "arduino:avr:uno");
    uu.hardwareId = "00112233445566778899";
    uu.port = "/dev/ttyACM0";
    uu.boardName = "Arduino Uno";
    saveProjectConfig(utf8UpdDir, uu);
    string uuText = readText(buildPath(utf8UpdDir, "source", "sketch.d"));
    auto firstFqbn = uuText.indexOf("fqbn=");
    assert(firstFqbn >= 0);
    assert(uuText[firstFqbn + 5 .. $].indexOf("fqbn=") < 0);
    auto uuReloaded = loadProject(utf8UpdDir);
    assert(uuReloaded.fqbn == "arduino:avr:uno");
    assert(uuReloaded.hardwareId == "00112233445566778899");

    // 10. D token strings q{ ... } (decoy-only and nested braces/strings/comments)
    auto tokenDecoyDir = buildPath(td, "token_decoy");
    mkdirRecurse(buildPath(tokenDecoyDir, "source"));
    writeFile(buildPath(tokenDecoyDir, "source", "sketch.d"),
        "void setup() {\n" ~
        "    auto code = q{\n" ~
        "        // @duino: fqbn=\"bad:token:string\"\n" ~
        "        /* @duino: fqbn=\"bad:token:block\" */\n" ~
        "        int x = 1;\n" ~
        "    };\n" ~
        "}\n" ~
        "void loop() {}\n");
    assert(!loadProject(tokenDecoyDir).loaded);

    auto tokenNestedDir = buildPath(td, "token_nested");
    mkdirRecurse(buildPath(tokenNestedDir, "source"));
    writeFile(buildPath(tokenNestedDir, "source", "sketch.d"),
        "void setup() {\n" ~
        "    auto code = q{\n" ~
        "        auto s = \"}\";\n" ~
        "        auto c = '}';\n" ~
        "        auto r = r\"}\";\n" ~
        "        auto b = `}`;\n" ~
        "        auto d = q\"(})\";\n" ~
        "        // comment with } and @duino: fqbn=\"bad:token:line\"\n" ~
        "        /* block comment with }\n" ~
        "           @duino: fqbn=\"bad:token:mlblock\" */\n" ~
        "        /+ nested /+ } +/ } +/\n" ~
        "        if (true) {\n" ~
        "            // @duino: fqbn=\"bad:token:inner\"\n" ~
        "        }\n" ~
        "    };\n" ~
        "}\n" ~
        "// @duino: fqbn=\"arduino:avr:uno\" hardware_id=\"11:22:33:44:55:66\"\n" ~
        "void loop() {}\n");
    auto tn = loadProject(tokenNestedDir);
    assert(tn.loaded);
    assert(tn.fqbn == "arduino:avr:uno");
    assert(tn.hardwareId == "11:22:33:44:55:66");

    // 11. 4-Category Library Taxonomy classification
    assert(canonicalLibraryCategories.length == 4);
    assert(classifyLibraryCategory("DHT sensor library", "DHT11/DHT22 Temp & Humidity") == "Sensors");
    assert(classifyLibraryCategory("Adafruit BME280 Library") == "Sensors");
    assert(classifyLibraryCategory("DallasTemperature") == "Sensors");
    assert(classifyLibraryCategory("Adafruit MPU6050") == "Sensors");
    assert(classifyLibraryCategory("Servo") == "Physical Output");
    assert(classifyLibraryCategory("Adafruit NeoPixel") == "Physical Output");
    assert(classifyLibraryCategory("AccelStepper") == "Physical Output");
    assert(classifyLibraryCategory("Piezo Buzzer Melody") == "Physical Output");
    assert(classifyLibraryCategory("Adafruit SSD1306") == "Display");
    assert(classifyLibraryCategory("LiquidCrystal I2C") == "Display");
    assert(classifyLibraryCategory("Adafruit ST7735 and ST7789 Library") == "Display");
    assert(classifyLibraryCategory("MD_Parola") == "Display");
    assert(classifyLibraryCategory("ArduinoJson") == "Communication");
    assert(classifyLibraryCategory("PubSubClient", "MQTT client") == "Communication");
    assert(classifyLibraryCategory("LoRa") == "Communication");
    assert(classifyLibraryCategory("IRremote") == "Communication");

    // 12. F16: lib_git and lib_path across duino.sdl, duino.json, and inline @duino:
    auto depSdlDir = buildPath(td, "dep_sdl");
    mkdirRecurse(buildPath(depSdlDir, "source"));
    writeFile(buildPath(depSdlDir, "duino.sdl"),
        "name \"DepSdl\"\n" ~
        "fqbn \"arduino:avr:uno\"\n" ~
        "lib \"Servo\" \"1.2.2\"\n" ~
        "lib_git \"FastDLib\" \"https://github.com/example/fastdlib.git\" \"v1.0\"\n" ~
        "lib_path \"LocalDriver\" \"./libs/local_driver\"\n");
    auto psdl = loadProject(depSdlDir);
    assert(psdl.loaded);
    assert(psdl.libs["Servo"] == "1.2.2");
    assert(psdl.gitLibs["FastDLib"].url == "https://github.com/example/fastdlib.git");
    assert(psdl.gitLibs["FastDLib"].tag == "v1.0");
    assert(psdl.pathLibs["LocalDriver"] == "./libs/local_driver");
    saveProjectConfig(depSdlDir, psdl);
    auto psdl2 = loadProject(depSdlDir);
    assert(psdl2.gitLibs["FastDLib"].tag == "v1.0");
    assert(psdl2.pathLibs["LocalDriver"] == "./libs/local_driver");

    auto depJsonDir = buildPath(td, "dep_json");
    mkdirRecurse(buildPath(depJsonDir, "source"));
    writeFile(buildPath(depJsonDir, "duino.json"),
        `{"name":"DepJson","fqbn":"arduino:avr:uno","libs":{"Servo":"1.2.2"},"lib_git":{"FastDLib":{"url":"https://github.com/example/fastdlib.git","tag":"v2.0"}},"lib_path":{"LocalDriver":"./libs/local_driver"}}`);
    auto pjs = loadProject(depJsonDir);
    assert(pjs.loaded);
    assert(pjs.gitLibs["FastDLib"].tag == "v2.0");
    assert(pjs.pathLibs["LocalDriver"] == "./libs/local_driver");
    pjs.libs.remove("Servo");
    saveProjectConfig(depJsonDir, pjs);
    auto pjs2 = loadProject(depJsonDir);
    assert(!("Servo" in pjs2.libs));
    assert(pjs2.gitLibs["FastDLib"].tag == "v2.0");

    auto depInlineDir = buildPath(td, "dep_inline");
    mkdirRecurse(buildPath(depInlineDir, "source"));
    writeFile(buildPath(depInlineDir, "source", "sketch.d"),
        "// @duino: fqbn=\"arduino:avr:uno\" lib=\"Servo@1.2.2\" lib_git=\"FastDLib@https://github.com/example/fastdlib.git#v3.0\" lib_path=\"LocalDriver@./libs/local_driver\"\n" ~
        "void loop() {}\n");
    auto pinl = loadProject(depInlineDir);
    assert(pinl.loaded);
    assert(pinl.libs["Servo"] == "1.2.2");
    assert(pinl.gitLibs["FastDLib"].url == "https://github.com/example/fastdlib.git");
    assert(pinl.gitLibs["FastDLib"].tag == "v3.0");
    assert(pinl.pathLibs["LocalDriver"] == "./libs/local_driver");
    pinl.libs.remove("Servo");
    saveProjectConfig(depInlineDir, pinl);
    auto pinl2 = loadProject(depInlineDir);
    assert(!("Servo" in pinl2.libs));
    assert(pinl2.gitLibs["FastDLib"].tag == "v3.0");
    assert(pinl2.pathLibs["LocalDriver"] == "./libs/local_driver");
}
