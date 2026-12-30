module app;

import builder : backupBoardFiles, BuildResult, buildResultToJson, compileAndFlash,
    compileProject, flashErrorToJson, flashResultToJson, formatBytes, formatMemoryBar,
    inferFqbn, loadLastBuildMetrics, ResourceMetrics, resourcesToJson, statusResultToJson;
import catalog : allCuratedLibraries, allStarterTemplates, CuratedLibrary, curatedLibraryToJson,
    findCuratedLibrary, findStarterTemplate, generateLibraryBridgeFiles, renderExampleCode,
    sanitizeLibSlug, StarterTemplate;
import detect : boardHardwareId, boardMatchesHardwareId, boardsToJson, CatalogBoard,
    detectBoards, DetectedBoard, findArduinoCli, findEsptool, findTermuxUsbScript,
    formatDetectedHardwareIds, isMacAddressString, isTermuxUsbPort, listSerialPortsOnly,
    readUdevProperties, resolveBoardForLock, searchBoardCatalog, startTermuxUsbBridge,
    TermuxUsbBridge, verifyFlashTarget;
import docs_gen : runDocsCliCommand;
import project : applyTargetProfile, canonicalLibraryCategories, classifyLibraryCategory, ConfigFormat,
    duinoRootDir, DuinoProject, formatConfigLabel, GitLibSpec, isProjectLocked, LibraryCategory,
    loadProject, projectToJson, saveProjectConfig, saveProjectFiles, TargetProfile;
import std.algorithm : canFind, endsWith, min, startsWith;
import std.array : join;
import std.conv : to;
import std.datetime.systime : Clock;
import std.file : chdir, dirEntries, exists, getcwd, isDir, isFile, mkdirRecurse, remove, rmdirRecurse, SpanMode, writeFile = write;
import std.format : format;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : absolutePath, baseName, buildNormalizedPath, buildPath, dirName;
import std.process : Config, environment, execute, spawnProcess, wait;
import std.regex : matchAll, matchFirst, regex;
import std.stdio : File, readln, stdout, write, writef, writefln, writeln;
import std.string : indexOf, lineSplitter, replace, split, strip, toLower, toStringz;

void printBoards(DetectedBoard[] boards) {
    writeln("Boards found:");
    if (boards.length == 0) {
        writeln("  (none) Plug in a board via USB and try again.");
        return;
    }

    foreach (i, b; boards) {
        string chipLabel = b.chip.length > 0
            ? b.chip
            : (b.vendor.length > 0 ? b.vendor ~ " " ~ b.model : "Unknown USB Serial");
        string idTag = b.vendorId.length > 0 ? b.vendorId ~ ":" ~ b.modelId : "unknown";
        writefln("  [%d] %s — %s (%s)", i + 1, b.port, chipLabel, idTag);
        if (b.usbDescriptor.length > 0 && b.usbDescriptor != chipLabel) {
            writefln("      USB Profile (from firmware): %s", b.usbDescriptor);
        }
        writefln("      Runtime: %s | Board Files: %s",
            b.runtime,
            b.hasUserFiles ? "Backup .py files" : "None");
        if (b.fqbn.length > 0) {
            writefln("      FQBN:    %s", b.fqbn);
        }
        if (b.features.length > 0) {
            writefln("      Specs:   %s", b.features);
        }
        if (b.mac.length > 0) {
            writefln("      MAC ID:  %s", b.mac);
        } else if (b.serial.length > 0) {
            writefln("      Serial:  %s", b.serial);
        }
    }
}

bool selectBoardForProject(ref DuinoProject proj) {
    writeln("\nHow would you like to select the target board for this project?");
    writeln("  [1] Auto-detect plugged-in USB boards (Recommended — locks MAC / Serial ID)");
    writeln("  [2] Search board catalog by name (e.g. uno, nano, esp32, pico)");
    write("Select [1/2] (default 1): ");
    stdout.flush();
    auto mode = readln().strip;

    if (mode == "2") {
        write("\nEnter board name to search: ");
        stdout.flush();
        auto q = readln().strip;
        if (q.length == 0) return false;
        writefln("[*] Searching universal Arduino board index for \"%s\"...", q);
        stdout.flush();
        auto matches = searchBoardCatalog(q);
        if (matches.length == 0) {
            writeln("No matching boards found.");
            return false;
        }
        size_t limit = min(matches.length, 15);
        foreach (i; 0 .. limit) {
            writefln("  [%d] %s (fqbn: %s)", i + 1, matches[i].name, matches[i].fqbn);
        }
        writef("Select board [1-%d]: ", limit);
        stdout.flush();
        size_t pick = 0;
        try { pick = readln().strip.to!size_t; } catch (Exception) {}
        if (pick < 1 || pick > limit) return false;

        proj.boardName = matches[pick - 1].name;
        proj.fqbn = matches[pick - 1].fqbn;
        proj.hardwareId = "any";
        proj.port = "auto";
        return true;
    }

    auto boards = detectBoards(true, true);
    printBoards(boards);
    if (boards.length == 0) {
        writeln("\n[!] Plug in your target board first so Duino can lock its MAC / Serial ID.");
        return false;
    }

    writef("\nSelect target board for project \"%s\" [1-%d]: ", proj.name, boards.length);
    stdout.flush();
    size_t idx = 0;
    try { idx = readln().strip.to!size_t; } catch (Exception) {}
    if (idx < 1 || idx > boards.length) {
        writeln("Selection cancelled.");
        return false;
    }

    auto chosen = boards[idx - 1];
    proj.boardName = chosen.chip;
    proj.fqbn = inferFqbn(chosen);
    proj.hardwareId = boardHardwareId(chosen);
    proj.port = chosen.port;
    return true;
}

private static immutable string[] cliValueFlags = [
    "--port", "--mac", "--serial", "--hardware-id",
    "--dir", "--name", "--fqbn", "--board-name", "--search",
    "--category", "--git", "--path", "--tag", "--branch", "--version", "--log",
    "--baud", "--output", "--theme", "--target", "--steps", "--pin", "--adc", "--zip"
];

struct ParsedCliArgs {
    string cmd;
    string[] positional;
    bool helpRequested;
    bool jsonMode;
    bool quickMode;
    bool yesMode;
    bool forceMode;
    bool tldrMode;
    bool exampleMode;
    string exampleSlug;
    bool noOpenMode;
    bool timestampMode;
    bool checkMode;
    bool hasValueFlags;
    string unknownFlag;
}

ParsedCliArgs parseCliArgs(string[] args) {
    ParsedCliArgs parsed;
    bool isInitCmd = args.canFind("init");
    for (size_t i = 1; i < args.length; i++) {
        string a = args[i];
        if (a.length == 0) continue;
        if (a.startsWith("-") && a != "-") {
            if (a == "--help" || a == "-h") {
                parsed.helpRequested = true;
            } else if (a == "--json") {
                parsed.jsonMode = true;
            } else if (a == "--quick") {
                parsed.quickMode = true;
            } else if (a == "--yes" || a == "-y") {
                parsed.yesMode = true;
            } else if (a == "--force") {
                parsed.forceMode = true;
            } else if (a == "--tldr") {
                parsed.tldrMode = true;
            } else if (a == "--no-open") {
                parsed.noOpenMode = true;
            } else if (a == "--example") {
                parsed.exampleMode = true;
                if (isInitCmd && i + 1 < args.length && !args[i + 1].startsWith("-")) {
                    parsed.exampleSlug = args[i + 1];
                    i++;
                }
            } else if (a.startsWith("--example=")) {
                parsed.exampleMode = true;
                parsed.exampleSlug = a["--example=".length .. $];
            } else if (a == "--timestamp") {
                parsed.timestampMode = true;
            } else if (a == "--check") {
                parsed.checkMode = true;
            } else if (cliValueFlags.canFind(a)) {
                parsed.hasValueFlags = true;
                if (i + 1 < args.length) {
                    i++;
                } else if (parsed.unknownFlag.length == 0) {
                    parsed.unknownFlag = a;
                }
            } else {
                auto eq = a.indexOf('=');
                if (eq > 0 && cliValueFlags.canFind(a[0 .. eq])) {
                    parsed.hasValueFlags = true;
                } else if (parsed.unknownFlag.length == 0) {
                    parsed.unknownFlag = a;
                }
            }
        } else if (parsed.cmd.length == 0) {
            parsed.cmd = a;
        } else {
            parsed.positional ~= a;
        }
    }
    return parsed;
}

string cliFlagValue(string[] args, string flagName) {
    string prefix = flagName ~ "=";
    for (size_t i = 1; i < args.length; i++) {
        string a = args[i];
        if (a.startsWith(prefix)) {
            return a[prefix.length .. $];
        }
        if (a == flagName && i + 1 < args.length) {
            return args[i + 1];
        }
        if (!a.canFind("=") && cliValueFlags.canFind(a) && i + 1 < args.length) {
            i++;
        }
    }
    return "";
}

string firstPositionalArg(string[] args) {
    auto parsed = parseCliArgs(args);
    return parsed.positional.length > 0 ? parsed.positional[0] : "";
}

string baseFqbnOf(string fqbn) {
    auto parts = fqbn.split(":");
    if (parts.length >= 3) {
        return parts[0] ~ ":" ~ parts[1] ~ ":" ~ parts[2];
    }
    return fqbn;
}

int runCatalogCommand(string query, bool jsonMode) {
    auto matches = searchBoardCatalog(query);
    size_t limit = min(matches.length, 40);
    if (jsonMode) {
        JSONValue[] arr;
        foreach (i; 0 .. limit) {
            arr ~= JSONValue([
                "name": JSONValue(matches[i].name),
                "fqbn": JSONValue(matches[i].fqbn)
            ]);
        }
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(true);
        obj["boards"] = JSONValue(arr);
        writeln(obj.toPrettyString());
        return 0;
    }
    if (limit == 0) {
        writeln("No matching boards found.");
        return 0;
    }
    foreach (i; 0 .. limit) {
        writefln("  [%d] %s (%s)", i + 1, matches[i].name, matches[i].fqbn);
    }
    return 0;
}

private bool applyInitExampleTemplate(ref DuinoProject proj, string dir, string exampleSlug, bool tldrMode, out string errOut) {
    string slug = exampleSlug.strip;
    if (slug.length == 0 || slug.toLower == "default" || slug.toLower == "blink") {
        if (slug.toLower == "blink" || tldrMode) {
            StarterTemplate tpl;
            if (findStarterTemplate("blink", tpl)) {
                writeFile(buildPath(dir, proj.sourceFile), renderExampleCode(tpl.tutorialCode, tldrMode));
            }
        }
        return true;
    }

    StarterTemplate st;
    if (findStarterTemplate(slug, st)) {
        writeFile(buildPath(dir, proj.sourceFile), renderExampleCode(st.tutorialCode, tldrMode));
        return true;
    }

    CuratedLibrary cur;
    if (findCuratedLibrary(slug, cur)) {
        proj.libs[cur.arduinoName] = cur.defaultVersion;
        saveProjectConfig(dir, proj);
        generateLibraryBridgeFiles(dir, cur.arduinoName, cur.defaultVersion, null, true);
        writeFile(buildPath(dir, proj.sourceFile), renderExampleCode(cur.tutorialExample, tldrMode));
        return true;
    }

    errOut = "Unknown example or starter template '" ~ slug ~ "' (try: blink, multitask, ctfe_lut, struct_dbg, scope_guard, espnow_safe, ssd1306, bme280, buzzer, dht, neopixel, servo).";
    return false;
}

int runInitCommand(string[] args, bool jsonMode = false) {
    auto parsed = parseCliArgs(args);
    bool forceOverwrite = parsed.forceMode;
    bool tldrMode = parsed.tldrMode;
    string exampleSlug = parsed.exampleSlug.strip;
    if (exampleSlug.length == 0) {
        exampleSlug = cliFlagValue(args, "--example").strip;
    }

    if (jsonMode) {
        string projDir = cliFlagValue(args, "--dir");
        if (projDir.length == 0) {
            projDir = firstPositionalArg(args);
        }
        string customName = cliFlagValue(args, "--name");
        string reqPort = cliFlagValue(args, "--port").strip;
        string reqHwId = cliFlagValue(args, "--hardware-id").strip;
        string reqFqbn = cliFlagValue(args, "--fqbn").strip;
        string reqBoardName = cliFlagValue(args, "--board-name");

        JSONValue failJson(string err) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("init");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
            return obj;
        }

        if (projDir.length == 0) {
            failJson("Project directory is required in --json mode.");
            return 1;
        }
        if (loadProject(projDir).loaded && !forceOverwrite) {
            failJson("A Duino project already exists in " ~ projDir);
            return 1;
        }

        DuinoProject proj;
        proj.name = customName.length > 0 ? customName : baseName(buildNormalizedPath(absolutePath(projDir)));
        proj.sourceFile = "source/sketch.d";
        proj.configFormat = ConfigFormat.sdl;
        proj.configPath = "duino.sdl";

        bool hasExplicitHwId = reqHwId.length > 0 && reqHwId.toLower != "any";
        if (reqFqbn.length > 0 && reqPort.length == 0 && !hasExplicitHwId) {
            proj.fqbn = reqFqbn;
            proj.boardName = reqBoardName.length > 0 ? reqBoardName : reqFqbn;
            proj.hardwareId = "any";
            proj.port = "auto";
        } else {
            if (reqPort.length == 0 && !hasExplicitHwId) {
                failJson("Explicit board selection required: pass --hardware-id/--port or --fqbn.");
                return 1;
            }
            auto boards = detectBoards(true, false);
            bool found = false;
            DetectedBoard chosen;
            foreach (b; boards) {
                bool hwMatch = hasExplicitHwId && boardMatchesHardwareId(b, reqHwId);
                bool portMatch = reqPort.length > 0 && b.port == reqPort;
                if (hwMatch || (!hasExplicitHwId && portMatch)) {
                    chosen = b;
                    found = true;
                    break;
                }
            }
            if (!found) {
                failJson("Selected board is no longer connected. Please re-scan and select a board.");
                return 1;
            }
            bool chosenChipGeneric = chosen.chip.length == 0 || chosen.chip.toLower.canFind("family");
            bool reqNameSpecific = reqBoardName.length > 0 && !reqBoardName.toLower.canFind("family");
            if (chosenChipGeneric && reqNameSpecific) {
                chosen.chip = reqBoardName;
            }
            proj.boardName = chosen.chip.length > 0 ? chosen.chip : reqBoardName;
            proj.fqbn = (reqFqbn.length > 0 && !reqFqbn.canFind("esp32_family")) ? reqFqbn : inferFqbn(chosen);
            proj.hardwareId = boardHardwareId(chosen);
            proj.port = chosen.port;
        }

        if (projDir != ".") {
            mkdirRecurse(projDir);
            chdir(projDir);
        }
        saveProjectFiles(".", proj);
        if (exampleSlug.length > 0 || tldrMode) {
            string exErr;
            if (!applyInitExampleTemplate(proj, ".", exampleSlug, tldrMode, exErr)) {
                failJson(exErr);
                return 1;
            }
        }
        try { writeFile("/tmp/.duino_last_init_dir", getcwd()); } catch (Exception) {}

        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(true);
        obj["command"] = JSONValue("init");
        obj["project_dir"] = JSONValue(getcwd());
        if (exampleSlug.length > 0) obj["example"] = JSONValue(exampleSlug);
        obj["tldr"] = JSONValue(tldrMode);
        obj["project"] = projectToJson(proj);
        writeln(obj.toPrettyString());
        return 0;
    }

    string targetDirArg = cliFlagValue(args, "--dir");
    if (targetDirArg.length == 0) {
        targetDirArg = firstPositionalArg(args);
    }
    writeln("\n+============================================================+");
    writeln("|              DUINO — INITIALIZE NEW PROJECT                |");
    writeln("+============================================================+");

    string projDir = targetDirArg;
    if (projDir.length == 0) {
        write("Enter new project folder name (or '.' for current folder): ");
        stdout.flush();
        projDir = readln().strip;
        if (projDir.length == 0) projDir = ".";
    }

    if (loadProject(projDir).loaded && !forceOverwrite) {
        writefln("[ERROR] A Duino project already exists in '%s'. Pass --force to overwrite.", projDir);
        return 1;
    }

    if (projDir != ".") {
        mkdirRecurse(projDir);
        chdir(projDir);
    }

    string defaultName = baseName(getcwd());
    writef("Project name [%s]: ", defaultName);
    stdout.flush();
    auto customName = readln().strip;

    DuinoProject proj;
    proj.name = customName.length > 0 ? customName : defaultName;
    proj.sourceFile = "source/sketch.d";
    proj.configFormat = ConfigFormat.sdl;
    proj.configPath = "duino.sdl";

    if (!selectBoardForProject(proj)) {
        writeln("Project initialization cancelled.");
        return 1;
    }

    saveProjectFiles(".", proj);
    if (exampleSlug.length > 0 || tldrMode) {
        string exErr;
        if (!applyInitExampleTemplate(proj, ".", exampleSlug, tldrMode, exErr)) {
            writefln("[ERROR] %s", exErr);
            return 1;
        }
    }
    try { writeFile("/tmp/.duino_last_init_dir", getcwd()); } catch (Exception) {}

    writeln("\n+------------------------------------------------------------+");
    writeln("|               PROJECT CREATED SUCCESSFULLY                 |");
    writeln("+------------------------------------------------------------+");
    writefln("  Project Folder : %s", getcwd());
    writefln("  Config File    : %s", buildPath(getcwd(), "duino.sdl"));
    writefln("  Dlang Sketch   : %s", buildPath(getcwd(), proj.sourceFile));
    if (exampleSlug.length > 0) {
        writefln("  Starter Sketch : %s (%s)", exampleSlug, tldrMode ? "TL;DR" : "Tutorial");
    }
    writefln("  Target Board   : %s (%s)", proj.boardName, proj.fqbn);
    writefln("  Locked HW ID   : %s", proj.hardwareId);
    writeln("+------------------------------------------------------------+");
    writeln("  Next: Edit source/sketch.d, then run 'duino flash' (or 'duino').");
    return 0;
}

int runStatusCommand(bool jsonMode, bool quickMode) {
    auto proj = loadProject(".");
    if (!proj.loaded) {
        if (jsonMode) {
            writeln(statusResultToJson(proj, getcwd(), false, DetectedBoard.init).toPrettyString());
        } else {
            writeln("No active Duino project found in this folder. Please run 'duino init'.");
        }
        return 1;
    }

    bool connected = false;
    DetectedBoard matchedBoard;
    DetectedBoard[] scannedBoards;
    bool locked = isProjectLocked(proj);

    if (quickMode) {
        auto ports = listSerialPortsOnly();
        if (ports.length > 0) {
            foreach (p; ports) {
                DetectedBoard b;
                b.port = p;
                readUdevProperties(b);
                scannedBoards ~= b;
                if (!locked || boardMatchesHardwareId(b, proj.hardwareId)) {
                    connected = true;
                    matchedBoard = b;
                    break;
                }
            }
            if (!connected && locked) {
                // Fallback if external UART bridge or silicon MAC needs full lookup
                bool needsDeepProbe = isMacAddressString(proj.hardwareId) || proj.fqbn.toLower.canFind("esp32");
                auto fullBoards = detectBoards(needsDeepProbe, false);
                if (fullBoards.length > 0) {
                    scannedBoards = fullBoards;
                    foreach (b; fullBoards) {
                        if (boardMatchesHardwareId(b, proj.hardwareId)) {
                            connected = true;
                            matchedBoard = b;
                            break;
                        }
                    }
                }
            }
        }
    } else {
        scannedBoards = detectBoards(true, false);
        foreach (b; scannedBoards) {
            if (!locked || boardMatchesHardwareId(b, proj.hardwareId)) {
                connected = true;
                matchedBoard = b;
                break;
            }
        }
    }

    string detectedHwId = "";
    if (!connected && locked && scannedBoards.length > 0) {
        detectedHwId = formatDetectedHardwareIds(scannedBoards);
    }

    ResourceMetrics lastRes;
    bool hasLastRes = loadLastBuildMetrics(".", proj.fqbn, lastRes);

    if (jsonMode) {
        writeln(statusResultToJson(proj, getcwd(), connected, matchedBoard, detectedHwId, hasLastRes, lastRes).toPrettyString());
        return 0;
    }

    writeln("\n+------------------------------------------------------------+");
    writefln("  Project        : %s (%s)", proj.name, formatConfigLabel(proj.configFormat));
    writefln("  Working Folder : %s", getcwd());
    writefln("  Source File    : %s", absolutePath(proj.sourceFile));
    writefln("  Target Board   : %s (%s)", proj.boardName, proj.fqbn);
    writefln("  Locked HW ID   : %s%s", proj.hardwareId, locked ? " [LOCKED]" : " [UNLOCKED]");
    if (connected) {
        writefln("  Connected      : YES on %s (%s)", matchedBoard.port, matchedBoard.runtime);
    } else if (locked && detectedHwId.length > 0) {
        writefln("  Connected      : MISMATCH (detected: %s)", detectedHwId);
    } else {
        writeln("  Connected      : NO");
    }
    if (hasLastRes) {
        bool useColor = environment.get("NO_COLOR", "").length == 0;
        if (lastRes.hasFlash) {
            string fMax = lastRes.flashMax > 0 ? (" / " ~ formatBytes(lastRes.flashMax)) : "";
            writefln("  Last Flash     : %s %3d%% (%s%s bytes)",
                formatMemoryBar(lastRes.flashPercent, 16, useColor),
                lastRes.flashPercent, formatBytes(lastRes.flashBytes), fMax);
        }
        if (lastRes.hasRam) {
            string rMax = lastRes.ramMax > 0 ? (" / " ~ formatBytes(lastRes.ramMax)) : "";
            writefln("  Last RAM       : %s %3d%% (%s%s bytes)",
                formatMemoryBar(lastRes.ramPercent, 16, useColor),
                lastRes.ramPercent, formatBytes(lastRes.ramBytes), rMax);
        }
    }
    writeln("+------------------------------------------------------------+");
    return 0;
}

int runBuildCommand(bool jsonMode, string targetProfile = "") {
    auto proj = loadProject(".");
    if (!proj.loaded) {
        if (jsonMode) {
            string err = "No active Duino project found in this folder. Please run 'duino init'.";
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("build");
            obj["stage"] = JSONValue("init");
            obj["target"] = JSONValue("");
            obj["resources"] = resourcesToJson(ResourceMetrics.init);
            obj["errors"] = JSONValue([JSONValue(err)]);
            obj["error"] = JSONValue(err);
            obj["message"] = JSONValue(err);
            obj["log"] = JSONValue("");
            writeln(obj.toPrettyString());
        } else {
            writeln("No active Duino project found in this folder. Please run 'duino init'.");
        }
        return 1;
    }
    if (targetProfile.strip.length > 0 && !applyTargetProfile(proj, targetProfile)) {
        string err = "Unknown target profile '" ~ targetProfile ~ "' in " ~ formatConfigLabel(proj.configFormat);
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("build");
            obj["stage"] = JSONValue("init");
            obj["error"] = JSONValue(err);
            obj["message"] = JSONValue(err);
            obj["errors"] = JSONValue([JSONValue(err)]);
            writeln(obj.toPrettyString());
        } else {
            writefln("[ERROR] %s", err);
        }
        return 1;
    }

    DetectedBoard target;
    target.chip = proj.boardName;
    target.fqbn = proj.fqbn;
    if (proj.hardwareId.canFind(":") && proj.fqbn.canFind("esp32")) {
        target.vendorId = "303a";
    }

    auto res = compileProject(target, proj.sourceFile, false, jsonMode, proj.libs, proj.gitLibs, proj.pathLibs);
    if (!res.ok && res.partitionOverflow && !jsonMode && res.suggestedFqbn.length > 0) {
        import core.sys.posix.unistd : isatty, STDIN_FILENO;
        if (isatty(STDIN_FILENO) != 0) {
            writeln("\n+------------------------------------------------------------+");
            writeln("|           ESP32 APP PARTITION OVERFLOW DETECTED            |");
            writeln("+------------------------------------------------------------+");
            writeln("  Your sketch exceeds the default 1.2 MB app partition");
            writeln("  (which reserves Flash space for OTA firmware updates).");
            writefln("  Switch project '%s' to the 3 MB 'huge_app' partition", proj.name);
            write("  and rebuild now? [Y/n]: ");
            stdout.flush();
            auto ans = readln().strip.toLower;
            if (ans.length == 0 || ans == "y" || ans == "yes") {
                proj.fqbn = res.suggestedFqbn;
                target.fqbn = proj.fqbn;
                saveProjectConfig(".", proj);
                writefln("[OK] Updated %s FQBN to '%s'. Rebuilding...",
                    formatConfigLabel(proj.configFormat), proj.fqbn);
                res = compileProject(target, proj.sourceFile, false, false, proj.libs, proj.gitLibs, proj.pathLibs);
            }
        }
    }
    if (jsonMode) {
        writeln(buildResultToJson("build", proj, res).toPrettyString());
    }
    return res.exitCode;
}

int runFlashProjectCommand(bool jsonMode = false, bool autoYes = false, string targetProfile = "") {
    auto proj = loadProject(".");
    if (!proj.loaded) {
        string err = "No active Duino project found in this folder. Please run 'duino init'.";
        if (jsonMode) {
            writeln(flashErrorToJson("", "init", err, "", "").toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }
    if (targetProfile.strip.length > 0 && !applyTargetProfile(proj, targetProfile)) {
        string err = "Unknown target profile '" ~ targetProfile ~ "' in " ~ formatConfigLabel(proj.configFormat);
        if (jsonMode) {
            writeln(flashErrorToJson(proj.name, "init", err, "", "").toPrettyString());
        } else {
            writefln("[ERROR] %s", err);
        }
        return 1;
    }

    if (!jsonMode) {
        writeln("\n+------------------------------------------------------------+");
        writefln("  Project        : %s (%s)", proj.name, formatConfigLabel(proj.configFormat));
        writefln("  Source File    : %s", absolutePath(proj.sourceFile));
        writefln("  Target Board   : %s (%s)", proj.boardName, proj.fqbn);
        writefln("  Required HW ID : %s", proj.hardwareId);
        writeln("+------------------------------------------------------------+");
    }

    bool needDeepEspCheck = proj.fqbn.toLower.canFind("esp32") || isMacAddressString(proj.hardwareId);
    auto boards = detectBoards(needDeepEspCheck, !jsonMode);
    auto verify = verifyFlashTarget(proj.hardwareId, proj.fqbn, boards);

    if (!verify.ok) {
        if (jsonMode) {
            writeln(flashErrorToJson(
                proj.name, verify.stage, verify.error,
                verify.expectedHardwareId, verify.detectedHardwareId
            ).toPrettyString());
        } else if (verify.stage == "detect") {
            writeln("[ERROR] No microcontroller boards are currently plugged in via USB.");
            writeln("        Tip: For a fresh Pico or native-USB board, try holding BOOTSEL/BOOT while plugging in, or try a different data USB cable/port.");
            writefln("        Expected: %s (ID: %s)", proj.boardName, proj.hardwareId);
            writeln("        Please make sure the target board is plugged in, or enter the correct project directory for this board.");
        } else {
            writeln("============================================================");
            writeln("[ERROR] TARGET BOARD MISMATCH — FLASH ABORTED!");
            writeln("============================================================");
            writefln("  This project ('%s') targets:", proj.name);
            writefln("    Target Board : %s", proj.boardName);
            writefln("    Target HW ID : %s", verify.expectedHardwareId);
            writeln("\n  Currently plugged-in board(s) do NOT match:");
            foreach (b; boards) {
                writefln("    - %s : %s (ID: %s)", b.port, b.chip, boardHardwareId(b));
            }
            writeln("\n  Please make sure the target board is plugged in, or enter the correct project directory for this board.");
            writeln("============================================================");
        }
        return 1;
    }

    DetectedBoard matchedBoard = verify.matchedBoard;

    if (matchedBoard.hasUserFiles && matchedBoard.mountPoint.length > 0) {
        backupBoardFiles(matchedBoard, jsonMode);
    }

    if (jsonMode) {
        auto res = compileProject(matchedBoard, proj.sourceFile, true, true, proj.libs, proj.gitLibs, proj.pathLibs);
        writeln(flashResultToJson(proj, res, verify.expectedHardwareId, verify.detectedHardwareId).toPrettyString());
        return res.exitCode;
    }

    writefln("[OK] Verified target board '%s' (ID: %s) on %s!",
        matchedBoard.chip, verify.detectedHardwareId, matchedBoard.port);

    auto res = compileProject(matchedBoard, proj.sourceFile, true, false, proj.libs, proj.gitLibs, proj.pathLibs);
    if (!res.ok && res.partitionOverflow && res.suggestedFqbn.length > 0) {
        import core.sys.posix.unistd : isatty, STDIN_FILENO;
        if (autoYes || isatty(STDIN_FILENO) != 0) {
            bool doSwitch = autoYes;
            if (!autoYes) {
                writeln("\n+------------------------------------------------------------+");
                writeln("|           ESP32 APP PARTITION OVERFLOW DETECTED            |");
                writeln("+------------------------------------------------------------+");
                writeln("  Your sketch exceeds the default 1.2 MB app partition");
                writeln("  (which reserves Flash space for OTA firmware updates).");
                writefln("  Switch project '%s' to the 3 MB 'huge_app' partition", proj.name);
                write("  and flash now? [Y/n]: ");
                stdout.flush();
                auto ans = readln().strip.toLower;
                doSwitch = (ans.length == 0 || ans == "y" || ans == "yes");
            }
            if (doSwitch) {
                proj.fqbn = res.suggestedFqbn;
                matchedBoard.fqbn = proj.fqbn;
                saveProjectConfig(".", proj);
                writefln("[OK] Updated %s FQBN to '%s'. Rebuilding and flashing...",
                    formatConfigLabel(proj.configFormat), proj.fqbn);
                res = compileProject(matchedBoard, proj.sourceFile, true, false, proj.libs, proj.gitLibs, proj.pathLibs);
            }
        }
    }
    return res.exitCode;
}

int runLockCommand(string[] args, bool jsonMode, bool quickMode) {
    import core.sys.posix.unistd : isatty, STDIN_FILENO;

    auto proj = loadProject(".");
    if (!proj.loaded) {
        string err = "No active Duino project found in this folder. Please run 'duino init'.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("lock");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    string target = cliFlagValue(args, "--hardware-id");
    if (target.length == 0) target = cliFlagValue(args, "--mac");
    if (target.length == 0) target = cliFlagValue(args, "--serial");
    if (target.length == 0) target = cliFlagValue(args, "--port");
    if (target.length == 0) target = firstPositionalArg(args);

    auto boards = detectBoards(!quickMode, !jsonMode);
    DetectedBoard chosen;

    if (target.length == 0 && boards.length > 1 && !jsonMode && isatty(STDIN_FILENO) != 0) {
        printBoards(boards);
        writef("\nSelect board to lock to project \"%s\" [1-%d]: ", proj.name, boards.length);
        stdout.flush();
        size_t idx = 0;
        try { idx = readln().strip.to!size_t; } catch (Exception) {}
        if (idx < 1 || idx > boards.length) {
            writeln("Lock cancelled.");
            return 1;
        }
        chosen = boards[idx - 1];
    } else {
        auto res = resolveBoardForLock(boards, target);
        if (!res.ok) {
            if (jsonMode) {
                JSONValue obj = JSONValue(cast(JSONValue[string]) null);
                obj["ok"] = JSONValue(false);
                obj["command"] = JSONValue("lock");
                obj["error"] = JSONValue(res.error);
                writeln(obj.toPrettyString());
            } else {
                writefln("[ERROR] %s", res.error);
                if (boards.length > 0) {
                    printBoards(boards);
                }
            }
            return 1;
        }
        chosen = res.board;
    }

    string hwId = boardHardwareId(chosen);
    if (hwId.length == 0) {
        string err = "Selected port '" ~ chosen.port ~ "' has no MAC address, USB serial number, or VID:PID to lock against.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("lock");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writefln("[ERROR] %s", err);
        }
        return 1;
    }
    proj.hardwareId = hwId;
    proj.port = chosen.port;
    if (chosen.chip.length > 0) {
        proj.boardName = chosen.chip;
    }
    bool hasConcreteDetectedFqbn = chosen.fqbn.length > 0 && !chosen.fqbn.canFind("esp32_family");
    auto chipLow = chosen.chip.toLower;
    bool hasChipMatch = chipLow.canFind("esp32-s3") || chipLow.canFind("esp32-c3") ||
                        chipLow.canFind("esp32-c6") || chipLow.canFind("esp32") ||
                        chipLow.canFind("rp2040") || chipLow.canFind("pico") || chipLow.canFind("uno");
    string inferred = inferFqbn(chosen);
    if (inferred.length > 0 && !inferred.canFind("esp32_family")) {
        bool projHasConcreteFqbn = proj.fqbn.length > 0 && !proj.fqbn.canFind("esp32_family");
        if (!projHasConcreteFqbn) {
            proj.fqbn = inferred;
        } else if ((hasConcreteDetectedFqbn || hasChipMatch) && !proj.fqbn.startsWith(inferred)) {
            bool projHasCustomOpts = proj.fqbn.split(":").length > 3;
            if (!projHasCustomOpts || baseFqbnOf(proj.fqbn) != baseFqbnOf(inferred)) {
                proj.fqbn = inferred;
            }
        }
    }

    saveProjectConfig(".", proj);

    if (jsonMode) {
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(true);
        obj["command"] = JSONValue("lock");
        obj["locked"] = JSONValue(isProjectLocked(proj));
        obj["hardware_id"] = JSONValue(proj.hardwareId);
        obj["port"] = JSONValue(proj.port);
        obj["fqbn"] = JSONValue(proj.fqbn);
        obj["board_name"] = JSONValue(proj.boardName);
        obj["config_format"] = JSONValue(formatConfigLabel(proj.configFormat));
        obj["project"] = projectToJson(proj);
        writeln(obj.toPrettyString());
    } else {
        writefln("[OK] Locked project '%s' (%s) to %s (ID: %s on %s, FQBN: %s).",
            proj.name, formatConfigLabel(proj.configFormat), proj.boardName,
            proj.hardwareId, proj.port, proj.fqbn);
    }
    return 0;
}

int runUnlockCommand(bool jsonMode) {
    auto proj = loadProject(".");
    if (!proj.loaded) {
        string err = "No active Duino project found in this folder. Please run 'duino init'.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("unlock");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    proj.hardwareId = "any";
    proj.port = "auto";
    saveProjectConfig(".", proj);

    if (jsonMode) {
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(true);
        obj["command"] = JSONValue("unlock");
        obj["locked"] = JSONValue(false);
        obj["hardware_id"] = JSONValue(proj.hardwareId);
        obj["port"] = JSONValue(proj.port);
        obj["config_format"] = JSONValue(formatConfigLabel(proj.configFormat));
        obj["project"] = projectToJson(proj);
        writeln(obj.toPrettyString());
    } else {
        writefln("[OK] Unlocked project '%s' (%s) — hardware_id set to 'any', port set to 'auto'.",
            proj.name, formatConfigLabel(proj.configFormat));
    }
    return 0;
}

private string[string] queryInstalledArduinoLibs(out string[string] installDirsOut) {
    string[string] versions;
    auto cli = findArduinoCli();
    auto listRes = execute([cli, "lib", "list", "--format", "json"]);
    if (listRes.status == 0) {
        try {
            auto lroot = parseJSON(listRes.output);
            if ("installed_libraries" in lroot && lroot["installed_libraries"].type == JSONType.array) {
                foreach (item; lroot["installed_libraries"].array) {
                    if ("library" !in item) continue;
                    auto lib = item["library"];
                    string name = ("name" in lib) ? lib["name"].str : "";
                    string ver = ("version" in lib) ? lib["version"].str : "";
                    string dir = ("install_dir" in lib) ? lib["install_dir"].str : "";
                    if (name.length > 0) {
                        versions[name] = ver;
                        if (dir.length > 0) installDirsOut[name] = dir;
                    }
                }
            }
        } catch (Exception) {}
    }
    return versions;
}

private string[] discoverInstalledLibHeaders(string libName, string[string] installDirs) {
    string[] headerPaths;
    if (libName in installDirs) {
        string incRoot = buildPath(installDirs[libName], "src");
        if (!exists(incRoot) || !isDir(incRoot)) {
            incRoot = installDirs[libName];
        }
        if (exists(incRoot) && isDir(incRoot)) {
            foreach (entry; dirEntries(incRoot, SpanMode.shallow)) {
                if (entry.isFile && (entry.name.endsWith(".h") || entry.name.endsWith(".hpp"))) {
                    headerPaths ~= entry.name;
                }
            }
        }
    }
    return headerPaths;
}

private bool isLibInProject(DuinoProject proj, string nameOrSlug) {
    if (!proj.loaded) return false;
    string targetSlug = sanitizeLibSlug(nameOrSlug);
    foreach (k, _; proj.libs) {
        if (k.toLower == nameOrSlug.toLower || sanitizeLibSlug(k) == targetSlug) return true;
        CuratedLibrary cur;
        if (findCuratedLibrary(k, cur) && cur.slug == targetSlug) return true;
    }
    foreach (k, _; proj.gitLibs) {
        if (k.toLower == nameOrSlug.toLower || sanitizeLibSlug(k) == targetSlug) return true;
    }
    foreach (k, _; proj.pathLibs) {
        if (k.toLower == nameOrSlug.toLower || sanitizeLibSlug(k) == targetSlug) return true;
    }
    return false;
}

int runLibSearchCommand(string query, string categoryFilter, bool jsonMode) {
    auto proj = loadProject(".");
    string[string] installDirs;
    auto sysInstalled = queryInstalledArduinoLibs(installDirs);
    string qLow = query.strip.toLower;
    string catLow = categoryFilter.strip.toLower;

    JSONValue[] resultsJson;
    struct SearchEntry {
        string slug;
        string name;
        string cleanName;
        string versionStr;
        string author;
        string description;
        string category;
        string voltage;
        string protocol;
        bool curated;
        bool installed;
    }
    SearchEntry[] entries;
    bool[string] seenNames;

    // 1. Curated Top-16 catalog
    foreach (cur; allCuratedLibraries()) {
        if (catLow.length > 0 && !cur.category.toLower.canFind(catLow)) continue;
        bool match = (qLow.length == 0) ||
                     cur.slug.canFind(qLow) ||
                     cur.arduinoName.toLower.canFind(qLow) ||
                     cur.cleanName.toLower.canFind(qLow) ||
                     cur.category.toLower.canFind(qLow) ||
                     cur.summary.toLower.canFind(qLow) ||
                     cur.protocolBadge.toLower.canFind(qLow);
        if (!match) {
            CuratedLibrary aliasMatch;
            if (findCuratedLibrary(qLow, aliasMatch) && aliasMatch.slug == cur.slug) {
                match = true;
            }
        }
        if (match) {
            seenNames[cur.arduinoName.toLower] = true;
            bool inProj = isLibInProject(proj, cur.arduinoName) || isLibInProject(proj, cur.slug);
            bool cached = (cur.arduinoName in sysInstalled) != null;
            bool inst = proj.loaded ? inProj : cached;
            entries ~= SearchEntry(
                cur.slug, cur.arduinoName, cur.cleanName, cur.defaultVersion,
                "Duino Curated", cur.summary, cur.category, cur.voltageBadge,
                cur.protocolBadge, true, inst
            );
            auto jObj = curatedLibraryToJson(cur, inst, false);
            jObj["in_project"] = JSONValue(inProj);
            jObj["cached"] = JSONValue(cached);
            jObj["author"] = JSONValue("Duino Curated");
            resultsJson ~= jObj;
        }
    }

    // 2. Arduino Library Registry (`arduino-cli lib search`) — only query the full
    //    7,000+ library registry when the user provides a search query, so empty-query
    //    category pill browsing stays instant (<10ms) with the curated catalog.
    if (query.strip.length > 0) {
        auto cli = findArduinoCli();
        string[] searchCmd = [cli, "lib", "search", query.strip, "--format", "json"];
        auto res = execute(searchCmd);
        if (res.status == 0) {
            try {
                auto root = parseJSON(res.output);
                if ("libraries" in root && root["libraries"].type == JSONType.array) {
                    foreach (lib; root["libraries"].array) {
                        string name = ("name" in lib) ? lib["name"].str : "";
                        if (name.length == 0) continue;
                        string ver = "";
                        string author = "Arduino Community";
                        string desc = "";
                        string rawCat = "";
                        if ("latest" in lib && lib["latest"].type == JSONType.object) {
                            auto lat = lib["latest"];
                            if ("version" in lat) ver = lat["version"].str;
                            if ("author" in lat) author = lat["author"].str;
                            if ("sentence" in lat) desc = lat["sentence"].str;
                            if ("category" in lat) rawCat = lat["category"].str;
                        }
                        if (ver.length == 0) continue;
                        if (name.toLower in seenNames) {
                            // Update curated entry with registry's latest version & author if present
                            foreach (ref e; entries) {
                                if (e.name.toLower == name.toLower) {
                                    e.versionStr = ver;
                                    e.author = author;
                                }
                            }
                            foreach (ref j; resultsJson) {
                                if (j["name"].str.toLower == name.toLower) {
                                    j["latest_version"] = JSONValue(ver);
                                    j["author"] = JSONValue(author);
                                }
                            }
                            continue;
                        }
                        string cat = classifyLibraryCategory(name, desc, rawCat);
                        if (catLow.length > 0 && !cat.toLower.canFind(catLow)) continue;
                        seenNames[name.toLower] = true;
                        string slug = sanitizeLibSlug(name);
                        bool inProj = isLibInProject(proj, name);
                        bool cached = (name in sysInstalled) != null;
                        bool inst = proj.loaded ? inProj : cached;
                        entries ~= SearchEntry(slug, name, name, ver, author, desc, cat, "Check 3.3V vs 5V", "Arduino C++", false, inst);

                        JSONValue jObj = JSONValue(cast(JSONValue[string]) null);
                        jObj["slug"] = JSONValue(slug);
                        jObj["name"] = JSONValue(name);
                        jObj["clean_name"] = JSONValue(name);
                        jObj["category"] = JSONValue(cat);
                        jObj["latest_version"] = JSONValue(ver);
                        jObj["author"] = JSONValue(author);
                        jObj["voltage"] = JSONValue("Check 3.3V vs 5V");
                        jObj["protocol"] = JSONValue("Arduino C++");
                        jObj["description"] = JSONValue(desc);
                        jObj["curated"] = JSONValue(false);
                        jObj["installed"] = JSONValue(inst);
                        jObj["in_project"] = JSONValue(inProj);
                        jObj["cached"] = JSONValue(cached);
                        jObj["image"] = JSONValue("qrc:/assets/modules/generic.jpg");
                        jObj["import_module"] = JSONValue("lib_" ~ slug);
                        resultsJson ~= jObj;
                    }
                }
            } catch (Exception) {}
        }
    }

    if (jsonMode) {
        JSONValue outObj = JSONValue(cast(JSONValue[string]) null);
        outObj["ok"] = JSONValue(true);
        outObj["command"] = JSONValue("lib search");
        outObj["query"] = JSONValue(query);
        outObj["categories"] = JSONValue([
            JSONValue("Sensors"),
            JSONValue("Physical Output"),
            JSONValue("Display"),
            JSONValue("Communication")
        ]);
        outObj["results"] = JSONValue(resultsJson);
        writeln(outObj.toPrettyString());
        return 0;
    }

    if (entries.length == 0) {
        writefln("No libraries found matching \"%s\".", query);
        return 0;
    }

    size_t limit = min(entries.length, 20);
    writefln("\nLibraries matching \"%s\" (%d shown of %d):", query, limit, entries.length);
    foreach (i; 0 .. limit) {
        auto e = entries[i];
        string curTag = e.curated ? " [Curated UFCS]" : "";
        string instTag = e.installed ? " [Installed]" : "";
        string title = (e.cleanName != e.name) ? (e.cleanName ~ " (" ~ e.name ~ ")") : e.name;
        writefln("  [%2d] [%s]%s%s %s @ %s", i + 1, e.category, curTag, instTag, title, e.versionStr);
        writefln("       %s | %s — %s", e.protocol, e.voltage, e.description);
    }
    return 0;
}

int runLibListCommand(bool jsonMode) {
    auto proj = loadProject(".");
    if (!proj.loaded) {
        string err = "No active Duino project found in this folder. Please run 'duino init'.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("lib list");
            obj["error"] = JSONValue(err);
            obj["libraries"] = JSONValue((JSONValue[]).init);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    string[string] installDirs;
    auto sysInstalled = queryInstalledArduinoLibs(installDirs);
    JSONValue[] arr;

    foreach (libName, libVer; proj.libs) {
        CuratedLibrary cur;
        bool isCur = findCuratedLibrary(libName, cur);
        string slug = isCur ? cur.slug : sanitizeLibSlug(libName);
        string cat = isCur ? cur.category : classifyLibraryCategory(libName);
        string clean = isCur ? cur.cleanName : libName;
        string pathStr = (libName in installDirs) ? installDirs[libName] : buildPath("source", "lib_" ~ slug ~ ".d");
        string verStr = libVer.length > 0 ? libVer : ((libName in sysInstalled) ? sysInstalled[libName] : (isCur ? cur.defaultVersion : "latest"));

        JSONValue item = JSONValue(cast(JSONValue[string]) null);
        item["name"] = JSONValue(libName);
        item["clean_name"] = JSONValue(clean);
        item["slug"] = JSONValue(slug);
        item["version"] = JSONValue(verStr);
        item["latest_version"] = JSONValue(verStr);
        item["type"] = JSONValue("registry");
        item["category"] = JSONValue(cat);
        item["curated"] = JSONValue(isCur);
        item["installed"] = JSONValue(true);
        item["voltage"] = JSONValue(isCur ? cur.voltageBadge : "Check 3.3V vs 5V");
        item["protocol"] = JSONValue(isCur ? cur.protocolBadge : "Arduino C++");
        item["description"] = JSONValue(isCur ? cur.summary : "Arduino registry library");
        item["image"] = JSONValue(isCur ? ("qrc:/assets/modules/" ~ cur.slug ~ ".jpg") : "qrc:/assets/modules/generic.jpg");
        item["import_module"] = JSONValue("lib_" ~ slug);
        item["path"] = JSONValue(pathStr);
        arr ~= item;
    }

    foreach (libName, gSpec; proj.gitLibs) {
        string slug = sanitizeLibSlug(libName);
        string cloneDir = buildPath(".duino", "libs", slug);
        JSONValue item = JSONValue(cast(JSONValue[string]) null);
        item["name"] = JSONValue(libName);
        item["clean_name"] = JSONValue(libName);
        item["slug"] = JSONValue(slug);
        item["version"] = JSONValue(gSpec.tag.length > 0 ? gSpec.tag : "git");
        item["type"] = JSONValue("git");
        item["url"] = JSONValue(gSpec.url);
        item["tag"] = JSONValue(gSpec.tag);
        item["category"] = JSONValue(classifyLibraryCategory(libName));
        item["curated"] = JSONValue(false);
        item["path"] = JSONValue(cloneDir);
        arr ~= item;
    }

    foreach (libName, localPath; proj.pathLibs) {
        string slug = sanitizeLibSlug(libName);
        JSONValue item = JSONValue(cast(JSONValue[string]) null);
        item["name"] = JSONValue(libName);
        item["clean_name"] = JSONValue(libName);
        item["slug"] = JSONValue(slug);
        item["version"] = JSONValue("local");
        item["type"] = JSONValue("path");
        item["category"] = JSONValue(classifyLibraryCategory(libName));
        item["curated"] = JSONValue(false);
        item["path"] = JSONValue(localPath);
        arr ~= item;
    }

    if (jsonMode) {
        JSONValue outObj = JSONValue(cast(JSONValue[string]) null);
        outObj["ok"] = JSONValue(true);
        outObj["command"] = JSONValue("lib list");
        outObj["project"] = JSONValue(proj.name);
        outObj["libraries"] = JSONValue(arr);
        writeln(outObj.toPrettyString());
        return 0;
    }

    writefln("\nLibraries in project '%s' (%s):", proj.name, formatConfigLabel(proj.configFormat));
    if (arr.length == 0) {
        writeln("  (none) Run 'duino lib add <name>' to add a library.");
        return 0;
    }
    foreach (i, item; arr) {
        writefln("  [%d] [%s] %s @ %s (%s) -> import lib_%s;",
            i + 1, item["category"].str, item["clean_name"].str,
            item["version"].str, item["type"].str, item["slug"].str);
    }
    return 0;
}

int runLibInfoCommand(string targetName, bool tldrMode, bool jsonMode) {
    string q = targetName.strip;
    if (q.length == 0) {
        string err = "Usage: duino lib info <library-name> [--tldr] [--json]";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("lib info");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    auto proj = loadProject(".");
    CuratedLibrary cur;
    if (findCuratedLibrary(q, cur)) {
        bool inst = isLibInProject(proj, cur.arduinoName) || isLibInProject(proj, cur.slug);
        if (jsonMode) {
            auto obj = curatedLibraryToJson(cur, inst, tldrMode);
            obj["ok"] = JSONValue(true);
            obj["command"] = JSONValue("lib info");
            writeln(obj.toPrettyString());
            return 0;
        }
        writeln("\n+============================================================+");
        writefln("  %s", cur.cleanName);
        writeln("+============================================================+");
        writefln("  Arduino Lib  : %s @ %s", cur.arduinoName, cur.defaultVersion);
        writefln("  Category     : %s [Curated UFCS]", cur.category);
        writefln("  Voltage      : %s", cur.voltageBadge);
        writefln("  Protocol     : %s", cur.protocolBadge);
        writefln("  Dlang Import : import lib_%s;", cur.slug);
        writefln("  Summary      : %s", cur.summary);
        writeln("+------------------------------------------------------------+");
        writefln("  Example Sketch (%s):", tldrMode ? "TL;DR Clean Code" : "Tutorial Annotated");
        writeln("+------------------------------------------------------------+");
        write(renderExampleCode(cur.tutorialExample, tldrMode));
        writeln("+============================================================+");
        return 0;
    }

    // Query Arduino Registry for non-curated library info
    auto cli = findArduinoCli();
    auto res = execute([cli, "lib", "search", q, "--format", "json"]);
    if (res.status == 0) {
        try {
            auto root = parseJSON(res.output);
            if ("libraries" in root && root["libraries"].type == JSONType.array && root["libraries"].array.length > 0) {
                auto lib = root["libraries"].array[0];
                foreach (cand; root["libraries"].array) {
                    if (("name" in cand) && cand["name"].str.toLower == q.toLower) {
                        lib = cand;
                        break;
                    }
                }
                string name = ("name" in lib) ? lib["name"].str : q;
                string ver = "1.0.0";
                string author = "Unknown";
                string desc = "";
                string rawCat = "";
                if ("latest" in lib && lib["latest"].type == JSONType.object) {
                    auto lat = lib["latest"];
                    if ("version" in lat) ver = lat["version"].str;
                    if ("author" in lat) author = lat["author"].str;
                    if ("sentence" in lat) desc = lat["sentence"].str;
                    if ("category" in lat) rawCat = lat["category"].str;
                }
                string slug = sanitizeLibSlug(name);
                string cat = classifyLibraryCategory(name, desc, rawCat);
                bool inst = isLibInProject(proj, name);
                string sampleTut =
                    "module sketch;\n\nimport duino;\nimport lib_" ~ slug ~ ";\n\n" ~
                    "// [TUTORIAL] Create a handle for " ~ name ~ "\n" ~
                    "auto dev = " ~ slug ~ "();\n\n" ~
                    "void setup() {\n    // [TUTORIAL] Initialize the device\n    dev.begin;\n}\n\n" ~
                    "void loop() {\n    // [TUTORIAL] Poll or read device state\n    dev.poll;\n}\n\nmixin DuinoMain;\n";

                if (jsonMode) {
                    JSONValue obj = JSONValue(cast(JSONValue[string]) null);
                    obj["ok"] = JSONValue(true);
                    obj["command"] = JSONValue("lib info");
                    obj["slug"] = JSONValue(slug);
                    obj["name"] = JSONValue(name);
                    obj["clean_name"] = JSONValue(name);
                    obj["category"] = JSONValue(cat);
                    obj["latest_version"] = JSONValue(ver);
                    obj["author"] = JSONValue(author);
                    obj["voltage"] = JSONValue("Check 3.3V vs 5V");
                    obj["protocol"] = JSONValue("Arduino C++");
                    obj["description"] = JSONValue(desc);
                    obj["curated"] = JSONValue(false);
                    obj["installed"] = JSONValue(inst);
                    obj["image"] = JSONValue("qrc:/assets/modules/generic.jpg");
                    obj["import_module"] = JSONValue("lib_" ~ slug);
                    obj["tutorial_code"] = JSONValue(renderExampleCode(sampleTut, false));
                    obj["tldr_code"] = JSONValue(renderExampleCode(sampleTut, true));
                    obj["example_code"] = JSONValue(renderExampleCode(sampleTut, tldrMode));
                    writeln(obj.toPrettyString());
                    return 0;
                }

                writeln("\n+============================================================+");
                writefln("  %s (@ %s by %s)", name, ver, author);
                writeln("+============================================================+");
                writefln("  Category     : %s", cat);
                writefln("  Dlang Import : import lib_%s;", slug);
                writefln("  Summary      : %s", desc);
                writeln("+------------------------------------------------------------+");
                write(renderExampleCode(sampleTut, tldrMode));
                writeln("+============================================================+");
                return 0;
            }
        } catch (Exception) {}
    }

    string err = "Library not found: " ~ q;
    if (jsonMode) {
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(false);
        obj["command"] = JSONValue("lib info");
        obj["error"] = JSONValue(err);
        writeln(obj.toPrettyString());
    } else {
        writefln("[ERROR] %s", err);
    }
    return 1;
}

int runLibRemoveCommand(string targetName, bool jsonMode) {
    auto proj = loadProject(".");
    if (!proj.loaded) {
        string err = "No active Duino project found in this folder. Please run 'duino init'.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("lib remove");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    string q = targetName.strip;
    if (q.length == 0) {
        string err = "Please specify a library name to remove (e.g. 'duino lib remove Servo').";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("lib remove");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    string qLow = q.toLower;
    string qSlug = sanitizeLibSlug(q);
    CuratedLibrary curMatch;
    bool hasCur = findCuratedLibrary(q, curMatch);

    string removedKey;
    string removedType;

    foreach (k, _; proj.libs) {
        if (k.toLower == qLow || sanitizeLibSlug(k) == qSlug || (hasCur && k.toLower == curMatch.arduinoName.toLower)) {
            removedKey = k;
            removedType = "registry";
            break;
        }
    }
    if (removedKey.length == 0) {
        foreach (k, _; proj.gitLibs) {
            if (k.toLower == qLow || sanitizeLibSlug(k) == qSlug) {
                removedKey = k;
                removedType = "git";
                break;
            }
        }
    }
    if (removedKey.length == 0) {
        foreach (k, _; proj.pathLibs) {
            if (k.toLower == qLow || sanitizeLibSlug(k) == qSlug) {
                removedKey = k;
                removedType = "path";
                break;
            }
        }
    }

    if (removedKey.length == 0) {
        string err = "Library '" ~ q ~ "' is not present in project '" ~ proj.name ~ "'.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("lib remove");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writefln("[ERROR] %s", err);
        }
        return 1;
    }

    if (removedType == "registry") proj.libs.remove(removedKey);
    else if (removedType == "git") proj.gitLibs.remove(removedKey);
    else if (removedType == "path") proj.pathLibs.remove(removedKey);

    saveProjectConfig(".", proj);

    // Clean up generated companion wrapper files in source/
    string rawSlug = sanitizeLibSlug(removedKey);
    string[] slugsToClean = [rawSlug];
    CuratedLibrary cRem;
    if (findCuratedLibrary(removedKey, cRem) && cRem.slug != rawSlug) {
        slugsToClean ~= cRem.slug;
    }
    foreach (s; slugsToClean) {
        foreach (f; [buildPath("source", "lib_" ~ s ~ ".d"), buildPath("source", "lib_" ~ s ~ "_bridge.cpp")]) {
            if (exists(f)) {
                try { remove(f); } catch (Exception) {}
            }
        }
    }

    if (jsonMode) {
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(true);
        obj["command"] = JSONValue("lib remove");
        obj["removed"] = JSONValue(removedKey);
        obj["type"] = JSONValue(removedType);
        obj["project"] = projectToJson(proj);
        writeln(obj.toPrettyString());
    } else {
        writefln("[OK] Removed library '%s' (%s) from %s.", removedKey, removedType, formatConfigLabel(proj.configFormat));
    }
    return 0;
}

int runLibUpdateCommand(string targetName, bool jsonMode) {
    auto proj = loadProject(".");
    if (!proj.loaded) {
        string err = "No active Duino project found in this folder. Please run 'duino init'.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("lib update");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    auto cli = findArduinoCli();
    JSONValue[] updatedArr;
    string qLow = targetName.strip.toLower;
    string qSlug = sanitizeLibSlug(targetName);

    string[] keys;
    foreach (k, _; proj.libs) keys ~= k;

    foreach (libName; keys) {
        if (qLow.length > 0 && libName.toLower != qLow && sanitizeLibSlug(libName) != qSlug) {
            continue;
        }
        CuratedLibrary cur;
        bool isCur = findCuratedLibrary(libName, cur);
        string latestVer = proj.libs[libName];

        auto sRes = execute([cli, "lib", "search", libName, "--format", "json"]);
        if (sRes.status == 0) {
            try {
                auto root = parseJSON(sRes.output);
                if ("libraries" in root && root["libraries"].type == JSONType.array) {
                    foreach (lib; root["libraries"].array) {
                        if (("name" in lib) && lib["name"].str.toLower == libName.toLower) {
                            if ("latest" in lib && "version" in lib["latest"]) {
                                latestVer = lib["latest"]["version"].str;
                            }
                            break;
                        }
                    }
                }
            } catch (Exception) {}
        }

        if (!isCur || !cur.headerOnlyBuiltin) {
            string spec = latestVer.length > 0 ? (libName ~ "@" ~ latestVer) : libName;
            auto instRes = execute([cli, "lib", "install", spec]);
            if (instRes.status != 0 && !(isCur && cur.headerOnlyBuiltin)) {
                if (jsonMode) {
                    JSONValue errObj = JSONValue(cast(JSONValue[string]) null);
                    errObj["ok"] = JSONValue(false);
                    errObj["command"] = JSONValue("lib update");
                    errObj["error"] = JSONValue("Failed to update library: " ~ libName);
                    writeln(errObj.toPrettyString());
                } else {
                    writefln("[ERROR] Failed to update library '%s'.", libName);
                }
                return 1;
            }
        }
        string oldVer = proj.libs[libName];
        proj.libs[libName] = latestVer;
        generateLibraryBridgeFiles(".", libName, latestVer, null, true);

        JSONValue uItem = JSONValue(cast(JSONValue[string]) null);
        uItem["name"] = JSONValue(libName);
        uItem["previous_version"] = JSONValue(oldVer);
        uItem["version"] = JSONValue(latestVer);
        updatedArr ~= uItem;
    }

    // Also pull any gitLibs
    foreach (libName, gSpec; proj.gitLibs) {
        if (qLow.length > 0 && libName.toLower != qLow && sanitizeLibSlug(libName) != qSlug) continue;
        string cloneDir = buildPath(".duino", "libs", sanitizeLibSlug(libName));
        if (exists(cloneDir)) {
            execute(["git", "-C", cloneDir, "pull"]);
        }
        JSONValue uItem = JSONValue(cast(JSONValue[string]) null);
        uItem["name"] = JSONValue(libName);
        uItem["previous_version"] = JSONValue(gSpec.tag.length > 0 ? gSpec.tag : "git");
        uItem["version"] = JSONValue(gSpec.tag.length > 0 ? gSpec.tag : "git");
        updatedArr ~= uItem;
    }

    saveProjectConfig(".", proj);

    if (jsonMode) {
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(true);
        obj["command"] = JSONValue("lib update");
        obj["updated"] = JSONValue(updatedArr);
        obj["project"] = projectToJson(proj);
        writeln(obj.toPrettyString());
    } else {
        writefln("[OK] Updated %d library dependency(s) in %s.", updatedArr.length, formatConfigLabel(proj.configFormat));
    }
    return 0;
}

int runAddLibraryCommand(string queryArg = "", string[] fullArgs = null, bool jsonMode = false, bool loadExample = false, bool tldrMode = false) {
    import core.sys.posix.unistd : isatty, STDIN_FILENO;

    auto proj = loadProject(".");
    if (!proj.loaded) {
        string err = "No active Duino project found in this folder. Please run 'duino init'.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("lib add");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    string gitUrl = fullArgs.length > 0 ? cliFlagValue(fullArgs, "--git").strip : "";
    string localPath = fullArgs.length > 0 ? cliFlagValue(fullArgs, "--path").strip : "";
    string explicitTag = fullArgs.length > 0 ? cliFlagValue(fullArgs, "--tag").strip : "";
    if (explicitTag.length == 0 && fullArgs.length > 0) {
        explicitTag = cliFlagValue(fullArgs, "--branch").strip;
    }
    string explicitVer = fullArgs.length > 0 ? cliFlagValue(fullArgs, "--version").strip : "";

    // Also allow positional URL (`https://...` or `*.git`) or local path (`./...` or `/...`)
    if (gitUrl.length == 0 && (queryArg.startsWith("http://") || queryArg.startsWith("https://") || queryArg.startsWith("git@") || queryArg.endsWith(".git"))) {
        gitUrl = queryArg;
        queryArg = cliFlagValue(fullArgs, "--name").strip;
    } else if (localPath.length == 0 && (queryArg.startsWith("./") || queryArg.startsWith("../") || queryArg.startsWith("/")) && exists(queryArg) && isDir(queryArg)) {
        localPath = queryArg;
        queryArg = cliFlagValue(fullArgs, "--name").strip;
    }

    // 1. Add Git Dependency (`--git <url> [--tag <tag>]`)
    if (gitUrl.length > 0) {
        auto hashIdx = gitUrl.indexOf('#');
        if (hashIdx > 0 && explicitTag.length == 0) {
            explicitTag = gitUrl[hashIdx + 1 .. $];
            gitUrl = gitUrl[0 .. hashIdx];
        }
        string libName = queryArg.strip;
        if (libName.length == 0) libName = cliFlagValue(fullArgs, "--name").strip;
        if (libName.length == 0) {
            libName = baseName(gitUrl);
            if (libName.endsWith(".git")) libName = libName[0 .. $ - 4];
            if (libName.length == 0) libName = "git_lib";
        }

        string slug = sanitizeLibSlug(libName);
        string cloneDir = buildPath(".duino", "libs", slug);
        if (exists(cloneDir)) {
            try { rmdirRecurse(cloneDir); } catch (Exception) {}
        }
        mkdirRecurse(buildPath(".duino", "libs"));
        string[] gitCmd = ["git", "clone", "--depth", "1"];
        if (explicitTag.length > 0) gitCmd ~= ["--branch", explicitTag];
        gitCmd ~= [gitUrl, cloneDir];

        auto gRes = execute(gitCmd);
        if (gRes.status != 0) {
            string err = "Failed to clone Git library from " ~ gitUrl;
            if (jsonMode) {
                JSONValue obj = JSONValue(cast(JSONValue[string]) null);
                obj["ok"] = JSONValue(false);
                obj["command"] = JSONValue("lib add");
                obj["error"] = JSONValue(err);
                writeln(obj.toPrettyString());
            } else {
                writefln("[ERROR] %s\n%s", err, gRes.output);
            }
            return 1;
        }

        proj.gitLibs[libName] = GitLibSpec(gitUrl, explicitTag);
        saveProjectConfig(".", proj);

        string[] hdrs;
        foreach (scanSub; [cloneDir, buildPath(cloneDir, "src")]) {
            if (exists(scanSub) && isDir(scanSub)) {
                foreach (entry; dirEntries(scanSub, SpanMode.shallow)) {
                    if (entry.isFile && (entry.name.endsWith(".h") || entry.name.endsWith(".hpp"))) {
                        hdrs ~= entry.name;
                    }
                }
            }
        }
        auto gen = generateLibraryBridgeFiles(".", libName, explicitTag, hdrs);

        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(true);
            obj["command"] = JSONValue("lib add");
            obj["name"] = JSONValue(libName);
            obj["slug"] = JSONValue(gen.slug);
            obj["type"] = JSONValue("git");
            obj["url"] = JSONValue(gitUrl);
            obj["tag"] = JSONValue(explicitTag);
            obj["d_module"] = JSONValue(gen.dModulePath);
            obj["cpp_bridge"] = JSONValue(gen.cppBridgePath);
            obj["project"] = projectToJson(proj);
            writeln(obj.toPrettyString());
        } else {
            writefln("[OK] Added Git library '%s' (%s) to %s!", libName, gitUrl, formatConfigLabel(proj.configFormat));
            writefln("    Generated Dlang UFCS wrapper : %s (import lib_%s;)", gen.dModulePath, gen.slug);
        }
        return 0;
    }

    // 2. Add Local Path Dependency (`--path <dir>`)
    if (localPath.length > 0) {
        if (!exists(localPath) || !isDir(localPath)) {
            string err = "Local library path does not exist: " ~ localPath;
            if (jsonMode) {
                JSONValue obj = JSONValue(cast(JSONValue[string]) null);
                obj["ok"] = JSONValue(false);
                obj["command"] = JSONValue("lib add");
                obj["error"] = JSONValue(err);
                writeln(obj.toPrettyString());
            } else {
                writefln("[ERROR] %s", err);
            }
            return 1;
        }
        string libName = queryArg.strip;
        if (libName.length == 0) libName = cliFlagValue(fullArgs, "--name").strip;
        if (libName.length == 0) {
            libName = baseName(buildNormalizedPath(localPath));
            if (libName.length == 0) libName = "local_lib";
        }
        proj.pathLibs[libName] = localPath;
        saveProjectConfig(".", proj);

        string[] hdrs;
        foreach (scanSub; [localPath, buildPath(localPath, "src")]) {
            if (exists(scanSub) && isDir(scanSub)) {
                foreach (entry; dirEntries(scanSub, SpanMode.shallow)) {
                    if (entry.isFile && (entry.name.endsWith(".h") || entry.name.endsWith(".hpp"))) {
                        hdrs ~= entry.name;
                    }
                }
            }
        }
        auto gen = generateLibraryBridgeFiles(".", libName, "local", hdrs);

        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(true);
            obj["command"] = JSONValue("lib add");
            obj["name"] = JSONValue(libName);
            obj["slug"] = JSONValue(gen.slug);
            obj["type"] = JSONValue("path");
            obj["path"] = JSONValue(localPath);
            obj["d_module"] = JSONValue(gen.dModulePath);
            obj["cpp_bridge"] = JSONValue(gen.cppBridgePath);
            obj["project"] = projectToJson(proj);
            writeln(obj.toPrettyString());
        } else {
            writefln("[OK] Added local library '%s' (%s) to %s!", libName, localPath, formatConfigLabel(proj.configFormat));
            writefln("    Generated Dlang UFCS wrapper : %s (import lib_%s;)", gen.dModulePath, gen.slug);
        }
        return 0;
    }

    // 3. Official Registry or Curated Top-16 Library (`duino lib add <name[@version]>`)
    string query = queryArg.strip;
    if (query.canFind("@") && explicitVer.length == 0) {
        auto atIdx = query.indexOf('@');
        explicitVer = query[atIdx + 1 .. $].strip;
        query = query[0 .. atIdx].strip;
    }

    bool interactive = !jsonMode && (isatty(STDIN_FILENO) != 0) && query.length == 0;
    if (query.length == 0) {
        if (!interactive) {
            string err = "Please specify a library name to add (e.g. 'duino lib add ssd1306').";
            if (jsonMode) {
                JSONValue obj = JSONValue(cast(JSONValue[string]) null);
                obj["ok"] = JSONValue(false);
                obj["command"] = JSONValue("lib add");
                obj["error"] = JSONValue(err);
                writeln(obj.toPrettyString());
            } else {
                writeln(err);
            }
            return 1;
        }
        writef("\nSearch library for project '%s' (%s): ", proj.name, proj.boardName);
        stdout.flush();
        query = readln().strip;
        if (query.length == 0) return 0;
    }

    auto cli = findArduinoCli();
    struct LibItem {
        string name;
        string cleanName;
        string latestVersion;
        string sentence;
        string category;
        bool curated;
        bool headerOnlyBuiltin;
    }
    LibItem[] items;
    bool[string] seenNames;

    // Check exact or alias match in Curated Top-16 first
    CuratedLibrary exactCur;
    bool hasExactCur = findCuratedLibrary(query, exactCur);
    if (hasExactCur) {
        seenNames[exactCur.arduinoName.toLower] = true;
        items ~= LibItem(
            exactCur.arduinoName,
            exactCur.cleanName,
            explicitVer.length > 0 ? explicitVer : exactCur.defaultVersion,
            exactCur.summary,
            exactCur.category,
            true,
            exactCur.headerOnlyBuiltin
        );
    }

    auto qLow = query.toLower;
    foreach (cur; allCuratedLibraries()) {
        if (cur.arduinoName.toLower in seenNames) continue;
        if (cur.slug.canFind(qLow) || cur.arduinoName.toLower.canFind(qLow) ||
            cur.cleanName.toLower.canFind(qLow) || cur.category.toLower.canFind(qLow) ||
            cur.summary.toLower.canFind(qLow)) {
            seenNames[cur.arduinoName.toLower] = true;
            items ~= LibItem(
                cur.arduinoName,
                cur.cleanName,
                explicitVer.length > 0 ? explicitVer : cur.defaultVersion,
                cur.summary,
                cur.category,
                true,
                cur.headerOnlyBuiltin
            );
        }
    }

    auto res = execute([cli, "lib", "search", query, "--format", "json"]);
    if (res.status == 0) {
        try {
            auto root = parseJSON(res.output);
            if ("libraries" in root && root["libraries"].type == JSONType.array) {
                foreach (lib; root["libraries"].array) {
                    string name = ("name" in lib) ? lib["name"].str : "";
                    if (name.length == 0) continue;
                    string ver = "";
                    string desc = "";
                    string rawCat = "";
                    if ("latest" in lib && lib["latest"].type == JSONType.object) {
                        auto lat = lib["latest"];
                        if ("version" in lat) ver = lat["version"].str;
                        if ("sentence" in lat) desc = lat["sentence"].str;
                        if ("category" in lat) rawCat = lat["category"].str;
                    }
                    if (ver.length == 0) continue;
                    if (name.toLower in seenNames) {
                        if (explicitVer.length == 0) {
                            foreach (ref it; items) {
                                if (it.name.toLower == name.toLower) it.latestVersion = ver;
                            }
                        }
                        continue;
                    }
                    seenNames[name.toLower] = true;
                    string useVer = explicitVer.length > 0 ? explicitVer : ver;
                    string cat = classifyLibraryCategory(name, desc, rawCat);
                    if (name.toLower == qLow) {
                        // Exact registry name match goes to front if no exact curated slug matched
                        items = [LibItem(name, name, useVer, desc, cat, false, false)] ~ items;
                    } else {
                        items ~= LibItem(name, name, useVer, desc, cat, false, false);
                    }
                }
            }
        } catch (Exception) {}
    } else if (items.length == 0) {
        string err = "Library search failed for '" ~ query ~ "'.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("lib add");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln("[ERROR] Library search failed.");
        }
        return 1;
    }

    if (items.length == 0) {
        string err = "No libraries found matching \"" ~ query ~ "\".";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("lib add");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    LibItem chosen = items[0];
    // If the user ran `duino add` with no argument (interactive prompt), let them pick from the list
    if (interactive) {
        size_t limit = min(items.length, 12);
        writefln("\nLibraries found (%d shown of %d):", limit, items.length);
        foreach (i; 0 .. limit) {
            string curTag = items[i].curated ? " [Curated UFCS]" : "";
            string label = (items[i].cleanName.length > 0 && items[i].cleanName != items[i].name)
                ? (items[i].cleanName ~ " (" ~ items[i].name ~ ")")
                : items[i].name;
            writefln("  [%d] [%s]%s %s @ %s — %s",
                i + 1, items[i].category, curTag, label, items[i].latestVersion, items[i].sentence);
        }

        writef("\nSelect library to add to %s [1-%d] (or Enter to cancel): ", formatConfigLabel(proj.configFormat), limit);
        stdout.flush();
        auto pickStr = readln().strip;
        if (pickStr.length == 0) return 0;

        size_t pick = 0;
        try { pick = pickStr.to!size_t; } catch (Exception) {}
        if (pick < 1 || pick > limit) return 0;
        chosen = items[pick - 1];
    }

    if (!chosen.headerOnlyBuiltin) {
        string spec = chosen.latestVersion.length > 0 ? (chosen.name ~ "@" ~ chosen.latestVersion) : chosen.name;
        if (!jsonMode) {
            writefln("[*] Installing %s via arduino-cli...", spec);
            stdout.flush();
        }
        auto instRes = execute([cli, "lib", "install", spec]);
        if (instRes.status != 0) {
            string err = "arduino-cli lib install failed for " ~ spec;
            if (jsonMode) {
                JSONValue obj = JSONValue(cast(JSONValue[string]) null);
                obj["ok"] = JSONValue(false);
                obj["command"] = JSONValue("lib add");
                obj["error"] = JSONValue(err);
                writeln(obj.toPrettyString());
            } else {
                writefln("[ERROR] %s", err);
            }
            return 1;
        }
    }

    proj.libs[chosen.name] = chosen.latestVersion;
    saveProjectConfig(".", proj);

    string[string] installDirs;
    queryInstalledArduinoLibs(installDirs);
    string[] headerPaths = discoverInstalledLibHeaders(chosen.name, installDirs);

    auto gen = generateLibraryBridgeFiles(".", chosen.name, chosen.latestVersion, headerPaths);

    if (loadExample) {
        CuratedLibrary exCur;
        if (findCuratedLibrary(chosen.name, exCur)) {
            writeFile(proj.sourceFile, renderExampleCode(exCur.tutorialExample, tldrMode));
        }
    }

    if (jsonMode) {
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(true);
        obj["command"] = JSONValue("lib add");
        obj["name"] = JSONValue(chosen.name);
        obj["clean_name"] = JSONValue(chosen.cleanName);
        obj["slug"] = JSONValue(gen.slug);
        obj["version"] = JSONValue(chosen.latestVersion);
        obj["category"] = JSONValue(gen.category);
        obj["curated"] = JSONValue(gen.curated);
        obj["type"] = JSONValue("registry");
        obj["d_module"] = JSONValue(gen.dModulePath);
        obj["cpp_bridge"] = JSONValue(gen.cppBridgePath);
        obj["project"] = projectToJson(proj);
        writeln(obj.toPrettyString());
        return 0;
    }

    writefln("[OK] Added `lib \"%s\" \"%s\"` to %s!", chosen.name, chosen.latestVersion, formatConfigLabel(proj.configFormat));
    if (headerPaths.length > 0) {
        writefln("    Detected header(s)           : %s", baseName(headerPaths[0]));
    }
    writefln("    Generated Dlang UFCS wrapper : %s", gen.dModulePath);
    writefln("    Generated C/C++ bridge shim  : %s", gen.cppBridgePath);
    writefln("    Quick Start                  : import lib_%s;  (run 'duino lib info %s' for full tutorial)", gen.slug, gen.slug);
    if (loadExample) {
        writefln("    Loaded example into sketch   : %s (%s)", proj.sourceFile, tldrMode ? "TL;DR mode" : "Tutorial mode");
    }
    return 0;
}

int runLibCommand(string[] args, ParsedCliArgs parsed) {
    string sub = parsed.positional.length > 0 ? parsed.positional[0].toLower : "list";
    string argTarget = parsed.positional.length > 1 ? parsed.positional[1 .. $].join(" ") : "";
    bool jsonMode = parsed.jsonMode;

    if (sub == "search") {
        string q = cliFlagValue(args, "--search");
        if (q.length == 0) q = argTarget;
        string cat = cliFlagValue(args, "--category");
        return runLibSearchCommand(q, cat, jsonMode);
    } else if (sub == "add" || sub == "install") {
        return runAddLibraryCommand(argTarget, args, jsonMode, parsed.exampleMode, parsed.tldrMode);
    } else if (sub == "remove" || sub == "rm" || sub == "uninstall") {
        return runLibRemoveCommand(argTarget, jsonMode);
    } else if (sub == "list" || sub == "ls") {
        return runLibListCommand(jsonMode);
    } else if (sub == "info" || sub == "show") {
        return runLibInfoCommand(argTarget, parsed.tldrMode, jsonMode);
    } else if (sub == "update" || sub == "upgrade") {
        return runLibUpdateCommand(argTarget, jsonMode);
    } else {
        string err = "Unknown 'duino lib' subcommand: " ~ sub ~ " (expected: search, add, remove, list, info, update)";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("lib");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }
}

int runDocsCommand(string[] args, ParsedCliArgs parsed) {
    string outDir = cliFlagValue(args, "--output");
    string themeMode = cliFlagValue(args, "--theme");
    string anchor = parsed.positional.length > 0 ? parsed.positional[0] : "";
    return runDocsCliCommand(parsed.noOpenMode, outDir, themeMode, parsed.jsonMode, anchor);
}

private string findProjectElfPath(string dir = ".") {
    foreach (cand; [
        buildPath(dir, ".build", "out", "sketch.ino.elf"),
        buildPath(dir, ".build", "sketch", "sketch.ino.elf"),
        buildPath(dir, ".build", "sketch.ino.elf")
    ]) {
        if (exists(cand) && isFile(cand)) return cand;
    }
    string buildRoot = buildPath(dir, ".build");
    if (exists(buildRoot) && isDir(buildRoot)) {
        try {
            foreach (entry; dirEntries(buildRoot, SpanMode.depth)) {
                if (entry.isFile && entry.name.endsWith(".elf")) {
                    return entry.name;
                }
            }
        } catch (Exception) {}
    }
    return "";
}

private string findAddr2LineForFqbn(string fqbn) {
    import core.sys.posix.unistd : access, X_OK;
    auto low = fqbn.toLower;
    string[] wantedNames;
    if (low.canFind("esp32s3")) {
        wantedNames = ["xtensa-esp32s3-elf-addr2line", "llvm-symbolizer", "addr2line"];
    } else if (low.canFind("esp32s2")) {
        wantedNames = ["xtensa-esp32s2-elf-addr2line", "llvm-symbolizer", "addr2line"];
    } else if (low.canFind("esp32c") || low.canFind("esp32h") || low.canFind("esp32p")) {
        wantedNames = ["riscv32-esp-elf-addr2line", "llvm-symbolizer", "addr2line"];
    } else if (low.canFind("esp32")) {
        wantedNames = ["xtensa-esp32-elf-addr2line", "llvm-symbolizer", "addr2line"];
    } else {
        wantedNames = ["llvm-symbolizer", "addr2line"];
    }

    // 1. Search Arduino core packages (~/.arduino15/packages) for exact target addr2line
    string homeDir = environment.get("HOME", "").strip;
    if (homeDir.length > 0) {
        string pkgRoot = buildPath(homeDir, ".arduino15", "packages");
        if (exists(pkgRoot) && isDir(pkgRoot)) {
            foreach (wanted; wantedNames) {
                if (wanted == "llvm-symbolizer" || wanted == "addr2line") continue;
                try {
                    foreach (entry; dirEntries(pkgRoot, SpanMode.depth)) {
                        if (entry.isFile && baseName(entry.name) == wanted &&
                            access(entry.name.toStringz, X_OK) == 0) {
                            return entry.name;
                        }
                    }
                } catch (Exception) {}
            }
        }
    }

    // 2. Fallback to PATH
    string pathEnv = environment.get("PATH", "");
    foreach (wanted; wantedNames) {
        foreach (dir; pathEnv.split(':')) {
            if (dir.length == 0) continue;
            string cand = buildPath(dir, wanted);
            if (exists(cand) && !isDir(cand) && access(cand.toStringz, X_OK) == 0) {
                return cand;
            }
        }
    }
    return "";
}

string[] extractCrashAddressesFromLine(string line) {
    string[] addrs;
    auto trimmed = line.strip;
    if (trimmed.length == 0) return addrs;

    // Xtensa ESP32/ESP32-S3: `Backtrace: 0x400d1234:0x3ffb5678 0x400d15a0:0x3ffb5690`
    auto btIdx = trimmed.indexOf("Backtrace:");
    if (btIdx >= 0) {
        string rest = trimmed[btIdx + "Backtrace:".length .. $];
        auto rePair = regex(`(0x[0-9A-Fa-f]{6,8}):0x[0-9A-Fa-f]{6,8}`);
        foreach (m; matchAll(rest, rePair)) {
            addrs ~= m[1];
        }
        if (addrs.length == 0) {
            auto reHex = regex(`0x[0-9A-Fa-f]{6,8}`);
            foreach (m; matchAll(rest, reHex)) {
                addrs ~= m[0];
            }
        }
        return addrs;
    }

    // RISC-V ESP32-C3 / C6 / H2 panic register dump: `MEPC    : 0x42001234  RA      : 0x42005678`
    if (trimmed.canFind("MEPC") || trimmed.startsWith("PC      :")) {
        auto reReg = regex(`\b(?:MEPC|RA|PC)\s*:\s*(0x[0-9A-Fa-f]{6,8})`);
        foreach (m; matchAll(trimmed, reReg)) {
            addrs ~= m[1];
        }
    }
    return addrs;
}

string[] decodeEsp32CrashLine(string line, string fqbn, string elfPath = "", string toolPath = "") {
    string[] addrs = extractCrashAddressesFromLine(line);
    if (addrs.length == 0) return null;

    string elf = elfPath.length > 0 ? elfPath : findProjectElfPath(".");
    if (elf.length == 0 || !exists(elf)) return null;

    string tool = toolPath.length > 0 ? toolPath : findAddr2LineForFqbn(fqbn);
    if (tool.length == 0) return null;

    string[] decoded;
    try {
        string[] cmd;
        if (baseName(tool).canFind("llvm-symbolizer")) {
            cmd = [tool, "--demangle", "--inlining=false", "--output-style=GNU", "-f", "-e", elf] ~ addrs;
        } else {
            cmd = [tool, "-pfiaC", "-e", elf] ~ addrs;
        }
        auto res = execute(cmd);
        if (res.status != 0) return null;

        string[] rawLines;
        foreach (l; res.output.lineSplitter) {
            auto s = l.strip;
            if (s.length > 0) rawLines ~= s;
        }

        if (baseName(tool).canFind("llvm-symbolizer")) {
            // GNU output style pairs: function line, then file:line
            for (size_t i = 0; i + 1 < rawLines.length; i += 2) {
                string fn = rawLines[i];
                string loc = rawLines[i + 1];
                if (fn == "??" && (loc == "??:0" || loc == "??:?")) continue;
                string addrTag = (i / 2 < addrs.length) ? (addrs[i / 2] ~ ": ") : "";
                decoded ~= "  ↳ Crash at: " ~ addrTag ~ fn ~ " (" ~ loc ~ ")";
            }
        } else {
            foreach (s; rawLines) {
                if (s.canFind("?? ??:0")) continue;
                decoded ~= "  ↳ Crash at: " ~ s;
            }
        }
    } catch (Exception) {}

    return decoded;
}

private string formatMonitorTimestamp() {
    auto dt = Clock.currTime();
    return format("[%02d:%02d:%02d.%03d] ",
        dt.hour, dt.minute, dt.second, cast(int)dt.fracSecs.total!"msecs");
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

int runSerialMonitorCommand(bool timestampMode = false, string logFilePath = "", uint overrideBaud = 0) {
    import core.stdc.errno : EAGAIN, EINTR, errno, EWOULDBLOCK;
    import core.sys.linux.termios : B57600, B115200, B230400, B460800, B921600;
    import core.sys.posix.fcntl : O_NOCTTY, O_NONBLOCK, O_RDWR, open;
    import core.sys.posix.poll : poll, pollfd, POLLERR, POLLHUP, POLLIN, POLLNVAL;
    import core.sys.posix.termios : B9600, B19200, B38400,
        CLOCAL, CREAD, CS8, PARENB, CSTOPB, speed_t, TCIOFLUSH, TCSANOW, termios;
    version (CRuntime_Bionic) {} else {
        import core.sys.posix.termios : cfsetispeed, cfsetospeed, tcflush, tcgetattr, tcsetattr;
    }
    import core.sys.posix.unistd : close, isatty, posixRead = read, STDIN_FILENO, posixWrite = write;

    auto proj = loadProject(".");
    if (!proj.loaded) {
        writeln("No active Duino project found in this folder. Please run 'duino init'.");
        return 1;
    }
    if (overrideBaud > 0) {
        proj.baud = overrideBaud;
    }

    File logFile;
    bool hasLogFile = false;
    if (logFilePath.strip.length > 0) {
        try {
            string pDir = dirName(logFilePath.strip);
            if (pDir.length > 0 && pDir != ".") mkdirRecurse(pDir);
            logFile = File(logFilePath.strip, "a");
            hasLogFile = true;
        } catch (Exception e) {
            writefln("[ERROR] Could not open monitor log file '%s': %s", logFilePath, e.msg);
            return 1;
        }
    }
    scope(exit) { if (hasLogFile) logFile.close(); }

    void emitMonitorText(string text) {
        write(text);
        stdout.flush();
        if (hasLogFile) {
            logFile.write(text);
            logFile.flush();
        }
    }

    speed_t baudToTermios(uint b) {
        switch (b) {
            case 9600: return B9600;
            case 19200: return B19200;
            case 38400: return B38400;
            case 57600: return B57600;
            case 230400: return B230400;
            case 460800: return B460800;
            case 921600: return B921600;
            default: return B115200;
        }
    }

    string findTargetPort() {
        auto targetId = proj.hardwareId.strip.toLower;
        auto ports = listSerialPortsOnly();
        if (targetId != "any" && targetId.length > 0) {
            foreach (p; ports) {
                DetectedBoard b;
                b.port = p;
                readUdevProperties(b);
                if (boardMatchesHardwareId(b, proj.hardwareId)) {
                    return p;
                }
            }
            // Locked project: never silently attach to an unrelated board
            return "";
        }
        if (proj.port != "auto" && proj.port.length > 0 && exists(proj.port)) {
            return proj.port;
        }
        if (ports.length > 0) return ports[0];
        return "";
    }

    TermuxUsbBridge monitorBridge;
    scope(exit) {
        if (monitorBridge.active) monitorBridge.stop();
    }

    int openAndConfigurePort(string p) {
        if (monitorBridge.active) {
            monitorBridge.stop();
        }
        if (p.length == 0) return -1;
        string actualPort = p;
        if (isTermuxUsbPort(p)) {
            monitorBridge = startTermuxUsbBridge(p, "pty", proj.baud, false, true);
            if (!monitorBridge.active) return -1;
            actualPort = monitorBridge.endpoint;
        }
        int f = open(actualPort.toStringz, O_RDWR | O_NOCTTY | O_NONBLOCK);
        if (f < 0) {
            if (monitorBridge.active) monitorBridge.stop();
            return -1;
        }
        termios tty;
        if (tcgetattr(f, &tty) == 0) {
            auto spd = baudToTermios(proj.baud);
            cfsetispeed(&tty, spd);
            cfsetospeed(&tty, spd);
            tty.c_cflag = (tty.c_cflag & ~(PARENB | CSTOPB)) | CS8 | CLOCAL | CREAD;
            tty.c_lflag = 0;
            tty.c_iflag = 0;
            tty.c_oflag = 0;
            tcsetattr(f, TCSANOW, &tty);
        }
        return f;
    }

    string port = findTargetPort();
    int fd = openAndConfigurePort(port);
    scope(exit) { if (fd >= 0) close(fd); }

    writeln("\n+------------------------------------------------------------+");
    writefln("  DUINO SERIAL MONITOR — %s @ %d baud (Auto-Reconnect ON)",
        port.length > 0 ? port : "waiting for board...", proj.baud);
    if (timestampMode) writeln("  Timestamps: ON");
    if (hasLogFile) writefln("  Logging to: %s", logFilePath);
    writeln("  Type ':q' or 'exit' + Enter (or Ctrl+C) to exit.");
    writeln("+------------------------------------------------------------+");
    if (fd < 0) {
        writefln("[*] Waiting for board (%s) to appear on USB...", proj.boardName);
    }
    stdout.flush();

    bool announcedDisconnect = (fd < 0);
    bool atLineStart = true;
    string currentLineBuf;
    char[512] buf;

    bool stdinIsTty = (isatty(STDIN_FILENO) != 0);

    void processSerialChunk(const(char)[] chunk) {
        string outBuf;
        foreach (char ch; chunk) {
            if (timestampMode && atLineStart && ch != '\r' && ch != '\n') {
                outBuf ~= formatMonitorTimestamp();
                atLineStart = false;
            }
            outBuf ~= ch;
            if (ch == '\n') {
                atLineStart = true;
                auto decoded = decodeEsp32CrashLine(currentLineBuf, proj.fqbn);
                if (decoded.length > 0) {
                    outBuf ~= "[DUINO CRASH DECODER] Decoded ESP32 Backtrace:\n";
                    foreach (dLine; decoded) {
                        outBuf ~= dLine ~ "\n";
                    }
                }
                currentLineBuf = "";
            } else if (ch != '\r') {
                currentLineBuf ~= ch;
                if (currentLineBuf.length > 4096) currentLineBuf = currentLineBuf[$ - 1024 .. $];
            }
        }
        if (outBuf.length > 0) {
            emitMonitorText(outBuf);
        }
    }

    while (true) {
        if (fd < 0) {
            pollfd stdinPfd;
            stdinPfd.fd = STDIN_FILENO;
            stdinPfd.events = POLLIN;
            int pr = poll(&stdinPfd, 1, 500);
            if (pr < 0) {
                if (errno == EINTR) continue;
                break;
            }
            if (pr > 0 && (stdinPfd.revents & POLLIN)) {
                auto n = posixRead(STDIN_FILENO, buf.ptr, buf.length);
                if (n <= 0) break;
                auto input = buf[0 .. n].strip;
                if (stdinIsTty && (input == "q" || input == "exit" || input.length == 0)) {
                    writeln("\n[*] Serial monitor closed.");
                    break;
                }
            }
            string newPort = findTargetPort();
            if (newPort.length > 0) {
                fd = openAndConfigurePort(newPort);
                if (fd >= 0) {
                    port = newPort;
                    announcedDisconnect = false;
                    atLineStart = true;
                    currentLineBuf = "";
                    writefln("\n[*] Reconnected to %s!", port);
                    stdout.flush();
                }
            }
            continue;
        }

        pollfd[2] pfds;
        pfds[0].fd = fd;
        pfds[0].events = POLLIN;
        pfds[1].fd = STDIN_FILENO;
        pfds[1].events = POLLIN;

        int r = poll(pfds.ptr, 2, 200);
        if (r < 0) {
            if (errno == EINTR) continue;
            break;
        }

        if (pfds[0].revents & (POLLHUP | POLLERR | POLLNVAL)) {
            close(fd);
            fd = -1;
            if (monitorBridge.active) monitorBridge.stop();
            if (!announcedDisconnect) {
                writeln("\n[*] Board reset / USB disconnected — waiting to auto-reconnect...");
                stdout.flush();
                announcedDisconnect = true;
            }
            continue;
        }

        if (pfds[0].revents & POLLIN) {
            auto n = posixRead(fd, buf.ptr, buf.length);
            if (n > 0) {
                processSerialChunk(buf[0 .. n]);
            } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) {
                continue;
            } else {
                close(fd);
                fd = -1;
                if (monitorBridge.active) monitorBridge.stop();
                if (!announcedDisconnect) {
                    writeln("\n[*] Board reset / USB disconnected — waiting to auto-reconnect...");
                    stdout.flush();
                    announcedDisconnect = true;
                }
                continue;
            }
        }

        if (pfds[1].revents & POLLIN) {
            auto n = posixRead(STDIN_FILENO, buf.ptr, buf.length);
            if (n <= 0) break;
            auto input = buf[0 .. n].strip;
            if (stdinIsTty && (input == ":q" || input == "exit" || (n == 1 && buf[0] == 0x1d))) {
                writeln("\n[*] Serial monitor closed.");
                break;
            }
            posixWrite(fd, buf.ptr, n);
        }
    }
    return 0;
}

int runCleanCommand(bool jsonMode) {
    auto proj = loadProject(".");
    if (!proj.loaded) {
        string err = "No active Duino project found in this folder. Please run 'duino init'.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("clean");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    string buildDir = buildPath(".", ".build");
    bool removed = false;
    if (exists(buildDir)) {
        try {
            rmdirRecurse(buildDir);
            removed = true;
        } catch (Exception e) {
            string err = "Failed to remove .build directory: " ~ e.msg;
            if (jsonMode) {
                JSONValue obj = JSONValue(cast(JSONValue[string]) null);
                obj["ok"] = JSONValue(false);
                obj["command"] = JSONValue("clean");
                obj["error"] = JSONValue(err);
                writeln(obj.toPrettyString());
            } else {
                writefln("[ERROR] %s", err);
            }
            return 1;
        }
    }

    if (jsonMode) {
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(true);
        obj["command"] = JSONValue("clean");
        obj["project"] = JSONValue(proj.name);
        obj["cleaned"] = JSONValue(removed);
        obj["path"] = JSONValue(absolutePath(buildDir));
        writeln(obj.toPrettyString());
    } else if (removed) {
        writefln("[OK] Cleaned build artifacts for '%s' (%s).", proj.name, absolutePath(buildDir));
    } else {
        writefln("[OK] Project '%s' is already clean (no .build/ artifacts found).", proj.name);
    }
    return 0;
}

int runInfoCommand(bool jsonMode, bool quickMode) {
    auto proj = loadProject(".");
    if (!proj.loaded) {
        string err = "No active Duino project found in this folder. Please run 'duino init'.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("info");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    auto boards = detectBoards(!quickMode, false);
    bool connected = false;
    DetectedBoard matchedBoard;
    foreach (b; boards) {
        if (!isProjectLocked(proj) || boardMatchesHardwareId(b, proj.hardwareId)) {
            connected = true;
            matchedBoard = b;
            break;
        }
    }

    ResourceMetrics lastRes;
    bool hasLastRes = loadLastBuildMetrics(".", proj.fqbn, lastRes);
    string elfPath = findProjectElfPath(".");

    // Collect D source files
    string[] srcFiles;
    string srcDir = dirName(proj.sourceFile);
    if (srcDir.length > 0 && exists(srcDir) && isDir(srcDir)) {
        try {
            foreach (entry; dirEntries(srcDir, SpanMode.depth)) {
                if (entry.isFile && (entry.name.endsWith(".d") || entry.name.endsWith(".cpp") || entry.name.endsWith(".c"))) {
                    srcFiles ~= entry.name;
                }
            }
        } catch (Exception) {}
    }

    if (jsonMode) {
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(true);
        obj["command"] = JSONValue("info");
        obj["working_dir"] = JSONValue(getcwd());
        obj["project"] = projectToJson(proj);
        obj["locked"] = JSONValue(isProjectLocked(proj));
        obj["connected"] = JSONValue(connected);
        obj["port"] = JSONValue(connected ? matchedBoard.port : "");
        obj["elf_path"] = JSONValue(elfPath);
        obj["has_build_metrics"] = JSONValue(hasLastRes);
        obj["resources"] = resourcesToJson(lastRes);
        JSONValue[] sArr;
        foreach (sf; srcFiles) sArr ~= JSONValue(sf);
        obj["source_files"] = JSONValue(sArr);
        obj["library_count"] = JSONValue(cast(long)(proj.libs.length + proj.gitLibs.length + proj.pathLibs.length));
        writeln(obj.toPrettyString());
        return 0;
    }

    writeln("\n+============================================================+");
    writeln("|                   DUINO PROJECT INFO                       |");
    writeln("+============================================================+");
    writefln("  Project        : %s (%s)", proj.name, formatConfigLabel(proj.configFormat));
    writefln("  Directory      : %s", getcwd());
    writefln("  Entry Source   : %s (%d source file(s))", proj.sourceFile, srcFiles.length);
    writefln("  Target Board   : %s [%s]", proj.boardName, proj.fqbn);
    writefln("  Hardware Lock  : %s (%s)", proj.hardwareId, isProjectLocked(proj) ? "LOCKED" : "UNLOCKED");
    writefln("  Board Status   : %s", connected ? ("CONNECTED on " ~ matchedBoard.port) : "DISCONNECTED");
    writefln("  Serial Baud    : %d", proj.baud);
    writefln("  Libraries      : %d registry, %d git, %d local path",
        proj.libs.length, proj.gitLibs.length, proj.pathLibs.length);
    if (elfPath.length > 0) {
        writefln("  Debug ELF      : %s (Crash Decoder Ready)", elfPath);
    }
    if (hasLastRes) {
        writeln("+------------------------------------------------------------+");
        if (lastRes.hasFlash) {
            writefln("  Last Flash     : %s %3d%% (%s / %s bytes)",
                formatMemoryBar(lastRes.flashPercent, 16), lastRes.flashPercent,
                formatBytes(lastRes.flashBytes), formatBytes(lastRes.flashMax));
        }
        if (lastRes.hasRam) {
            writefln("  Last RAM       : %s %3d%% (%s / %s bytes)",
                formatMemoryBar(lastRes.ramPercent, 16), lastRes.ramPercent,
                formatBytes(lastRes.ramBytes), formatBytes(lastRes.ramMax));
        }
    }
    writeln("+============================================================+");
    return 0;
}

private string findExecutableInPath(string name) {
    import core.sys.posix.unistd : access, X_OK;
    string pathEnv = environment.get("PATH", "");
    foreach (dir; pathEnv.split(':')) {
        if (dir.length == 0) continue;
        string cand = buildPath(dir, name);
        if (exists(cand) && !isDir(cand) && access(cand.toStringz, X_OK) == 0) {
            return cand;
        }
    }
    string homeDir = environment.get("HOME", "").strip;
    if (homeDir.length > 0) {
        string localCand = buildPath(homeDir, ".local", "bin", name);
        if (exists(localCand) && !isDir(localCand) && access(localCand.toStringz, X_OK) == 0) {
            return localCand;
        }
    }
    return "";
}

private bool systemGroupExists(string groupName) {
    import std.file : readText;
    if (!exists("/etc/group")) return false;
    try {
        foreach (line; readText("/etc/group").lineSplitter) {
            if (line.startsWith(groupName ~ ":")) return true;
        }
    } catch (Exception) {}
    return false;
}

private bool isTermuxEnv() {
    version (CRuntime_Bionic) {
        return true;
    } else {
        return environment.get("TERMUX_VERSION", "").length > 0 ||
               exists("/data/data/com.termux/files/usr");
    }
}

private string detectLinuxPkgManager() {
    if (isTermuxEnv()) return "termux";
    if (findExecutableInPath("pacman").length > 0) return "pacman";
    if (findExecutableInPath("apt-get").length > 0) return "apt";
    if (findExecutableInPath("dnf").length > 0) return "dnf";
    return "other";
}

private string preferredSerialGroup(string pkgMgr) {
    bool hasUucp = systemGroupExists("uucp");
    bool hasDialout = systemGroupExists("dialout");
    if (pkgMgr == "pacman" && hasUucp) return "uucp";
    if (hasDialout) return "dialout";
    if (hasUucp) return "uucp";
    return "dialout";
}

private string distroInstallHint(string pkgMgr, string archPkg, string debPkg, string fedPkg, string termuxPkg = "") {
    if (pkgMgr == "termux") return "pkg install " ~ (termuxPkg.length > 0 ? termuxPkg : archPkg);
    if (pkgMgr == "pacman") return "sudo pacman -S " ~ archPkg;
    if (pkgMgr == "apt")    return "sudo apt install " ~ debPkg;
    if (pkgMgr == "dnf")    return "sudo dnf install " ~ fedPkg;
    return "Install package: " ~ debPkg;
}

int runDoctorCommand(bool jsonMode) {
    import core.sys.posix.unistd : access, R_OK, W_OK;

    struct DoctorCheck {
        string id;
        string name;
        string status; // "ok", "warn", "fail"
        string detail;
        string fix;
    }
    DoctorCheck[] checks;

    bool inTermux = isTermuxEnv();
    string pkgMgr = detectLinuxPkgManager();
    string serialGrp = preferredSerialGroup(pkgMgr);
    string serialFixCmd = "sudo usermod -aG " ~ serialGrp ~ " $USER && newgrp " ~ serialGrp;

    // 1. USB serial permissions (Android Termux uses Termux:API termux-usb instead of Linux serial groups)
    if (inTermux) {
        string termuxUsb = findExecutableInPath("termux-usb");
        bool hasLibusb = exists("/data/data/com.termux/files/usr/lib/libusb-1.0.so");
        string bridgeScript = findTermuxUsbScript();
        if (termuxUsb.length > 0 && hasLibusb && bridgeScript.length > 0) {
            checks ~= DoctorCheck(
                "usb_groups", "Termux USB Host Bridge", "ok",
                "termux-usb + libusb + duino_termux_usb.py ready (" ~ termuxUsb ~ ").", ""
            );
        } else {
            string[] missing;
            if (termuxUsb.length == 0) missing ~= "termux-usb";
            if (!hasLibusb) missing ~= "libusb";
            if (bridgeScript.length == 0) missing ~= "duino_termux_usb.py";
            checks ~= DoctorCheck(
                "usb_groups", "Termux USB Host Bridge", "fail",
                "Missing Termux USB bridge component(s): " ~ missing.join(", "),
                "Install Termux:API app and run: pkg install -y termux-api libusb && bash install.sh"
            );
        }

        string prootDistro = findExecutableInPath("proot-distro");
        bool hasDebianRootfs =
            exists("/data/data/com.termux/files/usr/var/lib/proot-distro/containers/debian") ||
            exists("/data/data/com.termux/files/usr/var/lib/proot-distro/installed-rootfs/debian");
        string homeDirDoc = environment.get("HOME", "").strip;
        bool hasCrossBin = homeDirDoc.length > 0 &&
            exists(buildPath(homeDirDoc, ".local", "share", "duino", "cross-bin", "ldc2")) &&
            exists(buildPath(homeDirDoc, ".local", "share", "duino", "cross-bin", "opt")) &&
            exists(buildPath(homeDirDoc, ".local", "share", "duino", "cross-bin", "llc"));
        if (prootDistro.length > 0 && hasDebianRootfs && hasCrossBin) {
            checks ~= DoctorCheck(
                "termux_proot", "Termux Toolchain Runtime (proot)", "ok",
                "proot-distro Debian rootfs + cross-bin (ldc2/opt/llc) ready for arduino-cli & MCU toolchains.", ""
            );
        } else {
            checks ~= DoctorCheck(
                "termux_proot", "Termux Toolchain Runtime (proot)", "fail",
                "proot-distro Debian rootfs + cross-bin (ldc2/opt/llc) are required for AVR/RISC-V/ESP32 builds on Android.",
                "Run: bash install.sh (installs proot-distro Debian + ldc/llvm cross-bin wrappers)"
            );
        }
    } else {
        string userGroupsStr;
        auto grpRes = execute(["id", "-Gn"]);
        if (grpRes.status == 0) userGroupsStr = grpRes.output.strip;
        string[] userGroups = userGroupsStr.split();
        bool hasSerialGroup = userGroups.canFind(serialGrp) || userGroups.canFind("uucp") || userGroups.canFind("dialout") || userGroups.canFind("plugdev");
        if (hasSerialGroup) {
            checks ~= DoctorCheck(
                "usb_groups", "Linux USB Serial Groups", "ok",
                "User belongs to serial group(s): " ~ userGroupsStr, ""
            );
        } else {
            checks ~= DoctorCheck(
                "usb_groups", "Linux USB Serial Groups", "fail",
                "Current user is not in '" ~ serialGrp ~ "' USB serial group.",
                serialFixCmd
            );
        }
    }

    // 2. Connected serial port read/write accessibility
    auto ports = listSerialPortsOnly();
    if (ports.length == 0) {
        checks ~= DoctorCheck(
            "usb_ports", "Connected USB Serial Ports", "ok",
            inTermux
                ? "No USB OTG boards detected via termux-usb (plug in a board via OTG to verify)."
                : "No /dev/ttyACM* or /dev/ttyUSB* boards currently plugged in (plug in a board to verify port RW).",
            ""
        );
    } else {
        string[] deniedPorts;
        string[] termuxPorts;
        foreach (p; ports) {
            if (isTermuxUsbPort(p)) {
                termuxPorts ~= p;
            } else if (access(p.toStringz, R_OK | W_OK) != 0) {
                deniedPorts ~= p;
            }
        }
        if (deniedPorts.length == 0) {
            string detail = termuxPorts.length > 0
                ? format("Detected %d Termux OTG USB device(s): %s", termuxPorts.length, termuxPorts.join(", "))
                : format("Read/Write access OK on %d port(s): %s", ports.length, ports.join(", "));
            checks ~= DoctorCheck(
                "usb_ports", "Connected USB Serial Ports", "ok",
                detail, ""
            );
        } else {
            checks ~= DoctorCheck(
                "usb_ports", "Connected USB Serial Ports", "fail",
                "Permission denied on: " ~ deniedPorts.join(", "),
                inTermux
                    ? "On unrooted Android, use termux-usb instead of direct /dev/tty* access."
                    : ("sudo usermod -aG " ~ serialGrp ~ " $USER (then log out and back in)")
            );
        }
    }

    // 3. ModemManager & brltty (Ubuntu/Debian CH340 hijacker) interference check
    if (findExecutableInPath("systemctl").length > 0) {
        auto mmRes = execute(["systemctl", "is-active", "ModemManager.service"]);
        string mmState = mmRes.output.strip.toLower;
        auto brlRes = execute(["systemctl", "is-active", "brltty-udev.service"]);
        auto brlRes2 = execute(["systemctl", "is-active", "brltty.service"]);
        bool brlActive = (brlRes.status == 0 && brlRes.output.strip.toLower == "active") ||
                         (brlRes2.status == 0 && brlRes2.output.strip.toLower == "active");
        if (mmRes.status == 0 && mmState == "active") {
            checks ~= DoctorCheck(
                "modemmanager", "ModemManager Interference", "warn",
                "ModemManager.service is active and may send AT probes to newly plugged-in /dev/ttyACM* boards.",
                "sudo systemctl disable --now ModemManager.service"
            );
        } else {
            checks ~= DoctorCheck(
                "modemmanager", "ModemManager Interference", "ok",
                "ModemManager.service is inactive/not installed (no serial port hijacking).", ""
            );
        }
        if (brlActive) {
            checks ~= DoctorCheck(
                "brltty", "brltty USB-Serial Hijack", "warn",
                "brltty is active (common Ubuntu/Debian issue that disconnects CH340/CP210x boards on /dev/ttyUSB*).",
                pkgMgr == "apt" ? "sudo apt remove brltty" : "sudo systemctl disable --now brltty-udev.service brltty.service"
            );
        }
    } else {
        checks ~= DoctorCheck(
            "modemmanager", "ModemManager Interference", "ok",
            "systemd not present (no ModemManager/brltty serial hijacking).", ""
        );
    }

    // 4. Required toolchain binaries (`ldc2`, `opt`, `llc`, `python3`, `arduino-cli`, `esptool`)
    void checkTool(string id, string label, string bin, string fixHint, bool required = true) {
        string found;
        if (bin == "arduino-cli") {
            found = findArduinoCli();
        } else if (bin == "esptool") {
            found = findEsptool();
        } else if (bin == "llvm-symbolizer") {
            found = findExecutableInPath("llvm-symbolizer");
            if (found.length == 0) found = findExecutableInPath("addr2line");
        } else {
            found = findExecutableInPath(bin);
        }
        bool ok = (found.length > 0 && (found != "arduino-cli" || findExecutableInPath("arduino-cli").length > 0));
        if (bin == "arduino-cli") {
            ok = exists(found) || findExecutableInPath("arduino-cli").length > 0;
        }
        if (ok) {
            checks ~= DoctorCheck(id, label, "ok", found, "");
        } else {
            checks ~= DoctorCheck(id, label, required ? "fail" : "warn", bin ~ " not found in PATH", fixHint);
        }
    }

    string arduinoCliFix = (pkgMgr == "pacman")
        ? "sudo pacman -S arduino-cli"
        : "curl -fsSL https://raw.githubusercontent.com/arduino/arduino-cli/master/install.sh | BINDIR=~/.local/bin sh";

    checkTool("ldc2", "Dlang Compiler (ldc2)", "ldc2", distroInstallHint(pkgMgr, "ldc", "ldc", "ldc", "ldc"));
    checkTool("opt", "LLVM Optimizer (opt)", "opt", distroInstallHint(pkgMgr, "llvm", "llvm", "llvm", "llvm"));
    checkTool("llc", "LLVM Static Backend (llc)", "llc", distroInstallHint(pkgMgr, "llvm", "llvm", "llvm", "llvm"));
    checkTool("python3", "Python 3 (Xtensa ll2c)", "python3", distroInstallHint(pkgMgr, "python", "python3", "python3", "python"));
    checkTool("arduino_cli", "Arduino CLI Backend", "arduino-cli", arduinoCliFix);
    checkTool("esptool", "Espressif esptool (ESP32 Probe)", "esptool",
        inTermux ? "pkg install python-cryptography && ~/.local/share/duino/venv/bin/pip install esptool pyserial"
                 : distroInstallHint(pkgMgr, "esptool", "esptool", "esptool"), false);
    checkTool("crash_decoder", "Crash Backtrace Symbolizer", "llvm-symbolizer", distroInstallHint(pkgMgr, "llvm binutils", "llvm binutils", "llvm binutils", "llvm binutils"), false);

    bool allOk = true;
    int warnCount = 0;
    int failCount = 0;
    JSONValue[] checksJson;
    foreach (c; checks) {
        if (c.status == "fail") { allOk = false; failCount++; }
        if (c.status == "warn") warnCount++;
        JSONValue cj = JSONValue(cast(JSONValue[string]) null);
        cj["id"] = JSONValue(c.id);
        cj["name"] = JSONValue(c.name);
        cj["status"] = JSONValue(c.status);
        cj["detail"] = JSONValue(c.detail);
        cj["fix"] = JSONValue(c.fix);
        checksJson ~= cj;
    }

    if (jsonMode) {
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(allOk);
        obj["command"] = JSONValue("doctor");
        obj["failures"] = JSONValue(failCount);
        obj["warnings"] = JSONValue(warnCount);
        obj["checks"] = JSONValue(checksJson);
        writeln(obj.toPrettyString());
        return allOk ? 0 : 1;
    }

    writeln("\n+============================================================+");
    writeln("|                DUINO ENVIRONMENT DOCTOR                    |");
    writeln("+============================================================+");
    foreach (c; checks) {
        string tag = c.status == "ok" ? "[OK]  " : (c.status == "warn" ? "[WARN]" : "[FAIL]");
        writefln("  %s %-36s : %s", tag, c.name, c.detail);
        if (c.fix.length > 0) {
            writefln("         [FIX] %s", c.fix);
        }
    }
    writeln("+------------------------------------------------------------+");
    if (allOk && warnCount == 0) {
        writeln("  Summary: All checks passed! Your system is ready to build & flash.");
    } else {
        writefln("  Summary: %d failure(s), %d warning(s).", failCount, warnCount);
    }
    writeln("+============================================================+");
    return allOk ? 0 : 1;
}

int runSetFqbnCommand(string newFqbn, bool jsonMode) {
    auto proj = loadProject(".");
    if (!proj.loaded) {
        string err = "No active Duino project found in this folder. Please run 'duino init'.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("set-fqbn");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    string fq = newFqbn.strip;
    if (fq.length == 0 || !fq.canFind(":")) {
        string err = "Invalid or empty FQBN (expected e.g. esp32:esp32:esp32s3:PartitionScheme=huge_app).";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("set-fqbn");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writefln("[ERROR] %s", err);
        }
        return 1;
    }

    proj.fqbn = fq;
    saveProjectConfig(".", proj);

    if (jsonMode) {
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(true);
        obj["command"] = JSONValue("set-fqbn");
        obj["fqbn"] = JSONValue(proj.fqbn);
        obj["config_format"] = JSONValue(formatConfigLabel(proj.configFormat));
        obj["project"] = projectToJson(proj);
        writeln(obj.toPrettyString());
    } else {
        writefln("[OK] Updated %s FQBN to '%s'.", formatConfigLabel(proj.configFormat), proj.fqbn);
    }
    return 0;
}

int runSetBaudCommand(string newBaudStr, bool jsonMode) {
    auto proj = loadProject(".");
    if (!proj.loaded) {
        string err = "No active Duino project found in this folder. Please run 'duino init'.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("set-baud");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    uint parsedBaud = 0;
    try { parsedBaud = newBaudStr.strip.to!uint; } catch (Exception) {}
    if (parsedBaud == 0) {
        string err = "Invalid or empty baud rate (expected e.g. 9600, 115200, 921600).";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("set-baud");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writefln("[ERROR] %s", err);
        }
        return 1;
    }

    proj.baud = parsedBaud;
    saveProjectConfig(".", proj);

    if (jsonMode) {
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(true);
        obj["command"] = JSONValue("set-baud");
        obj["baud"] = JSONValue(proj.baud);
        obj["config_format"] = JSONValue(formatConfigLabel(proj.configFormat));
        obj["project"] = projectToJson(proj);
        writeln(obj.toPrettyString());
    } else {
        writefln("[OK] Updated %s serial baud rate to %d.", formatConfigLabel(proj.configFormat), proj.baud);
    }
    return 0;
}

int runTestCommand(bool jsonMode) {
    import std.datetime.stopwatch : AutoStart, StopWatch;
    import std.file : readText;

    auto proj = loadProject(".");
    if (!proj.loaded) {
        string err = "No active Duino project found in this folder. Please run 'duino init'.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("test");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    string rootDir = duinoRootDir();
    string runtimeDir = buildPath(rootDir, "runtime");
    string runtimePath = buildPath(runtimeDir, "duino.d");
    string srcDir = dirName(proj.sourceFile);
    if (srcDir.length == 0) srcDir = ".";

    foreach (libName, libVer; proj.libs) {
        generateLibraryBridgeFiles(".", libName, libVer);
    }

    string[] dSources;
    if (exists(proj.sourceFile)) dSources ~= proj.sourceFile;
    if (exists(srcDir) && isDir(srcDir)) {
        auto mainAbs = exists(proj.sourceFile) ? absolutePath(proj.sourceFile) : "";
        foreach (entry; dirEntries(srcDir, SpanMode.depth)) {
            if (entry.isFile && entry.name.endsWith(".d") && absolutePath(entry.name) != mainAbs) {
                dSources ~= entry.name;
            }
        }
    }

    if (dSources.length == 0) {
        string err = "No Dlang source files found to test.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("test");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writefln("[ERROR] %s", err);
        }
        return 1;
    }

    // Count unittest blocks and collect any library extern(C) duino_* declarations needing host stubs
    string runtimeSrc = exists(runtimePath) ? readText(runtimePath) : "";
    int unittestCount = 0;
    string stubCode = "module duino_host_stubs;\n@nogc nothrow:\nextern(C) {\n";
    bool[string] seenExterns;
    auto extRe = regex(`(?m)^\s*(int|uint|ubyte|ushort|float|double|void)\s+(duino_[A-Za-z0-9_]+)\s*\(([^)]*)\)\s*;`);
    auto utRe  = regex(`(?m)\bunittest\s*\{`);

    foreach (df; dSources) {
        string txt;
        try { txt = readText(df); } catch (Exception) { continue; }
        foreach (_; matchAll(txt, utRe)) {
            unittestCount++;
        }
        foreach (m; matchAll(txt, extRe)) {
            string retType = m[1].strip;
            string fnName  = m[2].strip;
            string params  = m[3].strip;
            if (fnName in seenExterns) continue;
            if (runtimeSrc.canFind(fnName ~ "(")) continue;
            seenExterns[fnName] = true;
            string retStmt = retType == "void" ? "" : (retType == "float" || retType == "double" ? " return 0.0f;" : " return 0;");
            stubCode ~= "    " ~ retType ~ " " ~ fnName ~ "(" ~ params ~ ") {" ~ retStmt ~ " }\n";
        }
    }
    stubCode ~= "}\n";

    string testDir = buildPath(".build", "test");
    mkdirRecurse(testDir);
    string stubsPath  = buildPath(testDir, "duino_host_stubs.d");
    string runnerPath = buildPath(testDir, "duino_host_runner.d");
    string binPath    = buildPath(testDir, "duino_test_runner");

    writeFile(stubsPath, stubCode);
    writeFile(runnerPath,
        "module duino_host_runner;\n" ~
        "extern(C) void duino_entry_setup();\n" ~
        "extern(C) void duino_entry_loop();\n" ~
        "int main() {\n" ~
        "    duino_entry_setup();\n" ~
        "    duino_entry_loop();\n" ~
        "    return 0;\n" ~
        "}\n"
    );

    auto sw = StopWatch(AutoStart.yes);
    string[] ldcCmd = [
        "ldc2", "-unittest", "-d-version=DuinoHostTest",
        "-I=" ~ srcDir, "-I=" ~ runtimeDir
    ] ~ dSources ~ [runtimePath, stubsPath, runnerPath, "-of=" ~ binPath];

    auto compRes = execute(ldcCmd);
    if (compRes.status != 0) {
        sw.stop();
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("test");
            obj["project"] = JSONValue(proj.name);
            obj["stage"] = JSONValue("compile");
            obj["unittest_blocks"] = JSONValue(unittestCount);
            obj["error"] = JSONValue("Host test compilation failed");
            obj["log"] = JSONValue(compRes.output);
            writeln(obj.toPrettyString());
        } else {
            writeln("[FAIL] Host unit test compilation failed:");
            writeln(compRes.output);
        }
        return 1;
    }

    auto runRes = execute([absolutePath(binPath)]);
    sw.stop();
    long elapsedMs = sw.peek.total!"msecs";
    bool ok = (runRes.status == 0);
    string combinedLog = (compRes.output.strip.length > 0 ? (compRes.output.strip ~ "\n") : "") ~ runRes.output;

    if (jsonMode) {
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(ok);
        obj["command"] = JSONValue("test");
        obj["project"] = JSONValue(proj.name);
        obj["stage"] = JSONValue("run");
        obj["unittest_blocks"] = JSONValue(unittestCount);
        obj["smoke_tested_setup_loop"] = JSONValue(true);
        obj["duration_ms"] = JSONValue(elapsedMs);
        obj["message"] = JSONValue(ok
            ? format("Passed %d unittest block(s) + setup()/loop() smoke test in %d ms", unittestCount, elapsedMs)
            : "Unit test assertion failed");
        obj["error"] = JSONValue(ok ? "" : "Unit test assertion failed");
        obj["log"] = JSONValue(combinedLog);
        writeln(obj.toPrettyString());
        return ok ? 0 : 1;
    }

    if (ok) {
        writefln("[PASS] %s: %d unittest block(s) + setup()/loop() host smoke test passed in %d ms!",
            proj.name, unittestCount, elapsedMs);
        if (combinedLog.strip.length > 0) writeln(combinedLog.strip);
    } else {
        writefln("[FAIL] %s: Host unit test failed (%d ms):", proj.name, elapsedMs);
        if (combinedLog.strip.length > 0) writeln(combinedLog.strip);
    }
    return ok ? 0 : 1;
}

int runSizeCommand(bool jsonMode) {
    import std.algorithm : sort;

    auto proj = loadProject(".");
    if (!proj.loaded) {
        string err = "No active Duino project found in this folder. Please run 'duino init'.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("size");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    string targetPath = findProjectElfPath(".");
    if (targetPath.length == 0 || !exists(targetPath)) {
        // Compile a fast Dlang object probe so symbol breakdown works even before a full hardware link
        string rootDir = duinoRootDir();
        string runtimeDir = buildPath(rootDir, "runtime");
        string runtimePath = buildPath(runtimeDir, "duino.d");
        string srcDir = dirName(proj.sourceFile);
        if (srcDir.length == 0) srcDir = ".";
        foreach (libName, libVer; proj.libs) {
            generateLibraryBridgeFiles(".", libName, libVer);
        }
        string[] dSources;
        if (exists(proj.sourceFile)) dSources ~= proj.sourceFile;
        if (exists(srcDir) && isDir(srcDir)) {
            auto mainAbs = exists(proj.sourceFile) ? absolutePath(proj.sourceFile) : "";
            foreach (entry; dirEntries(srcDir, SpanMode.depth)) {
                if (entry.isFile && entry.name.endsWith(".d") && absolutePath(entry.name) != mainAbs) {
                    dSources ~= entry.name;
                }
            }
        }
        mkdirRecurse(".build");
        string probeObj = buildPath(".build", "size_probe.o");
        auto probeRes = execute([
            "ldc2", "-singleobj", "-betterC", "-Oz", "-c",
            "-I=" ~ srcDir, "-I=" ~ runtimeDir
        ] ~ dSources ~ [runtimePath, "-of=" ~ probeObj]);
        if (probeRes.status == 0 && exists(probeObj)) {
            targetPath = probeObj;
        }
    }

    if (targetPath.length == 0 || !exists(targetPath)) {
        string err = "No compiled ELF or object artifact found. Run 'duino build' first.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("size");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writefln("[ERROR] %s", err);
        }
        return 1;
    }

    string nmBin = findExecutableInPath("llvm-nm");
    if (nmBin.length == 0) nmBin = findExecutableInPath("nm");
    if (nmBin.length == 0) {
        string err = "Neither 'llvm-nm' nor 'nm' was found in PATH.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("size");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writefln("[ERROR] %s", err);
        }
        return 1;
    }

    struct SymEntry {
        string name;
        string section; // "FLASH" or "RAM"
        string rawType;
        long bytes;
    }
    SymEntry[] syms;

    auto nmRes = execute([nmBin, "--size-sort", "--radix=d", "--print-size", "-C", targetPath]);
    if (nmRes.status == 0) {
        auto symRe = regex(`^\s*(\d+)\s+(\d+)\s+([A-Za-z])\s+(.+)$`);
        foreach (line; nmRes.output.lineSplitter) {
            auto m = matchFirst(line.strip, symRe);
            if (m.empty) continue;
            long sz = 0;
            try { sz = m[2].to!long; } catch (Exception) {}
            if (sz <= 0) continue;
            string t = m[3];
            string nm = m[4].strip;
            string sec = (t == "B" || t == "b" || t == "D" || t == "d" || t == "G" || t == "g" || t == "S" || t == "s")
                ? "RAM" : "FLASH";
            syms ~= SymEntry(nm, sec, t, sz);
        }
    }
    syms.sort!((a, b) => a.bytes > b.bytes);

    ResourceMetrics lastRes;
    bool hasLastRes = loadLastBuildMetrics(".", proj.fqbn, lastRes);

    if (jsonMode) {
        JSONValue[] symArr;
        size_t limit = min(syms.length, 30);
        foreach (i; 0 .. limit) {
            JSONValue sObj = JSONValue(cast(JSONValue[string]) null);
            sObj["name"] = JSONValue(syms[i].name);
            sObj["section"] = JSONValue(syms[i].section);
            sObj["type"] = JSONValue(syms[i].rawType);
            sObj["bytes"] = JSONValue(syms[i].bytes);
            symArr ~= sObj;
        }
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(true);
        obj["command"] = JSONValue("size");
        obj["project"] = JSONValue(proj.name);
        obj["fqbn"] = JSONValue(proj.fqbn);
        obj["artifact"] = JSONValue(targetPath);
        obj["has_build_metrics"] = JSONValue(hasLastRes);
        obj["resources"] = resourcesToJson(lastRes);
        obj["symbols"] = JSONValue(symArr);
        writeln(obj.toPrettyString());
        return 0;
    }

    writeln("\n+============================================================+");
    writeln("|             DUINO FIRMWARE SYMBOL SIZE REPORT              |");
    writeln("+============================================================+");
    writefln("  Project  : %s (%s)", proj.name, proj.fqbn);
    writefln("  Artifact : %s", targetPath);
    if (hasLastRes) {
        if (lastRes.hasFlash) {
            writefln("  Flash    : %s %3d%% (%s / %s bytes)",
                formatMemoryBar(lastRes.flashPercent, 16), lastRes.flashPercent,
                formatBytes(lastRes.flashBytes), formatBytes(lastRes.flashMax));
        }
        if (lastRes.hasRam) {
            writefln("  RAM      : %s %3d%% (%s / %s bytes)",
                formatMemoryBar(lastRes.ramPercent, 16), lastRes.ramPercent,
                formatBytes(lastRes.ramBytes), formatBytes(lastRes.ramMax));
        }
    }
    writeln("+------------------------------------------------------------+");
    writeln("  SECTION    BYTES  SYMBOL");
    writeln("+------------------------------------------------------------+");
    size_t limit = min(syms.length, 20);
    if (limit == 0) {
        writeln("  (no sized symbols found in artifact)");
    } else {
        foreach (i; 0 .. limit) {
            writefln("  %-7s %8d  %s", syms[i].section, syms[i].bytes, syms[i].name);
        }
    }
    writeln("+============================================================+");
    return 0;
}

string formatDlangSource(string src) {
    import std.array : replicate;
    string[] outLines;
    int braceDepth = 0;
    bool inBlockComment = false;
    int nestedCommentDepth = 0;

    foreach (rawLine; src.replace("\r\n", "\n").lineSplitter) {
        string trimmedRight = rawLine;
        while (trimmedRight.length > 0 && (trimmedRight[$ - 1] == ' ' || trimmedRight[$ - 1] == '\t')) {
            trimmedRight = trimmedRight[0 .. $ - 1];
        }
        string s = trimmedRight.strip;
        if (s.length == 0) {
            if (outLines.length > 0 && outLines[$ - 1].length > 0) {
                outLines ~= "";
            }
            continue;
        }

        if (inBlockComment || nestedCommentDepth > 0) {
            outLines ~= "    ".replicate(braceDepth > 0 ? braceDepth : 0) ~ s;
            for (size_t i = 0; i + 1 < s.length; ++i) {
                if (inBlockComment && s[i] == '*' && s[i + 1] == '/') { inBlockComment = false; ++i; }
                else if (nestedCommentDepth > 0 && s[i] == '/' && s[i + 1] == '+') { nestedCommentDepth++; ++i; }
                else if (nestedCommentDepth > 0 && s[i] == '+' && s[i + 1] == '/') { nestedCommentDepth--; ++i; }
            }
            continue;
        }

        int leadingClose = 0;
        while (leadingClose < cast(int)s.length && s[leadingClose] == '}') {
            leadingClose++;
        }
        int lineIndent = braceDepth - leadingClose;
        if (lineIndent < 0) lineIndent = 0;
        if (s.startsWith("case ") || s.startsWith("default:") || s == "@nogc nothrow:") {
            if (lineIndent > 0 && s == "@nogc nothrow:") lineIndent = 0;
            else if (lineIndent > 0) lineIndent--;
        }
        int extraChainIndent = s.startsWith(".") ? 1 : 0;
        outLines ~= "    ".replicate(lineIndent + extraChainIndent) ~ s;

        bool inStr = false;
        bool inBacktick = false;
        bool inChar = false;
        for (size_t i = 0; i < s.length; ++i) {
            char c = s[i];
            if (inStr) {
                if (c == '\\' && i + 1 < s.length) { ++i; continue; }
                if (c == '"') inStr = false;
                continue;
            }
            if (inBacktick) {
                if (c == '`') inBacktick = false;
                continue;
            }
            if (inChar) {
                if (c == '\\' && i + 1 < s.length) { ++i; continue; }
                if (c == '\'') inChar = false;
                continue;
            }
            if (c == '/' && i + 1 < s.length && s[i + 1] == '/') break;
            if (c == '/' && i + 1 < s.length && s[i + 1] == '*') { inBlockComment = true; ++i; continue; }
            if (c == '/' && i + 1 < s.length && s[i + 1] == '+') { nestedCommentDepth++; ++i; continue; }
            if (c == '"') { inStr = true; continue; }
            if (c == '`') { inBacktick = true; continue; }
            if (c == '\'') { inChar = true; continue; }
            if (c == '{') braceDepth++;
            else if (c == '}') {
                braceDepth--;
                if (braceDepth < 0) braceDepth = 0;
            }
        }
    }
    while (outLines.length > 0 && outLines[$ - 1].length == 0) {
        outLines = outLines[0 .. $ - 1];
    }
    return outLines.join("\n") ~ "\n";
}

int runFmtCommand(bool checkOnly, bool jsonMode) {
    import std.file : readText;
    auto proj = loadProject(".");
    if (!proj.loaded) {
        string err = "No active Duino project found in this folder. Please run 'duino init'.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("fmt");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    string[] dFiles;
    string srcDir = dirName(proj.sourceFile);
    if (srcDir.length == 0) srcDir = ".";
    if (exists(srcDir) && isDir(srcDir)) {
        foreach (entry; dirEntries(srcDir, SpanMode.depth)) {
            if (entry.isFile && entry.name.endsWith(".d") && !baseName(entry.name).startsWith("lib_")) {
                dFiles ~= entry.name;
            }
        }
    } else if (exists(proj.sourceFile)) {
        dFiles ~= proj.sourceFile;
    }

    string[] changedFiles;
    foreach (f; dFiles) {
        string orig;
        try { orig = readText(f); } catch (Exception) { continue; }
        string formatted = formatDlangSource(orig);
        if (formatted != orig) {
            changedFiles ~= f;
            if (!checkOnly) {
                writeFile(f, formatted);
            }
        }
    }

    bool ok = !checkOnly || (changedFiles.length == 0);
    if (jsonMode) {
        JSONValue[] cArr;
        foreach (cf; changedFiles) cArr ~= JSONValue(cf);
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(ok);
        obj["command"] = JSONValue("fmt");
        obj["check_only"] = JSONValue(checkOnly);
        obj["changed_count"] = JSONValue(cast(long)changedFiles.length);
        obj["changed_files"] = JSONValue(cArr);
        writeln(obj.toPrettyString());
        return ok ? 0 : 1;
    }

    if (checkOnly) {
        if (changedFiles.length == 0) {
            writeln("[OK] All Dlang source files are properly formatted.");
            return 0;
        }
        writefln("[WARN] %d file(s) need formatting: %s", changedFiles.length, changedFiles.join(", "));
        return 1;
    }
    writefln("[OK] Formatted %d Dlang file(s) (%d modified).", dFiles.length, changedFiles.length);
    return 0;
}

int runSimCommand(string[] args, bool jsonMode) {
    import std.file : readText;
    auto proj = loadProject(".");
    if (!proj.loaded) {
        string err = "No active Duino project found in this folder. Please run 'duino init'.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("sim");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    int steps = 5;
    string stepsArg = cliFlagValue(args, "--steps").strip;
    if (stepsArg.length > 0) {
        try { steps = stepsArg.to!int; } catch (Exception) {}
        if (steps < 1) steps = 1;
        if (steps > 1000) steps = 1000;
    }

    string rootDir = duinoRootDir();
    string runtimeDir = buildPath(rootDir, "runtime");
    string runtimePath = buildPath(runtimeDir, "duino.d");
    string srcDir = dirName(proj.sourceFile);
    if (srcDir.length == 0) srcDir = ".";
    foreach (libName, libVer; proj.libs) {
        generateLibraryBridgeFiles(".", libName, libVer);
    }

    string[] dSources;
    if (exists(proj.sourceFile)) dSources ~= proj.sourceFile;
    if (exists(srcDir) && isDir(srcDir)) {
        auto mainAbs = exists(proj.sourceFile) ? absolutePath(proj.sourceFile) : "";
        foreach (entry; dirEntries(srcDir, SpanMode.depth)) {
            if (entry.isFile && entry.name.endsWith(".d") && absolutePath(entry.name) != mainAbs) {
                dSources ~= entry.name;
            }
        }
    }

    string runtimeSrc = exists(runtimePath) ? readText(runtimePath) : "";
    string stubCode = "module duino_sim_stubs;\n@nogc nothrow:\nextern(C) {\n";
    bool[string] seenExterns;
    auto extRe = regex(`(?m)^\s*(int|uint|ubyte|ushort|float|double|void)\s+(duino_[A-Za-z0-9_]+)\s*\(([^)]*)\)\s*;`);
    foreach (df; dSources) {
        string txt;
        try { txt = readText(df); } catch (Exception) { continue; }
        foreach (m; matchAll(txt, extRe)) {
            string retType = m[1].strip;
            string fnName  = m[2].strip;
            string params  = m[3].strip;
            if (fnName in seenExterns || runtimeSrc.canFind(fnName ~ "(")) continue;
            seenExterns[fnName] = true;
            string retStmt = retType == "void" ? "" : (retType == "float" || retType == "double" ? " return 0.0f;" : " return 0;");
            stubCode ~= "    " ~ retType ~ " " ~ fnName ~ "(" ~ params ~ ") {" ~ retStmt ~ " }\n";
        }
    }
    stubCode ~= "}\n";

    string initPinCode;
    string pinArg = cliFlagValue(args, "--pin").strip;
    if (pinArg.canFind("=")) {
        auto parts = pinArg.split("=");
        try {
            int pId = parts[0].to!int;
            int pVal = parts[1].to!int;
            if (pId >= 0 && pId < 64) {
                initPinCode ~= format("    duino_host_pin_state_tbl[%d] = %d;\n", pId, pVal ? 1 : 0);
            }
        } catch (Exception) {}
    }
    string adcArg = cliFlagValue(args, "--adc").strip;
    if (adcArg.canFind("=")) {
        auto parts = adcArg.split("=");
        try {
            int aId = parts[0].to!int;
            int aVal = parts[1].to!int;
            if (aId >= 0 && aId < 64) {
                initPinCode ~= format("    duino_host_analog_tbl[%d] = %d;\n", aId, aVal);
            }
        } catch (Exception) {}
    }

    string simDir = buildPath(".build", "sim");
    mkdirRecurse(simDir);
    string stubsPath  = buildPath(simDir, "duino_sim_stubs.d");
    string runnerPath = buildPath(simDir, "duino_sim_runner.d");
    string binPath    = buildPath(simDir, "duino_sim_runner");

    writeFile(stubsPath, stubCode);
    writeFile(runnerPath,
        "module duino_sim_runner;\n" ~
        "import duino : duino_host_analog_tbl, duino_host_millis_val, duino_host_pin_mode_tbl, duino_host_pin_state_tbl, duino_host_print_enabled;\n" ~
        "import core.stdc.stdio : fflush, printf, stdout;\n" ~
        "extern(C) void duino_entry_setup();\n" ~
        "extern(C) void duino_entry_loop();\n" ~
        "int main() {\n" ~
        "    duino_host_print_enabled = true;\n" ~
        initPinCode ~
        "    duino_entry_setup();\n" ~
        format("    foreach (step; 0 .. %d) {\n", steps) ~
        "        uint before = duino_host_millis_val;\n" ~
        "        duino_entry_loop();\n" ~
        "        if (duino_host_millis_val == before) duino_host_millis_val += 500;\n" ~
        "    }\n" ~
        "    fflush(stdout);\n" ~
        "    return 0;\n" ~
        "}\n"
    );

    auto compRes = execute([
        "ldc2", "-d-version=DuinoHostTest",
        "-I=" ~ srcDir, "-I=" ~ runtimeDir
    ] ~ dSources ~ [runtimePath, stubsPath, runnerPath, "-of=" ~ binPath]);
    if (compRes.status != 0) {
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("sim");
            obj["error"] = JSONValue("Host simulator compilation failed");
            obj["log"] = JSONValue(compRes.output);
            writeln(obj.toPrettyString());
        } else {
            writeln("[FAIL] Host simulator compilation failed:");
            writeln(compRes.output);
        }
        return 1;
    }

    auto runRes = execute([absolutePath(binPath)]);
    bool ok = (runRes.status == 0);
    if (jsonMode) {
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(ok);
        obj["command"] = JSONValue("sim");
        obj["project"] = JSONValue(proj.name);
        obj["steps"] = JSONValue(steps);
        obj["output"] = JSONValue(runRes.output);
        writeln(obj.toPrettyString());
        return ok ? 0 : 1;
    }

    writefln("[SIMULATOR] %s — setup() + %d loop() pass(es):", proj.name, steps);
    if (runRes.output.strip.length > 0) {
        writeln(runRes.output.strip);
    } else {
        writeln("  (no Serial output emitted)");
    }
    return ok ? 0 : 1;
}

int runExportCommand(string outDirArg, string zipPathArg, bool jsonMode) {
    import std.file : copy;
    auto proj = loadProject(".");
    if (!proj.loaded) {
        string err = "No active Duino project found in this folder. Please run 'duino init'.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("export");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    string sketchBuildDir = buildPath(".build", "sketch");
    if (!exists(buildPath(sketchBuildDir, "sketch.ino"))) {
        DetectedBoard target;
        target.chip = proj.boardName;
        target.fqbn = proj.fqbn;
        auto bRes = compileProject(target, proj.sourceFile, false, true, proj.libs, proj.gitLibs, proj.pathLibs);
        if (!bRes.ok) {
            if (jsonMode) {
                JSONValue obj = JSONValue(cast(JSONValue[string]) null);
                obj["ok"] = JSONValue(false);
                obj["command"] = JSONValue("export");
                obj["error"] = JSONValue(bRes.message);
                obj["log"] = JSONValue(bRes.log);
                writeln(obj.toPrettyString());
            } else {
                writefln("[ERROR] Build failed during export: %s", bRes.message);
            }
            return 1;
        }
    }

    string cleanProjName = sanitizeLibSlug(proj.name);
    string sketchName = cleanProjName ~ "_sketch";
    string destDir = outDirArg.strip.length > 0 ? outDirArg.strip : buildPath("export", sketchName);
    mkdirRecurse(destDir);

    string[] exportedFiles;
    if (exists(sketchBuildDir) && isDir(sketchBuildDir)) {
        foreach (entry; dirEntries(sketchBuildDir, SpanMode.shallow)) {
            if (!entry.isFile) continue;
            string bn = baseName(entry.name);
            string dstName = (bn == "sketch.ino") ? (baseName(buildNormalizedPath(destDir)) ~ ".ino") : bn;
            string dstPath = buildPath(destDir, dstName);
            copy(entry.name, dstPath);
            exportedFiles ~= dstPath;
        }
    }
    string outBinDir = buildPath(".build", "out");
    if (exists(outBinDir) && isDir(outBinDir)) {
        foreach (entry; dirEntries(outBinDir, SpanMode.shallow)) {
            if (!entry.isFile) continue;
            string bn = baseName(entry.name);
            if (bn.endsWith(".bin") || bn.endsWith(".hex") || bn.endsWith(".uf2") || bn.endsWith(".elf")) {
                string dstPath = buildPath(destDir, bn);
                copy(entry.name, dstPath);
                exportedFiles ~= dstPath;
            }
        }
    }

    string zipCreated;
    if (zipPathArg.strip.length > 0 && findExecutableInPath("zip").length > 0) {
        string zAbs = absolutePath(zipPathArg.strip);
        if (dirName(zAbs).length > 0) mkdirRecurse(dirName(zAbs));
        auto zRes = execute(["zip", "-r", "-q", zAbs, destDir]);
        if (zRes.status == 0) zipCreated = zAbs;
    }

    if (jsonMode) {
        JSONValue[] fArr;
        foreach (ef; exportedFiles) fArr ~= JSONValue(ef);
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(true);
        obj["command"] = JSONValue("export");
        obj["project"] = JSONValue(proj.name);
        obj["export_dir"] = JSONValue(absolutePath(destDir));
        obj["files"] = JSONValue(fArr);
        if (zipCreated.length > 0) obj["zip_path"] = JSONValue(zipCreated);
        writeln(obj.toPrettyString());
        return 0;
    }

    writefln("[OK] Exported standalone Arduino sketch & artifacts (%d file(s)) to: %s",
        exportedFiles.length, absolutePath(destDir));
    if (zipCreated.length > 0) {
        writefln("     Packaged archive: %s", zipCreated);
    }
    return 0;
}

int runTargetsCommand(bool jsonMode) {
    auto proj = loadProject(".");
    if (!proj.loaded) {
        string err = "No active Duino project found in this folder. Please run 'duino init'.";
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("targets");
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writeln(err);
        }
        return 1;
    }

    if (jsonMode) {
        JSONValue[] tArr;
        foreach (tName, tp; proj.targets) {
            JSONValue tObj = JSONValue(cast(JSONValue[string]) null);
            tObj["name"] = JSONValue(tName);
            tObj["board_name"] = JSONValue(tp.boardName);
            tObj["fqbn"] = JSONValue(tp.fqbn);
            tObj["hardware_id"] = JSONValue(tp.hardwareId);
            tObj["port"] = JSONValue(tp.port);
            tObj["baud"] = JSONValue(tp.baud > 0 ? tp.baud : proj.baud);
            tArr ~= tObj;
        }
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(true);
        obj["command"] = JSONValue("targets");
        obj["project"] = JSONValue(proj.name);
        obj["default_fqbn"] = JSONValue(proj.fqbn);
        obj["default_hardware_id"] = JSONValue(proj.hardwareId);
        obj["targets"] = JSONValue(tArr);
        writeln(obj.toPrettyString());
        return 0;
    }

    writefln("Targets in %s (%s):", proj.name, formatConfigLabel(proj.configFormat));
    writefln("  * default: %s [%s] (ID: %s)", proj.boardName, proj.fqbn, proj.hardwareId);
    foreach (tName, tp; proj.targets) {
        writefln("  - %s: %s [%s] (ID: %s)",
            tName,
            tp.boardName.length > 0 ? tp.boardName : proj.boardName,
            tp.fqbn.length > 0 ? tp.fqbn : proj.fqbn,
            tp.hardwareId);
    }
    return 0;
}

int runCompletionsCommand(string shellName) {
    string sh = shellName.strip.toLower;
    if (sh.length == 0) sh = "bash";
    string[] slugs;
    foreach (t; allStarterTemplates()) slugs ~= t.slug;
    foreach (c; allCuratedLibraries()) slugs ~= c.slug;
    string slugList = slugs.join(" ");

    if (sh == "zsh") {
        writeln("#compdef duino\n" ~
            "_duino() {\n" ~
            "  local -a cmds libs\n" ~
            "  cmds=('init:Create new Duino project' 'status:Show project status' 'info:Show detailed project info' " ~
            "'build:Compile project' 'test:Run host unit tests' 'sim:Simulate sketch on host' 'size:Show symbol size report' " ~
            "'fmt:Format Dlang code' 'export:Export standalone sketch' 'targets:List target profiles' " ~
            "'flash:Compile and flash board' 'monitor:Open serial monitor' " ~
            "'lock:Lock hardware ID' 'unlock:Unlock hardware ID' 'set-fqbn:Update board FQBN' 'set-baud:Update serial baud' " ~
            "'lib:Manage project libraries' 'add:Add library' 'remove:Remove library' 'detect:Scan USB boards' " ~
            "'catalog:Search board catalog' 'clean:Remove build artifacts' 'doctor:Check Linux USB & toolchains' " ~
            "'update:Self-update Duino' 'docs:Open searchable HTML docs' 'completions:Print shell completion script')\n" ~
            "  libs=(" ~ slugList ~ ")\n" ~
            "  if (( CURRENT == 2 )); then\n" ~
            "    _describe 'command' cmds\n" ~
            "  elif [[ ${words[2]} == 'lib' && CURRENT == 3 ]]; then\n" ~
            "    compadd search add remove list info update\n" ~
            "  elif [[ ${words[2]} == 'add' || ( ${words[2]} == 'lib' && ( ${words[3]} == 'add' || ${words[3]} == 'info' || ${words[3]} == 'remove' ) ) ]]; then\n" ~
            "    compadd -a libs\n" ~
            "  fi\n" ~
            "}\ncompdef _duino duino");
        return 0;
    }
    if (sh == "fish") {
        writeln("complete -c duino -f\n" ~
            "for cmd in init status info build test sim size fmt export targets flash monitor lock unlock set-fqbn set-baud lib add remove detect catalog clean doctor update docs completions\n" ~
            "  complete -c duino -n '__fish_use_subcommand' -a $cmd\n" ~
            "end\n" ~
            "complete -c duino -n '__fish_seen_subcommand_from lib' -a 'search add remove list info update'\n" ~
            "complete -c duino -n '__fish_seen_subcommand_from add info remove' -a '" ~ slugList ~ "'");
        return 0;
    }
    writeln("_duino_completions() {\n" ~
        "  local cur prev words cword\n" ~
        "  cur=\"${COMP_WORDS[COMP_CWORD]}\"\n" ~
        "  prev=\"${COMP_WORDS[COMP_CWORD-1]}\"\n" ~
        "  if [[ $COMP_CWORD -eq 1 ]]; then\n" ~
        "    COMPREPLY=( $(compgen -W \"init status info clean doctor build test sim size fmt export targets flash lock unlock set-fqbn set-baud monitor lib add remove detect catalog update docs completions --help --json --quick\" -- \"$cur\") )\n" ~
        "    return 0\n" ~
        "  fi\n" ~
        "  if [[ \"${COMP_WORDS[1]}\" == \"lib\" && $COMP_CWORD -eq 2 ]]; then\n" ~
        "    COMPREPLY=( $(compgen -W \"search add remove list info update\" -- \"$cur\") )\n" ~
        "    return 0\n" ~
        "  fi\n" ~
        "  if [[ \"$prev\" == \"add\" || \"$prev\" == \"info\" || \"$prev\" == \"remove\" || \"$prev\" == \"--example\" ]]; then\n" ~
        "    COMPREPLY=( $(compgen -W \"" ~ slugList ~ "\" -- \"$cur\") )\n" ~
        "    return 0\n" ~
        "  fi\n" ~
        "}\ncomplete -F _duino_completions duino");
    return 0;
}

int runChangeTargetBoard() {
    auto proj = loadProject(".");
    if (!proj.loaded) {
        writeln("No active Duino project found in this folder. Please run 'duino init'.");
        return 1;
    }
    if (selectBoardForProject(proj)) {
        saveProjectConfig(".", proj);
        writefln("\n[OK] Updated %s target board to: %s (ID: %s)",
            formatConfigLabel(proj.configFormat), proj.boardName, proj.hardwareId);
    }
    return 0;
}

int runInteractiveMenu() {
    auto initialProj = loadProject(".");
    if (!initialProj.loaded) {
        writeln("No active Duino project found in this folder. Please run 'duino init'.");
        return 1;
    }

    while (true) {
        auto proj = loadProject(".");
        writeln("\n+============================================================+");
        writeln("|            DUINO — ACTIVE PROJECT MENU                     |");
        writeln("+============================================================+");
        writefln("  Working Folder : %s", getcwd());
        writefln("  Active Project : %s (%s)", proj.name, formatConfigLabel(proj.configFormat));
        writefln("  Sketch File    : %s", absolutePath(proj.sourceFile));
        writefln("  Target Board   : %s [%s]", proj.boardName, proj.fqbn);
        writefln("  Locked HW ID   : %s", proj.hardwareId);
        writeln("+------------------------------------------------------------+");
        writeln("  [1] Flash Project to Target Board  (duino flash)");
        writeln("  [2] Open Serial Monitor            (duino monitor)");
        writeln("  [3] Add Library to Project         (duino add)");
        writeln("  [4] Scan Connected Boards          (duino detect)");
        writeln("  [5] Change Project Target Board");
        writeln("  [0] Exit");
        writeln("+------------------------------------------------------------+");
        write("Select option [0-5]: ");
        stdout.flush();

        auto choice = readln().strip;
        if (choice == "0" || choice == "q" || choice == "exit") {
            return 0;
        } else if (choice == "1") {
            runFlashProjectCommand();
        } else if (choice == "2") {
            runSerialMonitorCommand();
        } else if (choice == "3") {
            runAddLibraryCommand();
        } else if (choice == "4") {
            auto boards = detectBoards(true, true);
            printBoards(boards);
        } else if (choice == "5") {
            runChangeTargetBoard();
        } else {
            writeln("Invalid choice. Please enter 1, 2, 3, 4, 5, or 0.");
        }
    }
}

int runUpdateCommand(bool checkOnly, bool forceRebuild, bool jsonMode) {
    string rootDir = duinoRootDir();
    string gitDir = buildPath(rootDir, ".git");

    int emitFail(string err, string stage = "check") {
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(false);
            obj["command"] = JSONValue("update");
            obj["stage"] = JSONValue(stage);
            obj["root_dir"] = JSONValue(rootDir);
            obj["error"] = JSONValue(err);
            writeln(obj.toPrettyString());
        } else {
            writefln("[ERROR] %s", err);
        }
        return 1;
    }

    if (rootDir.startsWith("/usr/") || !exists(gitDir)) {
        string hint = detectLinuxPkgManager() == "pacman"
            ? "Duino appears to be managed by your system package manager (" ~ rootDir ~ "). Update with: yay -Syu duino"
            : "Duino installation at '" ~ rootDir ~ "' is not a git checkout. Re-run install.sh to update.";
        return emitFail(hint, "detect");
    }

    if (findExecutableInPath("git").length == 0) {
        return emitFail("git is not installed in PATH.", "detect");
    }

    auto headBeforeRes = execute(["git", "-C", rootDir, "rev-parse", "--short", "HEAD"]);
    string oldRev = headBeforeRes.status == 0 ? headBeforeRes.output.strip : "unknown";

    if (!jsonMode) {
        writefln("[*] Checking for Duino updates in %s (current: %s)...", rootDir, oldRev);
        stdout.flush();
    }

    auto fetchRes = execute(["git", "-C", rootDir, "fetch", "--quiet"]);
    if (fetchRes.status != 0) {
        return emitFail("git fetch failed: " ~ fetchRes.output.strip, "fetch");
    }

    auto behindRes = execute(["git", "-C", rootDir, "rev-list", "--count", "HEAD..@{u}"]);
    int behindCount = 0;
    if (behindRes.status == 0) {
        try { behindCount = behindRes.output.strip.to!int; } catch (Exception) {}
    }

    auto upRevRes = execute(["git", "-C", rootDir, "rev-parse", "--short", "@{u}"]);
    string upstreamRev = upRevRes.status == 0 ? upRevRes.output.strip : oldRev;

    if (checkOnly) {
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(true);
            obj["command"] = JSONValue("update");
            obj["check_only"] = JSONValue(true);
            obj["current_rev"] = JSONValue(oldRev);
            obj["upstream_rev"] = JSONValue(upstreamRev);
            obj["updates_available"] = JSONValue(behindCount > 0);
            obj["behind_commits"] = JSONValue(behindCount);
            writeln(obj.toPrettyString());
        } else if (behindCount > 0) {
            writefln("[!] %d new commit(s) available (%s -> %s). Run 'duino update' to install.",
                behindCount, oldRev, upstreamRev);
        } else {
            writefln("[OK] Duino is already up to date (%s).", oldRev);
        }
        return 0;
    }

    if (behindCount == 0 && !forceRebuild) {
        if (jsonMode) {
            JSONValue obj = JSONValue(cast(JSONValue[string]) null);
            obj["ok"] = JSONValue(true);
            obj["command"] = JSONValue("update");
            obj["updated"] = JSONValue(false);
            obj["current_rev"] = JSONValue(oldRev);
            obj["new_rev"] = JSONValue(oldRev);
            obj["message"] = JSONValue("Already up to date");
            writeln(obj.toPrettyString());
        } else {
            writefln("[OK] Duino is already up to date (%s). Use 'duino update --force' to rebuild anyway.", oldRev);
        }
        return 0;
    }

    if (behindCount > 0) {
        // Refuse to clobber dirty source files (ignore locally rebuilt bin/duino)
        auto dirtyRes = execute(["git", "-C", rootDir, "status", "--porcelain", "--untracked-files=no"]);
        string[] dirtyFiles;
        foreach (line; dirtyRes.output.lineSplitter) {
            auto s = line.strip;
            if (s.length == 0) continue;
            if (s.endsWith("bin/duino")) continue;
            dirtyFiles ~= s;
        }
        if (dirtyFiles.length > 0) {
            return emitFail(
                "Local uncommitted changes detected in " ~ rootDir ~ " (" ~ dirtyFiles.join(", ") ~
                "). Commit or 'git stash' them before running 'duino update'.",
                "dirty"
            );
        }

        // Reset tracked bin/duino if rebuilt locally so fast-forward pull never conflicts
        execute(["git", "-C", rootDir, "checkout", "--", "bin/duino"]);

        if (!jsonMode) {
            writefln("[1/3] Pulling %d commit(s) (%s -> %s)...", behindCount, oldRev, upstreamRev);
            stdout.flush();
        }
        auto pullRes = execute(["git", "-C", rootDir, "pull", "--ff-only"]);
        if (pullRes.status != 0) {
            return emitFail("git pull --ff-only failed: " ~ pullRes.output.strip, "pull");
        }
    }

    if (!jsonMode) {
        writeln("[2/3] Rebuilding Duino CLI (dub build)...");
        stdout.flush();
    }
    auto dubRes = execute(["dub", "build"], null, Config.none, size_t.max, rootDir);
    if (dubRes.status != 0) {
        return emitFail("dub build failed:\n" ~ dubRes.output.strip, "build_cli");
    }

    bool guiBuilt = false;
    string guiPro = buildPath(rootDir, "gui", "duino-gui.pro");
    string qmakeBin = findExecutableInPath("qmake6");
    if (qmakeBin.length == 0) qmakeBin = findExecutableInPath("qmake-qt6");

    if (exists(guiPro) && qmakeBin.length > 0) {
        string guiBuildDir = buildPath(rootDir, "gui", "build");
        mkdirRecurse(guiBuildDir);
        if (!jsonMode) {
            writeln("[3/3] Rebuilding Duino GUI (qmake6 + make)...");
            stdout.flush();
        }
        auto qmRes = execute([qmakeBin, "../duino-gui.pro", "DESTDIR=."], null, Config.none, size_t.max, guiBuildDir);
        if (qmRes.status != 0) {
            return emitFail("qmake6 failed:\n" ~ qmRes.output.strip, "build_gui");
        }
        auto mkRes = execute(["make", "-j4"], null, Config.none, size_t.max, guiBuildDir);
        if (mkRes.status != 0) {
            return emitFail("GUI make failed:\n" ~ mkRes.output.strip, "build_gui");
        }
        guiBuilt = true;
    }

    auto headAfterRes = execute(["git", "-C", rootDir, "rev-parse", "--short", "HEAD"]);
    string newRev = headAfterRes.status == 0 ? headAfterRes.output.strip : upstreamRev;
    string changelog;
    if (oldRev != newRev) {
        auto logRes = execute(["git", "-C", rootDir, "log", "--oneline", oldRev ~ ".." ~ newRev]);
        if (logRes.status == 0) changelog = logRes.output.strip;
    }

    if (jsonMode) {
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(true);
        obj["command"] = JSONValue("update");
        obj["updated"] = JSONValue(true);
        obj["current_rev"] = JSONValue(oldRev);
        obj["new_rev"] = JSONValue(newRev);
        obj["gui_rebuilt"] = JSONValue(guiBuilt);
        obj["changelog"] = JSONValue(changelog);
        writeln(obj.toPrettyString());
    } else {
        writefln("\n[OK] Duino updated (%s -> %s)%s!", oldRev, newRev, guiBuilt ? " [CLI + GUI]" : " [CLI]");
        if (changelog.length > 0) {
            writeln("\nRecent changes:");
            foreach (l; changelog.lineSplitter) {
                writefln("  %s", l);
            }
        }
    }
    return 0;
}

void printUsage() {
    writeln("Duino Commands:");
    writeln("  duino                        Open active project menu (requires active project in folder)");
    writeln("  duino init [dir]             Initialize a new Duino project & lock target board MAC/Serial");
    writeln("  duino status                 Show active project & board connection status (--json, --quick)");
    writeln("  duino info                   Show detailed project, board, library & memory info (--json, --quick)");
    writeln("  duino clean                  Remove .build/ build artifacts for active project (--json)");
    writeln("  duino doctor                 Check Linux USB permissions, ModemManager & toolchains (--json)");
    writeln("  duino build                  Compile active project without flashing (--json)");
    writeln("  duino test                   Run sketch unittest blocks & setup/loop smoke test on host (--json)");
    writeln("  duino sim                    Simulate setup() + N loop() passes on host CPU (--steps, --pin, --adc, --json)");
    writeln("  duino size                   Show ELF symbol Flash/RAM size breakdown (--json)");
    writeln("  duino fmt                    Format Dlang project source files (--check, --json)");
    writeln("  duino export                 Export standalone Arduino sketch & binaries (--dir, --zip, --json)");
    writeln("  duino targets                List named multi-board target profiles in duino.sdl (--json)");
    writeln("  duino flash                  Verify target board MAC/Serial, compile, and flash (--json, --yes)");
    writeln("  duino lock [target]          Lock active project to connected board [port|mac|serial] (--json, --quick)");
    writeln("  duino unlock                 Unlock project hardware_id to 'any' and port to 'auto' (--json)");
    writeln("  duino monitor                Open serial monitor with ESP32 crash decoder (--timestamp, --log <file>)");
    writeln("  duino lib search [query]     Search curated UFCS & Arduino libraries (--category, --json)");
    writeln("  duino lib add <name>         Add library to project (--git, --path, --example, --tldr, --json)");
    writeln("  duino lib remove <name>      Remove library from project (--json)");
    writeln("  duino lib list               List libraries in active project (--json)");
    writeln("  duino lib info <name>        Show hardware specs & tutorial/TL;DR example (--tldr, --json)");
    writeln("  duino lib update [name]      Update project libraries to latest version (--json)");
    writeln("  duino add [lib]              Shortcut for 'duino lib add'");
    writeln("  duino detect                 Scan connected USB boards (--json, --quick)");
    writeln("  duino update                 Pull latest Duino from GitHub & rebuild CLI + GUI (--check, --force, --json)");
    writeln("  duino docs [anchor]          Open offline searchable HTML tutorial, safety & UFCS API docs (--no-open, --json)");
    writeln("  duino completions [shell]    Print shell completion script for bash, zsh, or fish");
}

int main(string[] args) {
    // Running `duino` with no arguments checks for an active project in current folder
    if (args.length == 1) {
        return runInteractiveMenu();
    }

    auto parsed = parseCliArgs(args);
    if (parsed.helpRequested || parsed.cmd == "help") {
        printUsage();
        return 0;
    }

    if (parsed.unknownFlag.length > 0) {
        writefln("Unknown option: %s", parsed.unknownFlag);
        printUsage();
        return 1;
    }

    bool jsonMode = parsed.jsonMode;
    bool quickMode = parsed.quickMode;
    bool yesMode = parsed.yesMode;
    string cmd = parsed.cmd;
    string arg2 = parsed.positional.length > 0 ? parsed.positional[0] : "";

    if (cmd == "init") {
        return runInitCommand(args, jsonMode);
    } else if (cmd == "catalog") {
        string q = cliFlagValue(args, "--search");
        if (q.length == 0) q = arg2;
        return runCatalogCommand(q, jsonMode);
    } else if (cmd == "status") {
        return runStatusCommand(jsonMode, quickMode);
    } else if (cmd == "info") {
        return runInfoCommand(jsonMode, quickMode);
    } else if (cmd == "clean") {
        return runCleanCommand(jsonMode);
    } else if (cmd == "doctor") {
        return runDoctorCommand(jsonMode);
    } else if (cmd == "update") {
        return runUpdateCommand(parsed.checkMode, parsed.forceMode, jsonMode);
    } else if (cmd == "build") {
        return runBuildCommand(jsonMode, cliFlagValue(args, "--target"));
    } else if (cmd == "test") {
        return runTestCommand(jsonMode);
    } else if (cmd == "sim" || cmd == "simulate") {
        return runSimCommand(args, jsonMode);
    } else if (cmd == "size") {
        return runSizeCommand(jsonMode);
    } else if (cmd == "fmt" || cmd == "format") {
        return runFmtCommand(parsed.checkMode, jsonMode);
    } else if (cmd == "export") {
        string outDir = cliFlagValue(args, "--dir");
        if (outDir.length == 0) outDir = cliFlagValue(args, "--output");
        if (outDir.length == 0) outDir = arg2;
        string zipPath = cliFlagValue(args, "--zip");
        return runExportCommand(outDir, zipPath, jsonMode);
    } else if (cmd == "targets" || cmd == "target") {
        return runTargetsCommand(jsonMode);
    } else if (cmd == "flash" || cmd == "run") {
        return runFlashProjectCommand(jsonMode, yesMode, cliFlagValue(args, "--target"));
    } else if (cmd == "lock") {
        return runLockCommand(args, jsonMode, quickMode);
    } else if (cmd == "unlock") {
        return runUnlockCommand(jsonMode);
    } else if (cmd == "set-fqbn") {
        string fq = cliFlagValue(args, "--fqbn");
        if (fq.length == 0) fq = arg2;
        return runSetFqbnCommand(fq, jsonMode);
    } else if (cmd == "set-baud") {
        string bd = cliFlagValue(args, "--baud");
        if (bd.length == 0) bd = arg2;
        return runSetBaudCommand(bd, jsonMode);
    } else if (cmd == "completions") {
        return runCompletionsCommand(arg2);
    } else if (cmd == "monitor" || cmd == "serial") {
        string logPath = cliFlagValue(args, "--log");
        uint overrideBaud = 0;
        string baudArg = cliFlagValue(args, "--baud").strip;
        if (baudArg.length > 0) {
            try { overrideBaud = baudArg.to!uint; } catch (Exception) {}
        }
        return runSerialMonitorCommand(parsed.timestampMode, logPath, overrideBaud);
    } else if (cmd == "lib") {
        return runLibCommand(args, parsed);
    } else if (cmd == "add") {
        string target = parsed.positional.length > 0 ? parsed.positional.join(" ") : "";
        return runAddLibraryCommand(target, args, jsonMode, parsed.exampleMode, parsed.tldrMode);
    } else if (cmd == "remove" || cmd == "rm") {
        string target = parsed.positional.length > 0 ? parsed.positional.join(" ") : "";
        return runLibRemoveCommand(target, jsonMode);
    } else if (cmd == "docs") {
        return runDocsCommand(args, parsed);
    } else if (cmd == "detect" ||
               (cmd.length == 0 && (jsonMode || quickMode) &&
                !yesMode && !parsed.forceMode && !parsed.hasValueFlags)) {
        auto boards = detectBoards(!quickMode, !jsonMode);
        if (jsonMode) {
            writeln(boardsToJson(boards).toPrettyString());
        } else {
            printBoards(boards);
        }
        return 0;
    } else {
        printUsage();
        return 1;
    }
}

unittest {
    auto pHelp1 = parseCliArgs(["duino", "--help"]);
    assert(pHelp1.helpRequested);

    auto pHelp2 = parseCliArgs(["duino", "status", "--help"]);
    assert(pHelp2.cmd == "status" && pHelp2.helpRequested);

    auto pStatus = parseCliArgs(["duino", "--json", "status"]);
    assert(pStatus.cmd == "status" && pStatus.jsonMode && pStatus.unknownFlag.length == 0);

    auto pStatusQuick = parseCliArgs(["duino", "--quick", "status", "--json"]);
    assert(pStatusQuick.cmd == "status" && pStatusQuick.quickMode && pStatusQuick.jsonMode);

    auto pValFlag = parseCliArgs(["duino", "--port", "/dev/ttyACM0", "lock"]);
    assert(pValFlag.cmd == "lock" && pValFlag.hasValueFlags && pValFlag.positional.length == 0);

    auto pInitPos = parseCliArgs(["duino", "--json", "init", "myproj"]);
    assert(pInitPos.cmd == "init" && pInitPos.jsonMode && pInitPos.positional == ["myproj"]);

    auto pBogus = parseCliArgs(["duino", "--bogus-flag"]);
    assert(pBogus.unknownFlag == "--bogus-flag");

    auto pBareJson = parseCliArgs(["duino", "--json", "--quick"]);
    assert(pBareJson.cmd.length == 0 && pBareJson.jsonMode && pBareJson.quickMode && pBareJson.unknownFlag.length == 0);

    assert(baseFqbnOf("esp32:esp32:esp32s3:FlashSize=16M") == "esp32:esp32:esp32s3");
    assert(baseFqbnOf("arduino:avr:uno") == "arduino:avr:uno");

    // F22: ESP32 Backtrace & RISC-V MEPC crash address extraction
    auto xtAddrs = extractCrashAddressesFromLine("Backtrace: 0x400d1234:0x3ffb5678 0x400d15a0:0x3ffb5690");
    assert(xtAddrs == ["0x400d1234", "0x400d15a0"]);
    auto rvAddrs = extractCrashAddressesFromLine("MEPC    : 0x42001234  RA      : 0x42005678  SP      : 0x3fc91000");
    assert(rvAddrs == ["0x42001234", "0x42005678"]);
    assert(extractCrashAddressesFromLine("Hello From Dlang Duino").length == 0);
}
