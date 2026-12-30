module docs_gen;

import catalog : allCuratedLibraries, allStarterTemplates, CuratedLibrary, renderExampleCode, StarterTemplate;
import project : duinoRootDir;
import std.algorithm : canFind, endsWith, startsWith;
import std.array : appender, join;
import std.conv : to;
import std.file : exists, mkdirRecurse, readText, writeFile = write;
import std.json : JSONValue;
import std.path : absolutePath, buildPath;
import std.process : environment, spawnProcess;
import std.regex : matchAll, regex;
import std.stdio : writefln, writeln;
import std.string : indexOf, lineSplitter, replace, split, strip, toLower;

struct RuntimeApiEntry {
    string name;
    string category;
    string signature;
    string returnType;
    string receiverType;
    string summary;
}

private string htmlEscape(string s) {
    return s.replace("&", "&amp;")
            .replace("<", "&lt;")
            .replace(">", "&gt;")
            .replace("\"", "&quot;");
}

private string classifyApiCategory(string fnName, string retType, string firstParam) {
    string combined = (fnName ~ " " ~ retType ~ " " ~ firstParam).toLower;
    if (firstParam == "Pin" || retType == "Pin" || firstParam == "Debounce") {
        if (fnName == "rgb" || fnName == "red" || fnName == "green" || fnName == "blue" ||
            fnName == "purple" || fnName == "cyan" || fnName == "yellow") {
            return "RGB / NeoPixel";
        }
        return "Digital & Analog Pin";
    }
    if (firstParam == "Pwm" || retType == "Pwm" || fnName.startsWith("pwm")) return "PWM & Tone";
    if (firstParam == "Adc" || retType == "Adc" || firstParam.startsWith("MovingAverage") || firstParam == "Pid" || retType == "Pid" || fnName == "pid" || fnName == "compute" || fnName == "toVolts" || fnName == "mapRange" || fnName == "clamp") return "ADC & Signal Math";
    if (firstParam.startsWith("Duration") || retType.startsWith("Duration") || fnName == "every" || fnName == "wait" || fnName == "waitUs") return "Timing & Multitasking";
    if (firstParam == "SerialPort" || retType == "SerialPort" || fnName == "serial") return "Serial (UART / USB-CDC)";
    if (firstParam.startsWith("I2C") || retType.startsWith("I2C") || fnName == "i2c") return "I2C Bus";
    if (firstParam == "SpiBus" || retType == "SpiBus" || fnName == "spi") return "SPI Bus";
    if (firstParam == "WifiManager" || retType == "WifiManager" || fnName == "wifi") return "Wi-Fi";
    if (firstParam == "EspNow" || retType == "EspNow" || fnName == "espNow" || fnName == "broadcast" || fnName == "sendTo" || fnName == "recv" || fnName == "recvFrom") return "ESP-NOW";
    if (firstParam == "NvsStorage" || retType == "NvsStorage" || fnName == "nvs" || fnName == "save" || fnName == "load") return "Non-Volatile Storage (NVS)";
    if (firstParam == "Watchdog" || retType == "Watchdog" || fnName == "watchdog" ||
        firstParam == "PowerManager" || retType == "PowerManager" || fnName == "power" ||
        firstParam == "SystemInfo" || retType == "SystemInfo" || fnName == "sys") return "System, Watchdog & Power";
    if (firstParam == "Timer" || retType == "Timer") return "Timing & Multitasking";
    if (fnName.startsWith("plot") || fnName == "log" || fnName == "dbg") return "Logging, Plotter & Debug";
    return "Core Runtime";
}

private string describeApiFunction(string fnName, string retType, string firstParam) {
    switch (fnName) {
        case "pin": return "Create a hardware GPIO Pin handle (`pin(13)`). Direct chip GPIO number.";
        case "output": return "Configure pin as digital OUTPUT (automatically detaches active PWM timer if any) and return Pin.";
        case "input": return "Configure pin as high-impedance digital INPUT and return Pin.";
        case "pullup": return "Configure pin as INPUT_PULLUP (internal pull-up resistor enabled for active-low buttons) and return Pin.";
        case "pulldown": return "Configure pin as INPUT_PULLDOWN and return Pin.";
        case "openDrain": return "Configure pin as OUTPUT_OPEN_DRAIN and return Pin.";
        case "high":
        case "on": return "Drive GPIO pin HIGH (3.3V or 5V) and return Pin for UFCS chaining.";
        case "low": return "Drive GPIO pin LOW (0V / GND) and return Pin for UFCS chaining.";
        case "off": return "Turn pin OFF: drives LOW for digital GPIO, writes `rgb(0,0,0)` for NeoPixel RGB pins, or sets duty=0 for Pwm.";
        case "toggle": return "Invert digital GPIO pin state (HIGH <-> LOW) and return Pin.";
        case "write": return "Write boolean or integer digital state (`true`/1 = HIGH, `false`/0 = LOW) and return Pin.";
        case "read": return "Read digital pin state (0 or 1), raw ADC value, or I2C/device value.";
        case "isHigh": return "Return `true` if digital pin currently reads HIGH.";
        case "isLow": return "Return `true` if digital pin currently reads LOW.";
        case "pressed": return "Return `true` when button on pin is pressed (`activeLow = true` by default for `.pullup` buttons).";
        case "analogRead": return "Read raw ADC integer count on pin.";
        case "readMv": return "Read calibrated analog voltage on pin or ADC channel in millivolts (mV).";
        case "readVolts": return "Read calibrated analog voltage on pin or ADC channel in Volts (`0.0f .. 3.3f/5.0f`).";
        case "touchRead": return "Read capacitive touch sensor value on supported pins.";
        case "wait": return "Pause execution for milliseconds (`DurationMs`, `500.ms`, `1.seconds`) or microseconds (`DurationUs`).";
        case "waitUs": return "Pause execution for exact microseconds and return Pin.";
        case "every": return "Compile-time (`__FILE__` + `__LINE__`) non-blocking periodic timer (`if (every(500.ms))`). Never freezes `loop()`.";
        case "us": return "Construct a microsecond duration (`10.us`).";
        case "ms": return "Construct a millisecond duration (`500.ms`).";
        case "seconds": return "Construct a duration in seconds (`2.seconds` = 2000ms).";
        case "minutes": return "Construct a duration in minutes (`5.minutes`).";
        case "hours": return "Construct a duration in hours (`1.hours`).";
        case "pwm": return "Create a dedicated hardware PWM handle (`pwm(pin, freqHz, bits)`) or write raw 8-bit PWM duty to Pin.";
        case "pwmPercent": return "Write 0..100% PWM duty cycle to Pin and return Pin.";
        case "pwmConfig": return "Configure hardware PWM frequency (Hz) and bit resolution (1..16 bits) on Pin.";
        case "duty": return "Write raw duty cycle value to Pwm handle and return Pwm.";
        case "percent": return "Write 0.0..100.0% floating-point duty cycle to Pwm handle and return Pwm.";
        case "pwmReadPercent": return "Measure incoming PWM duty cycle (0..100%) on Pin with non-blocking 25ms timeout cap.";
        case "pwmReadHz": return "Measure incoming PWM frequency in Hz on Pin with non-blocking 25ms timeout cap.";
        case "tone": return "Emit a square-wave audio tone at `freqHz` (with optional `durationMs`) on Pin.";
        case "noTone": return "Stop any active audio tone on Pin and return Pin.";
        case "servoAngle": return "Send a 0..180 degree hobby servo pulse (500..2500us) on Pin.";
        case "servoUs": return "Send an explicit microsecond servo control pulse (400..2600us) on Pin.";
        case "pulseUs": return "Measure pulse width in microseconds (capped at 25,000us default instead of Arduino's 1s freeze).";
        case "distanceCm": return "Trigger HC-SR04 ultrasonic ping and return distance in centimeters (25ms max timeout).";
        case "onRise": return "Attach a `@nogc nothrow` hardware interrupt callback triggered on RISING edge.";
        case "onFall": return "Attach a `@nogc nothrow` hardware interrupt callback triggered on FALLING edge.";
        case "onChange": return "Attach a `@nogc nothrow` hardware interrupt callback triggered on any edge CHANGE.";
        case "detachInterrupt": return "Detach hardware interrupt from Pin.";
        case "rgb": return "Write 24-bit color (`r, g, b`) to an onboard or external WS2812 NeoPixel LED on Pin.";
        case "red":
        case "green":
        case "blue":
        case "purple":
        case "cyan":
        case "yellow": return "Set WS2812 NeoPixel on Pin to preset color with optional brightness (`default 32`) and return Pin.";
        case "adc": return "Create an Analog-to-Digital Converter handle (`adc(pin)`).";
        case "resolution": return "Set ADC bit width (`10`, `12`, etc.) and return Adc.";
        case "toVolts": return "Convert raw ADC integer reading to floating-point Volts (`raw.toVolts(4095, 3.3f)`).";
        case "mapRange": return "Linearly remap a number from `[inMin .. inMax]` to `[outMin .. outMax]`.";
        case "clamp": return "Clamp an `int` or `float` value between `[minVal .. maxVal]` and return it.";
        case "log": return "Print value over Serial with optional prefix string and return the value unchanged for UFCS chaining.";
        case "plot": return "Emit a Teleplot-compatible `>Channel:Value` frame for the Duino Serial Plotter and return the value unchanged.";
        case "plotXY": return "Emit synchronized 2D `>Label.X:x,Label.Y:y` coordinates for the 2D XY Serial Plotter.";
        case "plotXYZ": return "Emit synchronized 3D `>Label.X:x,Label.Y:y,Label.Z:z` coordinates for the 3D XYZ Serial Plotter.";
        case "dbg": return "Compile-time `.tupleof` reflection logger: prints any struct, static array, or primitive with field names and returns it unchanged.";
        case "serial": return "Initialize (or re-initialize on baud change) non-blocking Serial (`0ms` TX/RX timeout) and return `SerialPort`.";
        case "waitForHost": return "Wait up to `timeoutMs` (default 1500ms) for USB-CDC host serial monitor enumeration on boot.";
        case "available": return "Return `true` if at least 1 byte is waiting in the Serial RX buffer (non-blocking).";
        case "readByte": return "Read next byte from Serial RX buffer (`0..255`), or `-1` immediately if empty.";
        case "print": return "Print string, integer, or float to Serial without a trailing newline and return `SerialPort`.";
        case "println": return "Print string, integer, or float to Serial with a trailing newline and return `SerialPort`.";
        case "i2c": return "Initialize non-blocking I2C bus (`5ms` hardware timeout) and return `I2CBus`.";
        case "scan": return "One-line I2C hardware scanner (`i2c.begin.scan;`): pings `0x08..0x77` and prints discovered hex addresses + module hints over Serial.";
        case "ping": return "Return `true` if an I2C device acknowledges at 7-bit `addr` within 5ms.";
        case "device": return "Bind an `I2CDevice` handle to a 7-bit I2C slave address (`i2c.device(0x76)`).";
        case "writeReg": return "Write 1 byte to an 8-bit I2C device register and return the bus/device handle.";
        case "readReg": return "Read 1 byte from an 8-bit I2C device register (returns `-1` on bus timeout/NACK).";
        case "readBytes": return "Compile-time templated burst read (`dev.readBytes!6(reg)`) returning a fixed-size `ubyte[N]` array on the stack.";
        case "spi": return "Return the hardware `SpiBus` handle.";
        case "lock": return "Begin an SPI transaction at `hz` clock speed (`scope(exit) spi.unlock;`).";
        case "unlock": return "End the active SPI transaction and release the bus.";
        case "transfer": return "Transfer 1 full-duplex byte over SPI and return the received byte.";
        case "wifi": return "Return the non-blocking ESP32 `WifiManager` handle.";
        case "connect": return "Start Wi-Fi station connection in the background with auto-reconnect (`wait: true` to block up to 10s).";
        case "isConnected": return "Return `true` when Wi-Fi station has acquired an IP connection.";
        case "rssi": return "Return current Wi-Fi signal strength (RSSI) in dBm.";
        case "showInfo": return "Print Wi-Fi IP address, RSSI, and MAC address over Serial and return `WifiManager`.";
        case "espNow": return "Return the peer-to-peer `EspNow` radio handle.";
        case "broadcast": return "Broadcast any struct/value (`<= 250` bytes enforced by `static assert` at compile time) to all ESP-NOW peers and return the value.";
        case "sendTo": return "Send any struct/value (`<= 250` bytes enforced by `static assert`) to a specific 6-byte peer MAC and return the value.";
        case "recv": return "Pop the latest received ESP-NOW packet into `ref T outPacket` (`<= 250` bytes) and return `true` if a matching packet arrived.";
        case "recvFrom": return "Pop the latest received ESP-NOW packet into `ref T outPacket` and copy the 6-byte sender MAC into `ref ubyte[6] senderMac`.";
        case "reset": return "Reset a reusable `Timer` instance to the current millisecond clock.";
        case "nvs": return "Return the non-volatile Flash / EEPROM storage handle (`Preferences` on ESP32, `EEPROM` on AVR/RP2040).";
        case "putInt": return "Persist a 32-bit signed integer under `key` in non-volatile Flash/EEPROM and return `NvsStorage`.";
        case "getInt": return "Read a 32-bit signed integer from non-volatile Flash/EEPROM under `key` (returns `defaultVal` if unset).";
        case "putFloat": return "Persist a 32-bit float under `key` in non-volatile Flash/EEPROM and return `NvsStorage`.";
        case "getFloat": return "Read a 32-bit float from non-volatile Flash/EEPROM under `key` (returns `defaultVal` if unset).";
        case "save": return "Persist any POD struct/value (`<= 256` bytes) to non-volatile Flash/EEPROM under `key` and return the value for UFCS chaining.";
        case "load": return "Load a POD struct/value (`<= 256` bytes) from non-volatile Flash/EEPROM under `key` into `ref T target` and return it.";
        case "watchdog": return "Return the hardware `Watchdog` timer handle (`esp_task_wdt` on ESP32, `avr/wdt.h` on AVR).";
        case "enable": return "Enable the hardware watchdog timer with the given timeout (`default 5.seconds`) and return `Watchdog`.";
        case "feed": return "Reset/feed the hardware watchdog timer (`watchdog.feed;`) and return `Watchdog`.";
        case "disable": return "Disable the hardware watchdog timer and return `Watchdog`.";
        case "power": return "Return the hardware `PowerManager` handle.";
        case "deepSleep": return "Enter low-power hardware deep sleep for `duration` (`power.deepSleep(10.seconds);`).";
        case "sys": return "Return the `SystemInfo` telemetry handle (`sys.freeHeap`, `sys.uptimeMs`, `sys.uptimeSeconds`).";
        case "freeHeap": return "Return available free SRAM heap memory in bytes.";
        case "uptimeMs": return "Return milliseconds elapsed since boot (`duino_millis()`).";
        case "uptimeSeconds": return "Return seconds elapsed since boot (`duino_millis() / 1000`).";
        case "debounced": return "Non-blocking call-site button debouncer (`if (pin(9).debounced(25.ms))`).";
        case "pid": return "Construct a `@nogc` PID controller (`pid(kp, ki, kd, minOut, maxOut)`).";
        case "compute": return "Compute the next PID control output from `(setpoint, measured)` using elapsed `millis()` and return `float` for UFCS chaining.";
        case "strBuf": return "Construct a zero-allocation 64-byte stack string builder (`strBuf.put(\"T: \").put(24.5f, 1).cstr`).";
        case "crc8": return "Compute 8-bit Dallas/Maxim CRC (`0x8C`) over a struct or byte buffer.";
        case "crc16": return "Compute 16-bit Modbus CRC-16 (`0xA001`) over a struct or byte buffer.";
        case "duino_yield": return "Cooperative RTOS/watchdog yield (`yield()`).";
        default: return "Duino `@nogc nothrow` UFCS runtime function.";
    }
}

RuntimeApiEntry[] extractRuntimeApiEntries() {
    RuntimeApiEntry[] entries;
    string runtimePath = buildPath(duinoRootDir(), "runtime", "duino.d");
    if (!exists(runtimePath)) return entries;

    string src;
    try { src = readText(runtimePath); } catch (Exception) { return entries; }

    bool[string] seenSig;
    auto fnRe = regex(`(?m)^(?!\s*(?:private|if|while|for|return|extern)\b)\s*([A-Za-z_][A-Za-z0-9_\*\(\)\[\]]*)\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(([^)]*)\)\s*\{`);
    foreach (m; matchAll(src, fnRe)) {
        string retType = m[1].strip;
        string fnName = m[2].strip;
        string params = m[3].strip;
        if (fnName == "setup" || fnName == "loop" || fnName.startsWith("duino_")) continue;

        string firstType;
        auto paramParts = params.split(",");
        if (paramParts.length > 0 && paramParts[0].strip.length > 0) {
            auto toks = paramParts[0].strip.split();
            if (toks.length >= 2) firstType = toks[0].strip;
        }
        string sig = retType ~ " " ~ fnName ~ "(" ~ params ~ ")";
        if (sig in seenSig) continue;
        seenSig[sig] = true;

        entries ~= RuntimeApiEntry(
            fnName,
            classifyApiCategory(fnName, retType, firstType),
            sig,
            retType,
            firstType,
            describeApiFunction(fnName, retType, firstType)
        );
    }

    // Add templated UFCS helpers (`every`, `readBytes`, `dbg`, `broadcast`, `sendTo`, `duino_yield`)
    entries ~= RuntimeApiEntry(
        "every", "Timing & Multitasking",
        "bool every(string file = __FILE__, size_t line = __LINE__)(DurationMs d)",
        "bool", "DurationMs",
        describeApiFunction("every", "bool", "DurationMs")
    );
    entries ~= RuntimeApiEntry(
        "readBytes", "I2C Bus",
        "ubyte[N] readBytes(size_t N)(I2CDevice dev, ubyte reg)",
        "ubyte[N]", "I2CDevice",
        describeApiFunction("readBytes", "ubyte[N]", "I2CDevice")
    );
    entries ~= RuntimeApiEntry(
        "dbg", "Logging, Plotter & Debug",
        "T dbg(T)(T val, const(char)* label = null)",
        "T", "T",
        describeApiFunction("dbg", "T", "T")
    );
    entries ~= RuntimeApiEntry(
        "broadcast", "ESP-NOW",
        "T broadcast(T)(T val)  // static assert(T.sizeof <= 250)",
        "T", "T",
        describeApiFunction("broadcast", "T", "T")
    );
    entries ~= RuntimeApiEntry(
        "sendTo", "ESP-NOW",
        "T sendTo(T)(T val, ubyte[6] mac)  // static assert(T.sizeof <= 250)",
        "T", "T",
        describeApiFunction("sendTo", "T", "T")
    );
    entries ~= RuntimeApiEntry(
        "recv", "ESP-NOW",
        "bool recv(T)(EspNow e, ref T outPacket)  // static assert(T.sizeof <= 250)",
        "bool", "EspNow",
        describeApiFunction("recv", "bool", "EspNow")
    );
    entries ~= RuntimeApiEntry(
        "recvFrom", "ESP-NOW",
        "bool recvFrom(T)(EspNow e, ref T outPacket, ref ubyte[6] senderMac)",
        "bool", "EspNow",
        describeApiFunction("recvFrom", "bool", "EspNow")
    );
    entries ~= RuntimeApiEntry(
        "save", "Non-Volatile Storage (NVS)",
        "T save(T)(T val, const(char)* key = \"data\")  // static assert(T.sizeof <= 256)",
        "T", "T",
        describeApiFunction("save", "T", "T")
    );
    entries ~= RuntimeApiEntry(
        "load", "Non-Volatile Storage (NVS)",
        "T load(T)(ref T target, const(char)* key = \"data\")  // static assert(T.sizeof <= 256)",
        "T", "T",
        describeApiFunction("load", "T", "T")
    );
    entries ~= RuntimeApiEntry(
        "duino_yield", "Core Runtime",
        "extern(C) void duino_yield()",
        "void", "",
        describeApiFunction("duino_yield", "void", "")
    );
    return entries;
}

private string renderDualModeCodeCard(string cardId, string title, string badge, string tutorialRaw) {
    string tutHtml = htmlEscape(renderExampleCode(tutorialRaw, false));
    string tldrHtml = htmlEscape(renderExampleCode(tutorialRaw, true));
    return
        `<div class="code-card" id="code-card-` ~ cardId ~ `">` ~
        `<div class="code-toolbar">` ~
        `<div class="code-title"><strong>` ~ htmlEscape(title) ~ `</strong>` ~
        (badge.length > 0 ? (` <span class="badge badge-teal">` ~ htmlEscape(badge) ~ `</span>`) : "") ~
        `</div>` ~
        `<div class="code-actions">` ~
        `<div class="mode-pill">` ~
        `<button class="mode-btn active" onclick="setCodeMode('` ~ cardId ~ `', false)">Tutorial</button>` ~
        `<button class="mode-btn" onclick="setCodeMode('` ~ cardId ~ `', true)">TL;DR</button>` ~
        `</div>` ~
        `<button class="copy-btn" onclick="copyCodeBlock('` ~ cardId ~ `', this)">Copy Code</button>` ~
        `</div></div>` ~
        `<pre class="code-pre" id="pre-tut-` ~ cardId ~ `"><code>` ~ tutHtml ~ `</code></pre>` ~
        `<pre class="code-pre hidden" id="pre-tldr-` ~ cardId ~ `"><code>` ~ tldrHtml ~ `</code></pre>` ~
        `</div>`;
}

string generateDocsHtml(string initialThemeMode = "dark", string customAccent = "#00b4b8") {
    auto apiEntries = extractRuntimeApiEntries();
    auto curatedLibs = allCuratedLibraries();
    auto showcases = allStarterTemplates();

    auto html = appender!string();
    html.put(`<!DOCTYPE html>
<html lang="en" data-theme="` ~ (initialThemeMode == "light" ? "light" : "dark") ~ `">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>Duino Documentation &amp; Microcontroller Learning Hub</title>
<style>
:root, html[data-theme="dark"] {
  --bg: #111419;
  --bg-chrome: #0c0f13;
  --bg-side: #151920;
  --bg-card: #171c24;
  --bg-code: #0d1015;
  --bg-hover: #1f2630;
  --border: #252e3a;
  --text: #e6edf3;
  --text-sec: #b4c0ce;
  --text-muted: #7c8b9e;
  --accent: ` ~ (customAccent.length > 0 ? customAccent : "#00b4b8") ~ `;
  --accent-soft: rgba(0, 180, 184, 0.14);
  --crimson: #e0524a;
  --ok: #3dd68c;
  --warn: #e5b567;
  --warn-bg: rgba(229, 181, 103, 0.12);
  --err: #f85149;
}
html[data-theme="light"] {
  --bg: #f8fafc;
  --bg-chrome: #eef2f6;
  --bg-side: #f1f5f9;
  --bg-card: #ffffff;
  --bg-code: #0f172a;
  --bg-hover: #e2e8f0;
  --border: #cbd5e1;
  --text: #0f172a;
  --text-sec: #334155;
  --text-muted: #64748b;
  --accent: #008184;
  --accent-soft: rgba(0, 129, 132, 0.12);
  --crimson: #c93b32;
  --ok: #15803d;
  --warn: #b45309;
  --warn-bg: rgba(245, 158, 11, 0.14);
  --err: #dc2626;
}
* { box-sizing: border-box; }
body {
  margin: 0;
  font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Inter, sans-serif;
  background: var(--bg);
  color: var(--text);
  line-height: 1.6;
}
header.top-bar {
  position: sticky; top: 0; z-index: 100;
  height: 54px;
  background: var(--bg-chrome);
  border-bottom: 1px solid var(--border);
  display: flex; align-items: center; justify-content: space-between;
  padding: 0 20px; gap: 16px;
}
.brand {
  display: flex; align-items: center; gap: 10px;
  font-weight: 800; font-size: 16px; letter-spacing: 0.4px;
  color: var(--text); text-decoration: none;
}
.brand-chip {
  display: inline-flex; align-items: center; justify-content: center;
  width: 28px; height: 28px; border-radius: 6px;
  background: linear-gradient(135deg, var(--crimson), var(--accent));
  color: #fff; font-family: monospace; font-weight: 900; font-size: 15px;
}
.search-wrap {
  flex: 1; max-width: 520px; position: relative;
}
#searchInput {
  width: 100%; height: 34px;
  padding: 0 12px;
  border-radius: 6px;
  border: 1px solid var(--border);
  background: var(--bg-side);
  color: var(--text);
  font-size: 13px;
}
#searchInput:focus { outline: none; border-color: var(--accent); }
.top-actions { display: flex; align-items: center; gap: 8px; }
.btn {
  height: 32px; padding: 0 12px;
  border-radius: 6px; border: 1px solid var(--border);
  background: var(--bg-side); color: var(--text);
  font-size: 12px; font-weight: 600; cursor: pointer;
}
.btn:hover { border-color: var(--accent); }
.layout {
  display: grid;
  grid-template-columns: 270px 1fr;
  max-width: 1500px;
  margin: 0 auto;
}
nav.sidebar {
  position: sticky; top: 54px;
  height: calc(100vh - 54px);
  overflow-y: auto;
  background: var(--bg-side);
  border-right: 1px solid var(--border);
  padding: 16px 12px 40px;
}
.nav-group-title {
  font-size: 10px; font-weight: 800; text-transform: uppercase;
  letter-spacing: 0.8px; color: var(--text-muted);
  margin: 16px 8px 6px;
}
nav.sidebar a {
  display: block;
  padding: 6px 10px;
  border-radius: 5px;
  color: var(--text-sec);
  text-decoration: none;
  font-size: 13px;
}
nav.sidebar a:hover { background: var(--bg-hover); color: var(--text); }
main.content {
  padding: 28px 40px 80px;
  max-width: 1040px;
}
section.doc-section {
  margin-bottom: 48px;
  padding-bottom: 28px;
  border-bottom: 1px solid var(--border);
  scroll-margin-top: 70px;
}
h1 { font-size: 28px; margin: 0 0 10px; }
h2 { font-size: 21px; margin: 28px 0 12px; color: var(--text); scroll-margin-top: 70px; }
h3 { font-size: 16px; margin: 20px 0 8px; color: var(--text); scroll-margin-top: 70px; }
p, li { color: var(--text-sec); font-size: 14px; }
code {
  font-family: "JetBrains Mono", "Fira Code", monospace;
  font-size: 12.5px;
  background: var(--bg-side);
  padding: 2px 6px;
  border-radius: 4px;
  border: 1px solid var(--border);
  color: var(--accent);
}
.callout {
  padding: 14px 16px;
  border-radius: 8px;
  border: 1px solid var(--border);
  background: var(--bg-card);
  margin: 14px 0;
}
.callout-warn {
  border-left: 4px solid var(--warn);
  background: var(--warn-bg);
}
.callout-ok {
  border-left: 4px solid var(--ok);
}
.callout-err {
  border-left: 4px solid var(--err);
}
.grid-2 {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(300px, 1fr));
  gap: 14px;
  margin: 14px 0;
}
.card {
  background: var(--bg-card);
  border: 1px solid var(--border);
  border-radius: 8px;
  padding: 16px;
  scroll-margin-top: 74px;
}
.card:target, section.doc-section:target, h2:target, h3:target {
  outline: 2px solid var(--accent);
  box-shadow: 0 0 0 4px var(--accent-soft);
}
.badge {
  display: inline-block;
  padding: 2px 8px;
  border-radius: 12px;
  font-size: 11px;
  font-weight: 700;
  font-family: monospace;
  border: 1px solid var(--border);
  background: var(--bg-side);
  color: var(--text-sec);
}
.badge-teal { color: var(--accent); border-color: var(--accent); background: var(--accent-soft); }
.badge-warn { color: var(--warn); border-color: var(--warn); background: var(--warn-bg); }
.code-card {
  border: 1px solid var(--border);
  border-radius: 8px;
  overflow: hidden;
  margin: 14px 0;
  background: var(--bg-code);
}
.code-toolbar {
  display: flex; align-items: center; justify-content: space-between;
  padding: 8px 14px;
  background: var(--bg-side);
  border-bottom: 1px solid var(--border);
  gap: 10px; flex-wrap: wrap;
}
.code-title { font-size: 12.5px; color: var(--text); }
.code-actions { display: flex; align-items: center; gap: 8px; }
.mode-pill {
  display: inline-flex;
  background: var(--bg-chrome);
  border: 1px solid var(--border);
  border-radius: 5px;
  padding: 2px;
}
.mode-btn {
  border: none; background: transparent; color: var(--text-muted);
  font-size: 11px; font-weight: 700; padding: 3px 10px;
  border-radius: 4px; cursor: pointer;
}
.mode-btn.active { background: var(--accent); color: #fff; }
.copy-btn {
  height: 26px; padding: 0 10px;
  border-radius: 5px; border: 1px solid var(--border);
  background: var(--bg-card); color: var(--text);
  font-size: 11px; font-weight: 600; cursor: pointer;
}
.copy-btn:hover { border-color: var(--accent); }
pre.code-pre {
  margin: 0; padding: 14px 16px;
  overflow-x: auto;
  color: #e6edf3;
  font-family: "JetBrains Mono", "Fira Code", monospace;
  font-size: 12.5px;
  line-height: 1.55;
}
pre.code-pre code {
  background: transparent; border: none; padding: 0; color: inherit;
}
.hidden { display: none !important; }
table.doc-table {
  width: 100%; border-collapse: collapse; margin: 14px 0; font-size: 13px;
}
table.doc-table th, table.doc-table td {
  border: 1px solid var(--border);
  padding: 9px 12px;
  text-align: left;
  vertical-align: top;
}
table.doc-table th { background: var(--bg-side); color: var(--text); font-weight: 700; }
.svg-box {
  background: var(--bg-card);
  border: 1px solid var(--border);
  border-radius: 8px;
  padding: 14px;
  margin: 14px 0;
  text-align: center;
}
@media (max-width: 860px) {
  .layout { grid-template-columns: 1fr; }
  nav.sidebar { position: static; height: auto; border-right: none; border-bottom: 1px solid var(--border); }
  main.content { padding: 20px 16px 60px; }
}
</style>
</head>
<body>
<header class="top-bar">
  <a class="brand" href="#top">
    <span class="brand-chip">D</span>
    <span>DUINO DOCS &amp; LEARNING HUB</span>
  </a>
  <div class="search-wrap">
    <input id="searchInput" type="search" placeholder="Search pins, voltage safety, UFCS functions, Dlang -betterC, libraries, CLI... (Ctrl+K or /)" oninput="filterDocs(this.value)" />
  </div>
  <div class="top-actions">
    <button class="btn" onclick="toggleAllModes(false)">All: Tutorial</button>
    <button class="btn" onclick="toggleAllModes(true)">All: TL;DR</button>
    <button class="btn" onclick="toggleTheme()">Theme: Dark / Light</button>
  </div>
</header>

<div class="layout" id="top">
  <nav class="sidebar">
    <div class="nav-group-title">Part 1 · MCU Fundamentals</div>
    <a href="#safety-voltage-power">⚡ Voltage &amp; Power Safety</a>
    <a href="#fundamentals-pins">Pin Types (GPIO / ADC / PWM)</a>
    <a href="#fundamentals-protocols">Protocols (UART / I2C / SPI)</a>

    <div class="nav-group-title">Part 2 · Beginner Tutorial</div>
    <a href="#lesson-0">Lesson 0: Setup &amp; Doctor</a>
    <a href="#lesson-1">Lesson 1: Blink an LED</a>
    <a href="#lesson-2">Lesson 2: Serial Monitor</a>
    <a href="#lesson-3">Lesson 3: Multitasking (every)</a>
    <a href="#lesson-4">Lesson 4: Buttons &amp; ADC</a>
    <a href="#lesson-5">Lesson 5: I2C Scanner &amp; OLED</a>
    <a href="#lesson-6">Lesson 6: Sound, Motion &amp; RGB</a>
    <a href="#lesson-7">Lesson 7: Multi-Board Locking</a>
    <a href="#gotchas">Common Beginner Gotchas</a>

    <div class="nav-group-title">Part 3 · Why Dlang (-betterC)</div>
    <a href="#dlang-showcase">6 Interactive Dlang Showcases</a>
    <a href="#dlang-types">Zero-GC Types &amp; Static Arrays</a>
    <a href="#dlang-superpowers">Dlang Embedded Superpowers</a>
    <a href="#dlang-betterc-table">What's Not in -betterC</a>
    <a href="#dlang-targets">Verified Board Architectures</a>

    <div class="nav-group-title">Part 4 · API &amp; Libraries</div>
    <a href="#api-reference">UFCS Runtime API (` ~ apiEntries.length.to!string ~ `)</a>
    <a href="#library-catalog">Curated Hardware Libraries (16)</a>

    <div class="nav-group-title">Part 5 · CLI &amp; Config</div>
    <a href="#cli-guide">Complete CLI Command Guide</a>
    <a href="#config-formats">duino.sdl · duino.json · @duino:</a>
  </nav>

  <main class="content">
    <!-- ================================================================== -->
    <!-- PART 1: MICROCONTROLLER FUNDAMENTALS                               -->
    <!-- ================================================================== -->
    <section class="doc-section searchable" id="safety-voltage-power">
      <span class="badge badge-warn">PART 1 · HARDWARE SAFETY</span>
      <h1>⚡ Voltage &amp; External Power Safety Guide</h1>
      <p>Microcontrollers and sensors operate at strict voltage limits. Taking 10 seconds to verify voltage and power before wiring prevents permanently frying your board or module.</p>

      <div class="callout callout-warn">
        <strong>Golden Rule #1 — 3.3V vs 5V Logic &amp; Power:</strong>
        <ul>
          <li><strong>3.3V Boards:</strong> <code>ESP32</code>, <code>ESP32-S3</code>, <code>ESP32-C3</code>, and <code>Raspberry Pi Pico (RP2040)</code> use <strong>3.3V</strong> GPIO pins. Their pins are <strong>NOT 5V-tolerant</strong>. Connecting a 5V signal directly to an ESP32 or Pico GPIO pin can permanently damage the chip.</li>
          <li><strong>5V Boards:</strong> <code>Arduino UNO R3 (ATmega328P)</code> uses <strong>5V</strong> GPIO logic. When wiring a <code>⚠️ 3.3V ONLY</code> module (like a bare SX1276 LoRa radio, bare ST7789 IPS display, or bare BME280 sensor without an LDO regulator) to a 5V Arduino UNO, you must use a logic-level shifter.</li>
        </ul>
      </div>

      <div class="grid-2">
        <div class="card">
          <h3>How to Check Any Module Before Wiring</h3>
          <ul>
            <li><strong>Read the PCB Silkscreen:</strong> Look at the pins printed on the sensor board. If it says <code>3V3</code> (and has no <code>5V</code> or <code>VIN</code> pin), power it from your board's <code>3.3V</code> rail.</li>
            <li><strong>Spot the Onboard LDO Regulator:</strong> Many breakout boards include a tiny 3-pin or 5-pin black voltage regulator chip (LDO) that drops 5V down to 3.3V. If a module has no regulator (like bare <code>SX1278 LoRa</code> or bare <code>BME280</code>), it is strictly <strong>3.3V ONLY</strong>.</li>
            <li><strong>When in Doubt, Use 3.3V:</strong> Almost all modern I2C sensors (<code>SSD1306</code>, <code>BME280</code>, <code>MPU6050</code>) work reliably at <strong>3.3V</strong>.</li>
          </ul>
        </div>
        <div class="card">
          <h3>When to Use External Power (+ Common GND!)</h3>
          <ul>
            <li><strong>Never power heavy loads from a GPIO or 3.3V regulator pin:</strong> Hobby servos (<code>SG90</code>/<code>MG996R</code>), stepper motors, relays, and long <code>WS2812 NeoPixel</code> strips draw 500mA–3A+ spikes that will brown-out your microcontroller or burn out its onboard regulator.</li>
            <li><strong>Use a dedicated 5V/6V/12V supply for motors &amp; LED strips</strong> and connect only the <strong>Signal</strong> wire and <strong>GND</strong> to your microcontroller.</li>
            <li><strong>Golden Rule #2 — Always Share Common GND:</strong> Connect the negative (<code>GND</code>) wire of your external power supply to a <code>GND</code> pin on your microcontroller so signals have a shared 0V reference!</li>
          </ul>
        </div>
      </div>

      <div class="svg-box">
        <svg viewBox="0 0 680 150" width="100%" height="145" xmlns="http://www.w3.org/2000/svg">
          <rect x="20" y="25" width="170" height="100" rx="8" fill="#171c24" stroke="#00b4b8" stroke-width="2"/>
          <text x="105" y="55" fill="#e6edf3" font-family="monospace" font-size="13" font-weight="bold" text-anchor="middle">Microcontroller</text>
          <text x="105" y="75" fill="#7c8b9e" font-family="monospace" font-size="11" text-anchor="middle">(ESP32 / Pico / UNO)</text>
          <text x="175" y="95" fill="#00b4b8" font-family="monospace" font-size="11" text-anchor="end">GPIO Pin</text>
          <text x="175" y="115" fill="#b4c0ce" font-family="monospace" font-size="11" text-anchor="end">GND</text>

          <rect x="260" y="25" width="170" height="100" rx="8" fill="#171c24" stroke="#e5b567" stroke-width="2"/>
          <text x="345" y="52" fill="#e6edf3" font-family="monospace" font-size="13" font-weight="bold" text-anchor="middle">External 5V Supply</text>
          <text x="345" y="72" fill="#e5b567" font-family="monospace" font-size="11" text-anchor="middle">(Battery / 5V 2A Buck)</text>
          <text x="415" y="95" fill="#e0524a" font-family="monospace" font-size="11" text-anchor="end">+5V V+</text>
          <text x="345" y="115" fill="#b4c0ce" font-family="monospace" font-size="11" text-anchor="middle">GND (−)</text>

          <rect x="500" y="25" width="160" height="100" rx="8" fill="#171c24" stroke="#3dd68c" stroke-width="2"/>
          <text x="580" y="52" fill="#e6edf3" font-family="monospace" font-size="13" font-weight="bold" text-anchor="middle">Servo / NeoPixels</text>
          <text x="515" y="78" fill="#00b4b8" font-family="monospace" font-size="11">SIG / DIN</text>
          <text x="515" y="96" fill="#e0524a" font-family="monospace" font-size="11">+5V VCC</text>
          <text x="515" y="115" fill="#b4c0ce" font-family="monospace" font-size="11">GND</text>

          <!-- Signal wire -->
          <path d="M 190 91 L 235 91 L 235 12 L 475 12 L 475 74 L 500 74" fill="none" stroke="#00b4b8" stroke-width="2.2"/>
          <!-- +5V Power wire -->
          <line x1="430" y1="92" x2="500" y2="92" stroke="#e0524a" stroke-width="2.5"/>
          <!-- Shared Common GND bus -->
          <line x1="190" y1="112" x2="500" y2="112" stroke="#3dd68c" stroke-width="2.5" stroke-dasharray="6,3"/>
          <circle cx="345" cy="112" r="4" fill="#3dd68c"/>
          <text x="345" y="142" fill="#3dd68c" font-family="monospace" font-size="11" font-weight="bold" text-anchor="middle">▲ COMMON GROUND (Connect MCU GND + External Supply GND + Load GND together)</text>
        </svg>
      </div>
    </section>

    <section class="doc-section searchable" id="fundamentals-pins">
      <span class="badge badge-teal">PART 1 · PIN TYPES &amp; WAVEFORMS</span>
      <h2>Pin Identification &amp; Microcontroller Pin Types</h2>
      <p>In Duino, <code>pin(n)</code> always refers directly to the chip's <strong>GPIO number</strong> (for example, <code>pin(25)</code> is <code>GP25</code> on Raspberry Pi Pico, <code>pin(48)</code> is <code>GPIO48</code> on ESP32-S3, and <code>pin(13)</code> is Digital Pin 13 on Arduino UNO).</p>

      <table class="doc-table">
        <thead>
          <tr><th>Pin Mode / Peripheral</th><th>What It Does</th><th>Duino UFCS Syntax</th></tr>
        </thead>
        <tbody>
          <tr>
            <td><strong>Digital Output</strong></td>
            <td>Drives a pin to <code>HIGH</code> (3.3V/5V) or <code>LOW</code> (0V) to switch LEDs, buzzers, or chip-select lines.</td>
            <td><code>pin(13).output.high.wait(200.ms).low;</code><br/><code>pin(13).on; pin(13).off; pin(13).toggle;</code></td>
          </tr>
          <tr>
            <td><strong>Digital Input &amp; Pull-Up</strong></td>
            <td>Reads whether a pin is at 3.3V/5V or 0V. Use <code>.pullup</code> for buttons wired to <code>GND</code> so the pin never floats when unpressed.</td>
            <td><code>auto btn = pin(4).pullup;</code><br/><code>if (btn.pressed) led.toggle;</code></td>
          </tr>
          <tr>
            <td><strong>Analog Input (ADC)</strong></td>
            <td>Measures continuous voltage (<code>0V .. 3.3V/5V</code>) from potentiometers, thermistors, light sensors, or battery dividers.</td>
            <td><code>adc(1).readVolts.log("V: ");</code><br/><code>adc(1).read.clamp(0, 4095).plot("ADC");</code></td>
          </tr>
          <tr>
            <td><strong>PWM (Pulse Width Modulation)</strong></td>
            <td>Switches a pin HIGH/LOW thousands of times per second to dim LEDs, control motor speed, or generate audio tones.</td>
            <td><code>pwm(5, 5000, 8).percent(65.0f);</code><br/><code>pin(5).pwmPercent(50);</code></td>
          </tr>
          <tr>
            <td><strong>Hardware Interrupts</strong></td>
            <td>Executes a fast <code>@nogc nothrow</code> callback immediately on a rising/falling voltage edge without polling in <code>loop()</code>.</td>
            <td><code>pin(2).pullup.onFall(&amp;onButtonEdge);</code></td>
          </tr>
        </tbody>
      </table>

      <div class="svg-box">
        <svg viewBox="0 0 680 110" width="100%" height="105" xmlns="http://www.w3.org/2000/svg">
          <text x="15" y="22" fill="#b4c0ce" font-family="monospace" font-size="11" font-weight="bold">25% Duty Cycle (pwm.percent(25))</text>
          <path d="M 15 48 L 15 28 L 40 28 L 40 48 L 115 48 L 115 28 L 140 28 L 140 48 L 215 48 L 215 28 L 240 28 L 240 48 L 315 48" fill="none" stroke="#00b4b8" stroke-width="2.2"/>
          <text x="365" y="22" fill="#b4c0ce" font-family="monospace" font-size="11" font-weight="bold">75% Duty Cycle (pwm.percent(75))</text>
          <path d="M 365 48 L 365 28 L 440 28 L 440 48 L 465 48 L 465 28 L 540 28 L 540 48 L 565 48 L 565 28 L 640 28 L 640 48 L 665 48" fill="none" stroke="#3dd68c" stroke-width="2.2"/>
          <text x="340" y="92" fill="#7c8b9e" font-family="monospace" font-size="11" text-anchor="middle">PWM Frequency = cycles per second (Hz) · Duty Cycle = % of each cycle spent HIGH</text>
        </svg>
      </div>
    </section>

    <section class="doc-section searchable" id="fundamentals-protocols">
      <span class="badge badge-teal">PART 1 · COMMUNICATION BUSES</span>
      <h2>Communication Protocols Lookup (UART, I2C, SPI, 1-Wire, ESP-NOW)</h2>
      <table class="doc-table">
        <thead>
          <tr><th>Protocol</th><th>Wires Used</th><th>How It Works &amp; Duino Safety Guards</th><th>Quick UFCS Example</th></tr>
        </thead>
        <tbody>
          <tr>
            <td><strong>UART / USB-CDC Serial</strong></td>
            <td><code>USB</code> or <code>TX</code>, <code>RX</code>, <code>GND</code></td>
            <td>Streams text and plotter telemetry between board and PC. Duino sets <code>0ms</code> TX/RX timeouts so unplugging the Serial Monitor never freezes <code>loop()</code>.</td>
            <td><code>serial(115200).println("Ready");</code></td>
          </tr>
          <tr>
            <td><strong>I2C Bus</strong></td>
            <td><code>SDA</code>, <code>SCL</code>, <code>VCC</code>, <code>GND</code></td>
            <td>Shared 2-wire bus where up to 112 sensors/screens share the same <code>SDA</code> &amp; <code>SCL</code> pins using 7-bit hex addresses (<code>0x3C</code> OLED, <code>0x76</code> BME280, <code>0x68</code> MPU6050). Protected by a <code>5ms</code> hardware timeout.</td>
            <td><code>i2c.begin.scan;</code><br/><code>i2c.device(0x76).readBytes!2(0xFA);</code></td>
          </tr>
          <tr>
            <td><strong>SPI Bus</strong></td>
            <td><code>SCK</code>, <code>MOSI</code>, <code>MISO</code>, <code>CS</code></td>
            <td>High-speed 4-wire bus for color TFT screens (<code>ST7789</code>), LoRa radios (<code>SX1276</code>), and SD cards. Use Dlang <code>scope(exit)</code> to guarantee <code>CS</code> and <code>spi.unlock</code> always release.</td>
            <td><code>spi.lock(1_000_000); cs.low;</code><br/><code>scope(exit) { cs.high; spi.unlock; }</code></td>
          </tr>
          <tr>
            <td><strong>1-Wire</strong></td>
            <td><code>DQ (Data)</code>, <code>VCC</code>, <code>GND</code></td>
            <td>Single data wire (typically with a <code>4.7kΩ</code> pull-up resistor between <code>DQ</code> and <code>VCC</code>) used by <code>DS18B20</code> temperature probes and <code>DHT22</code> sensors.</td>
            <td><code>import lib_ds18b20;</code><br/><code>ds18b20(4).begin.tempC.log;</code></td>
          </tr>
          <tr>
            <td><strong>Wi-Fi &amp; ESP-NOW</strong></td>
            <td>Onboard 2.4GHz Radio</td>
            <td><code>wifi.connect</code> runs non-blocking in the background by default. <code>espNow</code> broadcasts structs up to 250 bytes directly between ESP32 boards without a router (checked at compile time via <code>static assert</code>).</td>
            <td><code>espNow.init;</code><br/><code>myPacket.dbg.broadcast;</code></td>
          </tr>
        </tbody>
      </table>
    </section>

    <!-- ================================================================== -->
    <!-- PART 2: STEP-BY-STEP BEGINNER TUTORIAL                             -->
    <!-- ================================================================== -->
    <section class="doc-section searchable" id="lesson-0">
      <span class="badge badge-teal">PART 2 · STEP-BY-STEP TUTORIAL</span>
      <h1>Progressive Hands-On Tutorial (Lessons 0–7)</h1>
      <p>Every code block below supports the 1-click <strong>[ Tutorial | TL;DR ]</strong> toggle. Click <strong>Tutorial</strong> for line-by-line explanations or <strong>TL;DR</strong> for clean production code.</p>

      <h2 id="lesson-0">Lesson 0 — Environment Check &amp; Creating Your First Project</h2>
      <p>Before plugging in a board, run <code>duino doctor</code> to verify your Linux USB serial group (<code>uucp</code> / <code>dialout</code>), check for <code>ModemManager</code> interference, and verify <code>ldc2</code> + <code>arduino-cli</code>. Then plug in your board via a data USB cable and run <code>duino init</code> (or click <strong>+ New</strong> in <code>duino-gui</code>).</p>

      <h2 id="lesson-1">Lesson 1 — Blink an LED with UFCS</h2>
      <p>Every Duino sketch defines <code>void setup()</code> (runs once on boot), <code>void loop()</code> (runs continuously), and ends with <code>mixin DuinoMain;</code>.</p>
` ~ renderDualModeCodeCard("lesson1", "Lesson 1: Blink an LED", "pin(13).output.toggle", showcases[0].tutorialCode) ~ `

      <h2 id="lesson-2">Lesson 2 — Printing Values &amp; Structs to the Serial Monitor</h2>
      <p>Use <code>serial(115200).println("...")</code> for text, <code>val.log("Label: ")</code> for chainable number/float logging, or <code>myStruct.dbg("State")</code> to print every field of any struct at zero runtime format-string cost.</p>
` ~ renderDualModeCodeCard("lesson2", "Lesson 2: Serial Monitor & Compile-Time .dbg()", "serial · .log · .dbg", showcases[3].tutorialCode) ~ `

      <h2 id="lesson-3">Lesson 3 — Multitasking Without Freezing (<code>every</code> vs <code>wait</code>)</h2>
      <p>Calling <code>wait(1.seconds)</code> pauses the entire CPU. Instead, wrap periodic tasks in <code>if (every(500.ms))</code> so fast LED blinking, button checks, and sensor streaming all run concurrently without blocking each other.</p>
` ~ renderDualModeCodeCard("lesson3", "Lesson 3: Multi-Rate Non-Blocking Scheduler", "every(250.ms) · .plot()", showcases[1].tutorialCode) ~ `

      <h2 id="lesson-4">Lesson 4 — Reading Buttons &amp; Analog Sensors</h2>
      <p>Wire a push-button between a GPIO pin and <code>GND</code>, then configure internal pull-up with <code>pin(4).pullup</code>. Check <code>btn.pressed</code> on every pass of <code>loop()</code>.</p>
` ~ renderDualModeCodeCard("lesson4", "Lesson 4: Active-Low Button & ADC Voltage Pipeline", "pullup.pressed · adc.readVolts",
`module sketch;

import duino;

// [TUTORIAL] Button wired between GPIO 4 and GND (uses internal pull-up resistor)
auto btn = pin(4).pullup;
auto led = pin(13);
auto pot = adc(1);

void setup() {
    btn.pullup;
    led.output;
    serial(115200).println("Button & Analog Sensor Ready");
}

void loop() {
    // [TUTORIAL] Checked continuously because loop() has zero blocking wait() calls
    if (btn.pressed) {
        led.on;
    } else {
        led.off;
    }

    if (every(200.ms)) {
        // [TUTORIAL] Read calibrated voltage and stream to Serial Plotter
        pot.readVolts.plot("Potentiometer V");
    }
}

mixin DuinoMain;
`) ~ `

      <h2 id="lesson-5">Lesson 5 — One-Line I2C Hardware Scanner &amp; OLED Screen</h2>
      <p>Not sure which I2C address your sensor or OLED uses, or whether <code>SDA</code>/<code>SCL</code> are wired backward? Call <code>i2c.begin.scan;</code> inside <code>setup()</code> to ping <code>0x08..0x77</code> with a safe <code>5ms</code> timeout and print discovered modules over Serial.</p>
` ~ renderDualModeCodeCard("lesson5", "Lesson 5: 1-Line I2C Bus Scanner (i2c.begin.scan)", "5ms Timeout",
`module sketch;

import duino;

void setup() {
    // [TUTORIAL] Scans 0x08..0x77 and prints responding hex addresses + module hints over Serial
    i2c.begin.scan;
}

void loop() {
    if (every(5.seconds)) {
        i2c.scan;
    }
}

mixin DuinoMain;
`) ~ `

      <h2 id="lesson-6">Lesson 6 — Sound, Motion &amp; NeoPixel RGB Color</h2>
      <p>Add curated libraries with <code>duino lib add buzzer</code> or 1-click in the GUI Library Manager. Below is the built-in Piezo Buzzer example playing the Pokémon Theme Song:</p>
` ~ renderDualModeCodeCard("lesson6", "Lesson 6: Piezo Buzzer Melody (Pokemon Theme Song)", "import lib_buzzer;",
    curatedLibs.length > 7 ? curatedLibs[7].tutorialExample : showcases[0].tutorialCode) ~ `

      <h2 id="lesson-7">Lesson 7 — Safe Multi-Board Workflows (Hardware-ID Locking)</h2>
      <p>When working with multiple boards on your desk, Linux swaps <code>/dev/ttyACM0</code> and <code>/dev/ttyACM1</code> depending on plug order. Duino locks your project to the board's silicon <strong>MAC address</strong> or <strong>USB Serial ID</strong> so <code>duino flash</code> refuses to overwrite the wrong board.</p>
      <ul>
        <li>Lock to currently plugged-in board: <code>duino lock</code> (or click <strong>Lock</strong> in the GUI header pill).</li>
        <li>Allow flashing any board: <code>duino unlock</code> (sets <code>hardware_id "any"</code>).</li>
      </ul>

      <h2 id="gotchas">Common Beginner Gotchas</h2>
      <div class="callout callout-err">
        <ul>
          <li><strong>Gotcha 1 — One UFCS chain acts on ONE pin:</strong> Writing <code>pin(25).on.wait(500.ms).off;</code> turns pin 25 ON, waits 500ms, and turns pin 25 OFF. Never chain <code>.pin(26)</code> onto <code>pin(25)</code> — start a new statement for each pin.</li>
          <li><strong>Gotcha 2 — Always use explicit time units (<code>.ms</code>, <code>.seconds</code>):</strong> <code>wait(500.ms)</code> and <code>wait(1.seconds)</code> are self-documenting. Plain <code>wait(1)</code> waits 1 millisecond, not 1 second!</li>
          <li><strong>Gotcha 3 — Chained and non-chained calls are 100% interchangeable:</strong> In Dlang UFCS, <code>led.on;</code>, <code>led.on();</code>, and <code>on(led);</code> compile to the exact same machine instruction.</li>
        </ul>
      </div>
    </section>

    <!-- ================================================================== -->
    <!-- PART 3: DLANG (-betterC) FOR MICROCONTROLLERS REFERENCE            -->
    <!-- ================================================================== -->
    <section class="doc-section searchable" id="dlang-showcase">
      <span class="badge badge-teal">PART 3 · DLANG (-betterC) EMBEDDED REFERENCE</span>
      <h1>Why Dlang (<code>-betterC</code>) Is Awesome on Microcontrollers</h1>
      <p>Duino compiles your D code with <code>ldc2 -betterC -Oz</code>: <strong>zero Garbage Collector, zero heap overhead, and 100% C ABI compatibility</strong>—while giving you Dlang's compile-time metaprogramming, UFCS, <code>scope(exit)</code>, and reflection.</p>
`);

    foreach (idx, st; showcases) {
        html.put(renderDualModeCodeCard("showcase_" ~ idx.to!string, st.title, st.featureBadge, st.tutorialCode));
    }

    html.put(`
      <h2 id="dlang-types">1. Zero-GC Data Types, Static Arrays &amp; Structs</h2>
      <table class="doc-table">
        <thead>
          <tr><th>Construct</th><th>Dlang (-betterC) Syntax</th><th>Embedded Memory Behavior</th></tr>
        </thead>
        <tbody>
          <tr>
            <td><strong>Fixed-Width Integers</strong></td>
            <td><code>ubyte</code> (8-bit), <code>byte</code>, <code>ushort</code> (16-bit), <code>short</code>, <code>uint</code> (32-bit), <code>int</code>, <code>ulong</code> (64-bit), <code>long</code></td>
            <td>Exact bit widths across 8-bit AVR, 32-bit RISC-V, ARM, and Xtensa (unlike C's 16-bit vs 32-bit <code>int</code>).</td>
          </tr>
          <tr>
            <td><strong>Floats &amp; Booleans</strong></td>
            <td><code>float</code> (32-bit IEEE-754), <code>double</code> (64-bit), <code>bool</code></td>
            <td>Default-initialized safely; hardware FPU used automatically on ESP32/S3.</td>
          </tr>
          <tr>
            <td><strong>Static Arrays (<code>T[N]</code>)</strong></td>
            <td><code>ubyte[64] rxBuf = 0;</code><br/><code>int[8] samples = [1, 2, 3, 4, 5, 6, 7, 8];</code></td>
            <td>Allocated 100% on the stack or in static <code>.bss</code>/<code>.data</code> RAM. Supports <code>.length</code> and bounds-checked slicing <code>rxBuf[0 .. 16]</code> with zero heap calls.</td>
          </tr>
          <tr>
            <td><strong>ROM / Flash Lookup Tables</strong></td>
            <td><code>immutable ubyte[64] lut = buildTable();</code></td>
            <td>Placed in read-only Flash memory instead of precious SRAM.</td>
          </tr>
          <tr>
            <td><strong>Value Structs</strong></td>
            <td><code>struct Packet { uint id = 1; float v = 3.3f; }</code></td>
            <td>Zero vtable overhead, deterministic field default initialization, and compile-time <code>Packet.sizeof</code> / <code>.tupleof</code> inspection.</td>
          </tr>
        </tbody>
      </table>

      <h2 id="dlang-superpowers">2. Dlang Superpowers That Work on Bare Silicon Today</h2>
      <ul>
        <li><strong>UFCS (Uniform Function Call Syntax):</strong> Any free function <code>Pin high(Pin p)</code> can be called as <code>led.high</code>, allowing fluent left-to-right hardware pipelines (<code>sensor.read.clamp(0, 4095).toVolts.log("V: ").plot("Volts")</code>).</li>
        <li><strong>Compile-Time Function Execution (CTFE):</strong> Call normal D functions at compile time to precompute PWM sine waves, gamma curves, or CRC tables directly into Flash ROM.</li>
        <li><strong>Compile-Time Safety (<code>static assert</code>):</strong> Catch protocol and buffer bugs before flashing—for example, <code>static assert(Packet.sizeof &lt;= 250)</code> stops oversized ESP-NOW packets at edit time.</li>
        <li><strong>Deterministic Scope Guards (<code>scope(exit)</code>):</strong> Place bus unlock or chip-select cleanup right next to acquisition (<code>spi.lock; cs.low; scope(exit) { cs.high; spi.unlock; }</code>).</li>
        <li><strong>Compile-Time Reflection (<code>.tupleof</code>):</strong> <code>myStruct.dbg("Label")</code> iterates struct fields at compile time with zero runtime reflection metadata or <code>printf</code> format strings.</li>
      </ul>

      <h2 id="dlang-betterc-table">3. What Is Disabled in <code>-betterC</code> (and the Embedded Alternative)</h2>
      <table class="doc-table">
        <thead>
          <tr><th>Disabled Full-D Feature</th><th>Why Disabled on MCUs</th><th>Duino (-betterC) Embedded Alternative</th></tr>
        </thead>
        <tbody>
          <tr>
            <td><code>new</code> / GC Dynamic Arrays (<code>arr ~= x</code>)</td>
            <td>Requires Garbage Collector heap &amp; stop-the-world pauses</td>
            <td>Use fixed-size static arrays (<code>ubyte[64] buf;</code>) and slices (<code>buf[0 .. n]</code>)</td>
          </tr>
          <tr>
            <td><code>class</code> inheritance &amp; interfaces</td>
            <td>Requires <code>TypeInfo</code> and GC runtime object monitor</td>
            <td>Use <code>struct</code> value types, UFCS functions, and templates</td>
          </tr>
          <tr>
            <td><code>try</code> / <code>catch</code> / <code>throw</code> exceptions</td>
            <td>DWARF unwinding tables bloat Flash by 40KB+</td>
            <td>Return status codes / <code>bool</code> + use <code>scope(exit)</code> for cleanup</td>
          </tr>
          <tr>
            <td><code>import std.stdio : writeln;</code></td>
            <td>Depends on OS <code>libc</code> <code>stdout</code> file descriptors</td>
            <td>Use <code>serial(115200).println(...)</code>, <code>val.log()</code>, and <code>val.dbg()</code></td>
          </tr>
        </tbody>
      </table>

      <h2 id="dlang-targets">4. Supported Hardware Architectures</h2>
      <table class="doc-table">
        <thead>
          <tr><th>Architecture</th><th>Verified Boards</th><th>Duino Compiler Pipeline</th></tr>
        </thead>
        <tbody>
          <tr>
            <td><strong>8-bit AVR</strong></td>
            <td>Arduino UNO R3 (<code>ATmega328P</code>)</td>
            <td><code>ldc2 -singleobj -mtriple=avr -betterC -Oz -output-s</code> &rarr; <code>duino_app.S</code> + fixed-width <code>stdint.h</code> ABI bridge</td>
          </tr>
          <tr>
            <td><strong>32-bit Xtensa LX6 / LX7</strong></td>
            <td>ESP32 DevKit V1, ESP32-S3 DevKit, TENSTAR ESP32-S3</td>
            <td><code>ldc2 -betterC -Oz -output-ll</code> &rarr; <code>opt</code> &rarr; <code>scripts/duino_ll2c.py</code> &rarr; portable C99 <code>duino_app.c</code></td>
          </tr>
          <tr>
            <td><strong>32-bit RISC-V</strong></td>
            <td>ESP32-C3 Mini (<code>ESP32-C3 QFN32</code>)</td>
            <td><code>ldc2 -betterC -Oz -output-ll</code> &rarr; <code>opt globaldce</code> &rarr; strip TLS &rarr; <code>llc -relocation-model=static</code></td>
          </tr>
          <tr>
            <td><strong>32-bit ARM Cortex-M0+</strong></td>
            <td>Raspberry Pi Pico (<code>RP2040</code>, USB-CDC + <code>RPI-RP2</code> UF2)</td>
            <td><code>ldc2 -mtriple=thumbv6m-none-eabi -mcpu=cortex-m0plus -betterC -Oz</code> &rarr; static assembly + direct UF2 / serial upload</td>
          </tr>
        </tbody>
      </table>
    </section>

    <!-- ================================================================== -->
    <!-- PART 4: UFCS RUNTIME API & TOP-16 CURATED LIBRARY REFERENCE        -->
    <!-- ================================================================== -->
    <section class="doc-section searchable" id="api-reference">
      <span class="badge badge-teal">PART 4 · AUTO-GENERATED FROM runtime/duino.d</span>
      <h1>Duino UFCS Runtime API Reference</h1>
      <p>Pressing <code>F1</code> while your cursor is on any UFCS symbol in <code>duino-gui</code> jumps directly to its <code>#api-&lt;symbol&gt;</code> entry below.</p>
      <table class="doc-table">
        <thead>
          <tr><th>Function / Anchor</th><th>Category</th><th>Dlang Signature</th><th>Description</th></tr>
        </thead>
        <tbody>
`);

    bool[string] emittedAnchor;
    foreach (entry; apiEntries) {
        string anchorId = "";
        if (!(entry.name in emittedAnchor)) {
            emittedAnchor[entry.name] = true;
            anchorId = ` id="api-` ~ htmlEscape(entry.name) ~ `"`;
        }
        html.put(
            `<tr class="searchable"` ~ anchorId ~ `>` ~
            `<td><code>` ~ htmlEscape(entry.name) ~ `</code></td>` ~
            `<td><span class="badge">` ~ htmlEscape(entry.category) ~ `</span></td>` ~
            `<td><code>` ~ htmlEscape(entry.signature) ~ `</code></td>` ~
            `<td>` ~ htmlEscape(entry.summary) ~ `</td>` ~
            `</tr>` ~ "\n"
        );
    }

    html.put(`        </tbody>
      </table>
    </section>

    <section class="doc-section searchable" id="library-catalog">
      <span class="badge badge-teal">PART 4 · AUTO-GENERATED FROM source/catalog.d</span>
      <h2>Top-16 Curated Hardware Libraries</h2>
      <p>Install any curated library with <code>duino lib add &lt;slug&gt;</code> (or click <strong>+ Add to Project</strong> in <code>duino-gui</code>).</p>
`);

    foreach (lib; curatedLibs) {
        bool is3v3Only = lib.voltageBadge.canFind("ONLY");
        html.put(
            `<div class="card searchable" id="lib-` ~ htmlEscape(lib.slug) ~ `" style="margin-bottom: 18px;">` ~
            `<div style="display:flex; justify-content:space-between; align-items:flex-start; gap:12px; flex-wrap:wrap;">` ~
            `<div>` ~
            `<span class="badge badge-teal">★ Curated · ` ~ htmlEscape(lib.category) ~ `</span> ` ~
            `<span class="badge">` ~ htmlEscape(lib.protocolBadge) ~ `</span> ` ~
            `<a href="#safety-voltage-power" style="text-decoration:none;"><span class="badge ` ~ (is3v3Only ? "badge-warn" : "") ~ `">Voltage: ` ~ htmlEscape(lib.voltageBadge) ~ `</span></a>` ~
            `<h3 style="margin:8px 0 4px;">` ~ htmlEscape(lib.cleanName) ~ `</h3>` ~
            `<p style="margin:4px 0 8px;">` ~ htmlEscape(lib.summary) ~ `</p>` ~
            `<p style="margin:0; font-size:12px;">Install: <code>duino lib add ` ~ htmlEscape(lib.slug) ~ `</code> &nbsp;·&nbsp; Import: <code>import lib_` ~ htmlEscape(lib.slug) ~ `;</code> &nbsp;·&nbsp; Wraps: <code>` ~ htmlEscape(lib.arduinoName) ~ ` @ ` ~ htmlEscape(lib.defaultVersion) ~ `</code></p>` ~
            `</div></div>` ~
            renderDualModeCodeCard("lib_" ~ lib.slug, lib.cleanName ~ " Example", "import lib_" ~ lib.slug ~ ";", lib.tutorialExample) ~
            `</div>` ~ "\n"
        );
    }

    html.put(`    </section>

    <!-- ================================================================== -->
    <!-- PART 5: COMPLETE CLI GUIDE & PROJECT CONFIG REFERENCE              -->
    <!-- ================================================================== -->
    <section class="doc-section searchable" id="cli-guide">
      <span class="badge badge-teal">PART 5 · CLI &amp; MULTI-FORMAT CONFIG</span>
      <h1>Complete Duino CLI Command Reference</h1>
      <p>Every command supports <code>--json</code> for automation and GUI parity.</p>
      <table class="doc-table">
        <thead>
          <tr><th>Command</th><th>Flags</th><th>What It Does</th></tr>
        </thead>
        <tbody>
          <tr><td><code>duino init [dir]</code></td><td><code>--example &lt;slug&gt; --tldr --fqbn --port --hardware-id --force --json</code></td><td>Create a new project (with optional starter template or curated library example) and lock target board ID.</td></tr>
          <tr><td><code>duino build</code></td><td><code>--json</code></td><td>Compile Dlang (<code>-betterC</code>) + Arduino core without flashing and print Flash/RAM usage gauges.</td></tr>
          <tr><td><code>duino flash</code></td><td><code>--yes --json</code></td><td>Verify locked <code>hardware_id</code>, back up any mounted <code>.py</code> files, compile, and flash.</td></tr>
          <tr><td><code>duino monitor</code></td><td><code>--timestamp --log &lt;file&gt; --baud &lt;rate&gt;</code></td><td>Open POSIX non-blocking serial monitor with hardware-ID auto-reconnect and automatic ESP32 <code>addr2line</code> crash backtrace decoding.</td></tr>
          <tr><td><code>duino status</code> / <code>duino info</code></td><td><code>--quick --json</code></td><td>Show active project config, lock match state, connected port, and cached Flash/RAM metrics.</td></tr>
          <tr><td><code>duino detect</code> / <code>duino catalog</code></td><td><code>--quick --search &lt;q&gt; --json</code></td><td>Scan plugged-in USB boards (<code>udev</code> + <code>esptool</code> + <code>UF2</code>) or search the board catalog.</td></tr>
          <tr><td><code>duino lock [target]</code> / <code>duino unlock</code></td><td><code>--port --mac --serial --quick --json</code></td><td>Bind project to a physical board's MAC/Serial ID in-place or unlock to <code>"any"</code>.</td></tr>
          <tr><td><code>duino set-fqbn &lt;fqbn&gt;</code> / <code>duino set-baud &lt;baud&gt;</code></td><td><code>--json</code></td><td>Update target board FQBN or serial monitor baud rate in-place across <code>duino.sdl</code>, <code>duino.json</code>, or <code>@duino:</code>.</td></tr>
          <tr><td><code>duino lib search|add|remove|list|info|update</code></td><td><code>--category --git --path --example --tldr --json</code></td><td>Search, install, inspect, or update curated UFCS wrappers, Arduino registry libraries, Git repos, and local path libraries.</td></tr>
          <tr><td><code>duino doctor</code></td><td><code>--json</code></td><td>Verify Linux USB serial groups (<code>uucp</code>/<code>dialout</code>), <code>ModemManager</code>/<code>brltty</code>, and required compiler toolchains.</td></tr>
          <tr><td><code>duino clean</code> / <code>duino update</code></td><td><code>--check --force --json</code></td><td>Remove <code>.build/</code> artifacts or self-update Duino from Git and rebuild CLI + GUI.</td></tr>
          <tr><td><code>duino docs</code></td><td><code>--no-open --output &lt;dir&gt; --theme &lt;mode&gt; --json</code></td><td>Generate and open this offline searchable HTML documentation hub.</td></tr>
          <tr><td><code>duino completions [bash|zsh|fish]</code></td><td></td><td>Output shell tab-completion script for subcommands and library slugs.</td></tr>
        </tbody>
      </table>

      <h2 id="config-formats">Multi-Format Project Configuration</h2>
      <p>Duino supports three project configuration formats and preserves your chosen format in-place on <code>lock</code>, <code>unlock</code>, <code>set-fqbn</code>, <code>set-baud</code>, and <code>lib add/remove</code>:</p>
      <div class="grid-2">
        <div class="card">
          <h3>1. <code>duino.sdl</code> (Default)</h3>
          <pre class="code-pre"><code>name "WeatherNode"
board_name "ESP32-S3"
fqbn "esp32:esp32:esp32s3:CDCOnBoot=cdc"
hardware_id "02:00:00:00:00:01"
port "/dev/ttyACM0"
source "source/sketch.d"
baud 115200
lib "Adafruit SSD1306" "2.5.13"</code></pre>
        </div>
        <div class="card">
          <h3>2. <code>duino.json</code> &amp; 3. Inline <code>// @duino:</code></h3>
          <pre class="code-pre"><code>// Single-file inline header inside source/sketch.d:
// @duino: fqbn="arduino:avr:uno" hardware_id="any" baud="115200" lib="Servo@1.2.2"
import duino;
void setup() {}
void loop() {}
mixin DuinoMain;</code></pre>
        </div>
      </div>
    </section>
  </main>
</div>

<script>
function setCodeMode(cardId, tldr) {
  var card = document.getElementById('code-card-' + cardId);
  if (!card) return;
  var tutPre = document.getElementById('pre-tut-' + cardId);
  var tldrPre = document.getElementById('pre-tldr-' + cardId);
  var btns = card.querySelectorAll('.mode-btn');
  if (tldr) {
    tutPre.classList.add('hidden');
    tldrPre.classList.remove('hidden');
    if (btns.length >= 2) { btns[0].classList.remove('active'); btns[1].classList.add('active'); }
  } else {
    tldrPre.classList.add('hidden');
    tutPre.classList.remove('hidden');
    if (btns.length >= 2) { btns[1].classList.remove('active'); btns[0].classList.add('active'); }
  }
}
function toggleAllModes(tldr) {
  document.querySelectorAll('.code-card').forEach(function(c) {
    var id = c.id.replace('code-card-', '');
    setCodeMode(id, tldr);
  });
}
function copyCodeBlock(cardId, btn) {
  var tutPre = document.getElementById('pre-tut-' + cardId);
  var tldrPre = document.getElementById('pre-tldr-' + cardId);
  var activePre = (tldrPre && !tldrPre.classList.contains('hidden')) ? tldrPre : tutPre;
  if (!activePre) return;
  navigator.clipboard.writeText(activePre.innerText).then(function() {
    var old = btn.innerText;
    btn.innerText = 'Copied!';
    setTimeout(function() { btn.innerText = old; }, 1200);
  });
}
function toggleTheme() {
  var html = document.documentElement;
  html.setAttribute('data-theme', html.getAttribute('data-theme') === 'light' ? 'dark' : 'light');
}
function filterDocs(q) {
  var terms = q.trim().toLowerCase().split(/\s+/).filter(Boolean);
  document.querySelectorAll('.searchable').forEach(function(el) {
    if (terms.length === 0) {
      el.classList.remove('hidden');
      return;
    }
    var txt = el.innerText.toLowerCase();
    var ok = terms.every(function(t) { return txt.indexOf(t) >= 0; });
    if (ok) el.classList.remove('hidden');
    else el.classList.add('hidden');
  });
}
document.addEventListener('keydown', function(e) {
  if ((e.ctrlKey && e.key.toLowerCase() === 'k') || (e.key === '/' && document.activeElement.tagName !== 'INPUT')) {
    e.preventDefault();
    var inp = document.getElementById('searchInput');
    if (inp) { inp.focus(); inp.select(); }
  }
});
</script>
</body>
</html>
`);
    return html.data;
}

string writeDocsBundle(string outDir = "", string themeMode = "dark", string accentHex = "#00b4b8") {
    string targetDir = outDir.strip;
    if (targetDir.length == 0) {
        string homeDir = environment.get("HOME", "").strip;
        if (homeDir.length > 0) {
            targetDir = buildPath(homeDir, ".cache", "duino", "docs");
        } else {
            targetDir = buildPath(".build", "docs");
        }
    }
    mkdirRecurse(targetDir);
    string indexPath = buildPath(targetDir, "index.html");
    writeFile(indexPath, generateDocsHtml(themeMode, accentHex));
    return absolutePath(indexPath);
}

int runDocsCliCommand(bool noOpen, string outDir, string themeMode, bool jsonMode, string anchor = "") {
    string indexPath = writeDocsBundle(outDir, themeMode.length > 0 ? themeMode : "dark");
    string url = "file://" ~ indexPath ~ (anchor.length > 0 ? ("#" ~ anchor) : "");

    if (!noOpen && !jsonMode && environment.get("DUINO_MOCK_DEV_DIR", "").length == 0) {
        try {
            spawnProcess(["xdg-open", url]);
        } catch (Exception) {}
    }

    if (jsonMode) {
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["ok"] = JSONValue(true);
        obj["command"] = JSONValue("docs");
        obj["path"] = JSONValue(indexPath);
        obj["url"] = JSONValue(url);
        writeln(obj.toPrettyString());
        return 0;
    }

    writefln("[OK] Generated Duino HTML Docs & Learning Hub: %s", indexPath);
    writefln("     URL: %s", url);
    return 0;
}

unittest {
    auto apis = extractRuntimeApiEntries();
    assert(apis.length >= 40);
    string html = generateDocsHtml("dark", "#00b4b8");
    assert(html.canFind(`id="safety-voltage-power"`));
    assert(html.canFind(`id="api-pin"`));
    assert(html.canFind(`id="api-every"`));
    assert(html.canFind(`id="api-scan"`));
    assert(html.canFind(`id="lib-ssd1306"`));
    assert(html.canFind(`id="lib-buzzer"`));
}
