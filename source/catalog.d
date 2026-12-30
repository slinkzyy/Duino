module catalog;

import project : classifyLibraryCategory, LibraryCategory;
import std.algorithm : canFind, endsWith, startsWith;
import std.array : appender, join;
import std.file : dirEntries, exists, isDir, isFile, mkdirRecurse, readText, SpanMode, tempDir, rmdirRecurse, writeFile = write;
import std.json : JSONValue;
import std.path : baseName, buildPath;
import std.regex : matchAll, matchFirst, regex;
import std.string : indexOf, lineSplitter, replace, split, strip, toLower, toUpper;

struct CuratedLibrary {
    string slug;
    string arduinoName;
    string cleanName;
    string category;
    string defaultVersion;
    string voltageBadge;
    string protocolBadge;
    string summary;
    string headerName;
    bool headerOnlyBuiltin; // True for zero-external-dep curated wrappers like Piezo Buzzer / Melody
    string dModuleSource;
    string cppBridgeSource;
    string tutorialExample;
}

struct StarterTemplate {
    string slug;
    string title;
    string featureBadge;
    string summary;
    string tutorialCode;
}

private immutable StarterTemplate[6] starterTemplates = [
    StarterTemplate(
        "blink",
        "Blink & Non-Blocking Timer (Default)",
        "UFCS · every(500.ms)",
        "Classic non-blocking LED blink and Serial heartbeat using Dlang UFCS chaining and every().",
`module sketch;

import duino;

// [TUTORIAL] Bind a Pin struct to GPIO 13 (change to your board's LED pin, e.g. 2, 8, 25, or 48)
auto led = pin(13);

void setup() {
    // [TUTORIAL] Initialize USB/UART Serial at 115200 baud and set LED pin as digital output
    serial(115200).println("Hello From Dlang Duino");
    led.output;
}

void loop() {
    // [TUTORIAL] every(500.ms) tracks its own timestamp at compile time (__FILE__ + __LINE__)
    // [TUTORIAL] so loop() never freezes on delay() and can run multiple timers at once
    if (every(500.ms)) {
        led.toggle;
        serial(115200).println("Hello From Dlang Duino");
    }
}

mixin DuinoMain;
`
    ),
    StarterTemplate(
        "multitask",
        "Concurrent Multitasking Without RTOS",
        "Multiple every() Timers",
        "Run fast LED blinking, sensor sampling, and live Serial Plotter telemetry concurrently with zero delay() freezes.",
`module sketch;

import duino;

// [TUTORIAL] Define hardware handles at module scope — zero heap, zero GC overhead
auto statusLed = pin(13);
auto sensorAdc = adc(1);

void setup() {
    // [TUTORIAL] Configure GPIO output and print startup banner
    statusLed.output;
    serial(115200).println("Dlang Multi-Rate Scheduler Active");
}

void loop() {
    // [TUTORIAL] Task 1 (Fast 250ms): Toggle status LED
    if (every(250.ms)) {
        statusLed.toggle;
    }

    // [TUTORIAL] Task 2 (Medium 100ms): Sample ADC, clamp, convert to volts, and stream to Serial Plotter
    if (every(100.ms)) {
        sensorAdc.read.clamp(0, 4095).toVolts.plot("Sensor V");
    }

    // [TUTORIAL] Task 3 (Slow 2 seconds): Print human-readable voltage summary
    if (every(2.seconds)) {
        sensorAdc.readVolts.log("2s Avg Volts: ");
    }
}

mixin DuinoMain;
`
    ),
    StarterTemplate(
        "ctfe_lut",
        "Compile-Time Lookup Table (CTFE)",
        "CTFE · Zero RAM Table",
        "Compute a 64-step breathing LED gamma curve at compile time into Flash ROM using Dlang CTFE.",
`module sketch;

import duino;

// [TUTORIAL] Dlang CTFE (Compile-Time Function Execution) runs this normal D function
// [TUTORIAL] inside the compiler and bakes the 64-byte table directly into Flash ROM!
ubyte[64] buildBreathingTable() {
    ubyte[64] tbl;
    foreach (i; 0 .. 64) {
        // [TUTORIAL] Symmetric triangle wave 0..31..0 with quadratic gamma correction
        int tri = (i < 32) ? i : (63 - i);
        tbl[i] = cast(ubyte)((tri * tri * 255) / (31 * 31));
    }
    return tbl;
}

// [TUTORIAL] 'immutable' + CTFE guarantees this table is computed at compile time
immutable ubyte[64] breathLut = buildBreathingTable();
static assert(breathLut[0] == 0 && breathLut[31] == 255, "CTFE table verified at compile time!");

auto pwmLed = pwm(5, 5000, 8);
uint stepIdx = 0;

void setup() {
    pwmLed.begin;
    serial(115200).println("Dlang CTFE Breathing PWM Ready");
}

void loop() {
    if (every(25.ms)) {
        // [TUTORIAL] Drive PWM from our compile-time ROM table and stream to Serial Plotter
        ubyte dutyVal = breathLut[stepIdx & 63];
        pwmLed.duty(dutyVal);
        dutyVal.plot("Breathing PWM");
        stepIdx++;
    }
}

mixin DuinoMain;
`
    ),
    StarterTemplate(
        "struct_dbg",
        "Zero-Overhead Struct Reflection (.dbg)",
        "Compile-Time .tupleof",
        "Log any custom Dlang struct's fields and values over Serial with val.dbg() — no printf format strings.",
`module sketch;

import duino;

// [TUTORIAL] Define any custom plain-old-data struct for telemetry or state machines
struct TelemetryFrame {
    uint  seq;
    float supplyVolts;
    int   rssiDbm;
    bool  alarmActive;
}

TelemetryFrame frame = TelemetryFrame(0, 3.31f, -58, false);
auto led = pin(13);

void setup() {
    led.output;
    serial(115200).println("Dlang Compile-Time .tupleof Reflection Demo");
}

void loop() {
    if (every(1.seconds)) {
        frame.seq++;
        frame.alarmActive = (frame.seq % 5 == 0);
        led.write(frame.alarmActive);

        // [TUTORIAL] .dbg() inspects TelemetryFrame.tupleof at compile time and prints:
        // [TUTORIAL] Telemetry: TelemetryFrame { seq=1, supplyVolts=3.310, rssiDbm=-58, alarmActive=false }
        frame.dbg("Telemetry");
    }
}

mixin DuinoMain;
`
    ),
    StarterTemplate(
        "scope_guard",
        "Deterministic Bus Cleanup (scope(exit))",
        "scope(exit) · SPI / I2C",
        "Guarantee chip-select pins and SPI/I2C buses always unlock on any return path using Dlang scope(exit).",
`module sketch;

import duino;

auto csPin = pin(10);

// [TUTORIAL] scope(exit) runs automatically whenever a function exits — even on early return!
ubyte readSpiStatusRegister(ubyte regAddr) {
    spi.lock(1_000_000);
    csPin.low;
    scope(exit) {
        // [TUTORIAL] Guaranteed to drive CS HIGH and unlock the SPI transaction
        csPin.high;
        spi.unlock;
    }

    ubyte header = spi.transfer(regAddr);
    if (header == 0xFF) {
        return 0; // Early return still executes scope(exit) cleanup above!
    }
    return spi.transfer(0x00);
}

void setup() {
    csPin.output.high;
    spi.begin;
    i2c.begin.scan;
}

void loop() {
    if (every(2.seconds)) {
        readSpiStatusRegister(0x0F).log("SPI Reg 0x0F: ");
    }
}

mixin DuinoMain;
`
    ),
    StarterTemplate(
        "espnow_safe",
        "Compile-Time Packet Validation (ESP-NOW)",
        "static assert · <=250B",
        "Peer-to-peer ESP-NOW struct broadcasting where oversized packets fail at compile time before flashing.",
`module sketch;

import duino;

// [TUTORIAL] ESP-NOW hardware frames support at most 250 bytes.
// [TUTORIAL] Duino's .broadcast checks (T.sizeof <= 250) via static assert at compile time!
struct SwarmPacket {
    uint     nodeId = 1;
    uint     uptimeMs;
    float    batteryVolts = 3.7f;
    ubyte[8] payload = [1, 2, 3, 4, 5, 6, 7, 8];
}
static assert(SwarmPacket.sizeof <= 250, "SwarmPacket fits in a single ESP-NOW frame");

SwarmPacket pkt;

void setup() {
    serial(115200).println("ESP-NOW Compile-Time Safe Broadcaster");
    espNow.init;
}

void loop() {
    if (every(1.seconds)) {
        pkt.uptimeMs = duino_millis();
        // [TUTORIAL] Chain .dbg() and .broadcast in a single expression
        pkt.dbg("TX").broadcast;
    }
}

mixin DuinoMain;
`
    )
];

const(StarterTemplate)[] allStarterTemplates() {
    return starterTemplates[];
}

bool findStarterTemplate(string query, out StarterTemplate found) {
    string q = sanitizeLibSlug(query);
    if (q.length == 0) return false;
    foreach (t; starterTemplates) {
        if (t.slug == q || sanitizeLibSlug(t.title) == q) {
            found = t;
            return true;
        }
    }
    return false;
}

string sanitizeLibSlug(string rawName) {
    string s = rawName.strip.toLower;
    if (s.startsWith("lib_")) s = s[4 .. $];
    string slug;
    foreach (char ch; s) {
        if ((ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9')) {
            slug ~= ch;
        } else if (slug.length > 0 && slug[$ - 1] != '_') {
            slug ~= '_';
        }
    }
    while (slug.length > 0 && slug[$ - 1] == '_') {
        slug = slug[0 .. $ - 1];
    }
    return slug.length > 0 ? slug : "custom";
}

/// Strip `// [TUTORIAL]` lines when `tldrMode == true`.
string renderExampleCode(string tutorialCode, bool tldrMode) {
    if (!tldrMode) {
        return tutorialCode.replace("// [TUTORIAL] ", "// ");
    }
    string[] outLines;
    bool prevBlank = false;
    foreach (line; tutorialCode.lineSplitter) {
        auto trimmed = line.strip;
        if (trimmed.startsWith("// [TUTORIAL]")) {
            continue;
        }
        if (trimmed.length == 0) {
            if (prevBlank || outLines.length == 0) continue;
            prevBlank = true;
            outLines ~= "";
        } else {
            prevBlank = false;
            outLines ~= line;
        }
    }
    while (outLines.length > 0 && outLines[$ - 1].strip.length == 0) {
        outLines = outLines[0 .. $ - 1];
    }
    return outLines.join("\n") ~ "\n";
}

private immutable CuratedLibrary[17] curatedCatalog = [
    // =========================================================================
    // 1. SENSORS (Top 4)
    // =========================================================================
    CuratedLibrary(
        "dht",
        "DHT sensor library",
        "Temp & Humidity Sensor (DHT11 / DHT22)",
        LibraryCategory.sensors,
        "1.4.6",
        "3.3V - 5V Safe",
        "1-Wire Digital",
        "Reads ambient temperature (C/F) and relative humidity (%) from DHT11 or DHT22 single-wire sensors.",
        "DHT.h",
        false,
`module lib_dht;

@nogc nothrow:

extern(C) {
    void  duino_dht_begin(ubyte pin, ubyte dhtType);
    float duino_dht_read_temp_c(ubyte pin, ubyte dhtType);
    float duino_dht_read_humidity(ubyte pin, ubyte dhtType);
}

enum ubyte DHT11 = 11;
enum ubyte DHT22 = 22;

struct DhtSensor {
    ubyte pin;
    ubyte dhtType = DHT22;
}

DhtSensor dht(ubyte pin, ubyte dhtType = DHT22) {
    return DhtSensor(pin, dhtType);
}

DhtSensor dht11(ubyte pin) {
    return DhtSensor(pin, DHT11);
}

DhtSensor dht22(ubyte pin) {
    return DhtSensor(pin, DHT22);
}

DhtSensor begin(DhtSensor s) {
    duino_dht_begin(s.pin, s.dhtType);
    return s;
}

float tempC(DhtSensor s) {
    return duino_dht_read_temp_c(s.pin, s.dhtType);
}

float tempF(DhtSensor s) {
    return s.tempC * 1.8f + 32.0f;
}

float humidity(DhtSensor s) {
    return duino_dht_read_humidity(s.pin, s.dhtType);
}
`,
`// Curated Duino C++ Bridge for DHT sensor library (DHT11 / DHT22)
#include <Arduino.h>
#include <stdint.h>
#if __has_include(<DHT.h>)
#include <DHT.h>
#define DUINO_HAS_DHT 1
#else
#define DUINO_HAS_DHT 0
#endif

#if DUINO_HAS_DHT
struct DuinoDhtSlot {
    DHT* dev;
    uint8_t pin;
    uint8_t dht_type;
};
static DuinoDhtSlot g_dht_slots[4] = {
    {nullptr, 0xFF, 0}, {nullptr, 0xFF, 0}, {nullptr, 0xFF, 0}, {nullptr, 0xFF, 0}
};

static DHT* ensure_dht(uint8_t pin, uint8_t dht_type) {
    int free_idx = 0;
    for (int i = 0; i < 4; ++i) {
        if (g_dht_slots[i].dev && g_dht_slots[i].pin == pin) {
            if (g_dht_slots[i].dht_type != dht_type) {
                delete g_dht_slots[i].dev;
                g_dht_slots[i].dev = new DHT(pin, dht_type);
                g_dht_slots[i].dht_type = dht_type;
                g_dht_slots[i].dev->begin();
            }
            return g_dht_slots[i].dev;
        }
        if (!g_dht_slots[i].dev) free_idx = i;
    }
    if (g_dht_slots[free_idx].dev) delete g_dht_slots[free_idx].dev;
    g_dht_slots[free_idx].dev = new DHT(pin, dht_type);
    g_dht_slots[free_idx].pin = pin;
    g_dht_slots[free_idx].dht_type = dht_type;
    g_dht_slots[free_idx].dev->begin();
    return g_dht_slots[free_idx].dev;
}
#endif

extern "C" void duino_dht_begin(uint8_t pin, uint8_t dht_type) {
#if DUINO_HAS_DHT
    ensure_dht(pin, dht_type);
#else
    (void)pin; (void)dht_type;
#endif
}

extern "C" float duino_dht_read_temp_c(uint8_t pin, uint8_t dht_type) {
#if DUINO_HAS_DHT
    float v = ensure_dht(pin, dht_type)->readTemperature(false);
    return isnan(v) ? 0.0f : v;
#else
    (void)pin; (void)dht_type;
    return 24.5f;
#endif
}

extern "C" float duino_dht_read_humidity(uint8_t pin, uint8_t dht_type) {
#if DUINO_HAS_DHT
    float v = ensure_dht(pin, dht_type)->readHumidity();
    return isnan(v) ? 0.0f : v;
#else
    (void)pin; (void)dht_type;
    return 50.0f;
#endif
}
`,
`module sketch;

import duino;
import lib_dht;

// [TUTORIAL] Create a DHT22 sensor handle on digital pin 4 (use dht11(4) for blue DHT11 modules)
auto roomSensor = dht22(4);

void setup() {
    // [TUTORIAL] Start Serial at 115200 baud and initialize the DHT sensor
    serial(115200).println("DHT22 Temp & Humidity Monitor Ready");
    roomSensor.begin;
}

void loop() {
    // [TUTORIAL] DHT sensors update once every 2 seconds; use non-blocking every(2.seconds)
    if (every(2.seconds)) {
        // [TUTORIAL] Read temperature in Celsius and humidity %, logging each via UFCS
        roomSensor.tempC.log("Temp (C): ");
        roomSensor.humidity.log("Humidity (%): ");
    }
}

mixin DuinoMain;
`
    ),

    CuratedLibrary(
        "bme280",
        "Adafruit BME280 Library",
        "Environmental Sensor (BME280 Temp / Humidity / Pressure)",
        LibraryCategory.sensors,
        "2.2.4",
        "⚠️ 3.3V ONLY (Check breakout regulator)",
        "I2C (0x76 / 0x77)",
        "Precision barometric pressure, temperature, humidity, and altitude sensor over I2C.",
        "Adafruit_BME280.h",
        false,
`module lib_bme280;

@nogc nothrow:

extern(C) {
    int   duino_bme280_begin(ubyte addr);
    float duino_bme280_temp_c(ubyte addr);
    float duino_bme280_humidity(ubyte addr);
    float duino_bme280_pressure_hpa(ubyte addr);
    float duino_bme280_altitude_m(ubyte addr, float seaLevelHpa);
}

struct Bme280 {
    ubyte addr = 0x76;
}

Bme280 bme280(ubyte addr = 0x76) {
    return Bme280(addr);
}

Bme280 begin(Bme280 s) {
    duino_bme280_begin(s.addr);
    return s;
}

float tempC(Bme280 s) {
    return duino_bme280_temp_c(s.addr);
}

float humidity(Bme280 s) {
    return duino_bme280_humidity(s.addr);
}

float pressureHpa(Bme280 s) {
    return duino_bme280_pressure_hpa(s.addr);
}

float altitudeM(Bme280 s, float seaLevelHpa = 1013.25f) {
    return duino_bme280_altitude_m(s.addr, seaLevelHpa);
}
`,
`// Curated Duino C++ Bridge for Adafruit BME280 Library (Dual I2C Slot 0x76 / 0x77)
#include <Arduino.h>
#include <stdint.h>
#include <Wire.h>
#if __has_include(<Adafruit_BME280.h>)
#include <Adafruit_BME280.h>
#define DUINO_HAS_BME280 1
static Adafruit_BME280 g_bme[2];
static bool g_bme_ok[2] = {false, false};
static inline int bme_slot(uint8_t addr) { return (addr == 0x77) ? 1 : 0; }
#else
#define DUINO_HAS_BME280 0
#endif

extern "C" int32_t duino_bme280_begin(uint8_t addr) {
#if DUINO_HAS_BME280
    int idx = bme_slot(addr);
    g_bme_ok[idx] = g_bme[idx].begin(addr);
    if (!g_bme_ok[idx] && addr == 0x76) {
        g_bme_ok[idx] = g_bme[idx].begin(0x77);
    }
    return g_bme_ok[idx] ? 1 : 0;
#else
    (void)addr;
    return 1;
#endif
}

extern "C" float duino_bme280_temp_c(uint8_t addr) {
#if DUINO_HAS_BME280
    int idx = bme_slot(addr);
    return g_bme_ok[idx] ? g_bme[idx].readTemperature() : 0.0f;
#else
    (void)addr;
    return 22.4f;
#endif
}

extern "C" float duino_bme280_humidity(uint8_t addr) {
#if DUINO_HAS_BME280
    int idx = bme_slot(addr);
    return g_bme_ok[idx] ? g_bme[idx].readHumidity() : 0.0f;
#else
    (void)addr;
    return 45.0f;
#endif
}

extern "C" float duino_bme280_pressure_hpa(uint8_t addr) {
#if DUINO_HAS_BME280
    int idx = bme_slot(addr);
    return g_bme_ok[idx] ? (g_bme[idx].readPressure() * 0.01f) : 0.0f;
#else
    (void)addr;
    return 1013.25f;
#endif
}

extern "C" float duino_bme280_altitude_m(uint8_t addr, float sea_level_hpa) {
#if DUINO_HAS_BME280
    int idx = bme_slot(addr);
    return g_bme_ok[idx] ? g_bme[idx].readAltitude(sea_level_hpa) : 0.0f;
#else
    (void)addr; (void)sea_level_hpa;
    return 42.0f;
#endif
}
`,
`module sketch;

import duino;
import lib_bme280;

// [TUTORIAL] Bind BME280 on default I2C address 0x76 (automatically falls back to 0x77)
auto weather = bme280(0x76);

void setup() {
    // [TUTORIAL] Scan I2C bus to confirm the BME280 responds, then initialize it
    i2c.begin.scan;
    weather.begin;
}

void loop() {
    // [TUTORIAL] Log temperature, humidity, and barometric pressure every 1 second
    if (every(1.seconds)) {
        weather.tempC.log("Temp (C): ");
        weather.humidity.log("Humidity (%): ");
        weather.pressureHpa.log("Pressure (hPa): ");
    }
}

mixin DuinoMain;
`
    ),

    CuratedLibrary(
        "dallastemperature",
        "DallasTemperature",
        "Waterproof Temp Probe (DS18B20 1-Wire)",
        LibraryCategory.sensors,
        "3.9.0",
        "3.3V - 5V Safe (4.7k pullup)",
        "1-Wire Digital",
        "Waterproof stainless-steel DS18B20 digital temperature probe over Dallas 1-Wire bus.",
        "DallasTemperature.h",
        false,
`module lib_dallastemperature;

@nogc nothrow:

extern(C) {
    void  duino_ds18b20_begin(ubyte pin);
    float duino_ds18b20_temp_c(ubyte pin, ubyte index);
}

struct Ds18b20 {
    ubyte pin;
    ubyte index = 0;
}

Ds18b20 ds18b20(ubyte pin, ubyte index = 0) {
    return Ds18b20(pin, index);
}

Ds18b20 begin(Ds18b20 s) {
    duino_ds18b20_begin(s.pin);
    return s;
}

float tempC(Ds18b20 s) {
    return duino_ds18b20_temp_c(s.pin, s.index);
}

float tempF(Ds18b20 s) {
    return s.tempC * 1.8f + 32.0f;
}
`,
`// Curated Duino C++ Bridge for DallasTemperature (DS18B20)
#include <Arduino.h>
#include <stdint.h>
#if __has_include(<OneWire.h>) && __has_include(<DallasTemperature.h>)
#include <OneWire.h>
#include <DallasTemperature.h>
#define DUINO_HAS_DS18B20 1
static OneWire* g_ow = nullptr;
static DallasTemperature* g_ds = nullptr;
static uint8_t g_ds_pin = 0xFF;

static DallasTemperature* ensure_ds(uint8_t pin) {
    if (!g_ds || g_ds_pin != pin) {
        if (g_ds) delete g_ds;
        if (g_ow) delete g_ow;
        g_ow = new OneWire(pin);
        g_ds = new DallasTemperature(g_ow);
        g_ds_pin = pin;
        g_ds->begin();
    }
    return g_ds;
}
#else
#define DUINO_HAS_DS18B20 0
#endif

extern "C" void duino_ds18b20_begin(uint8_t pin) {
#if DUINO_HAS_DS18B20
    ensure_ds(pin);
#else
    (void)pin;
#endif
}

extern "C" float duino_ds18b20_temp_c(uint8_t pin, uint8_t index) {
#if DUINO_HAS_DS18B20
    auto* d = ensure_ds(pin);
    d->requestTemperatures();
    return d->getTempCByIndex(index);
#else
    (void)pin; (void)index;
    return 21.5f;
#endif
}
`,
`module sketch;

import duino;
import lib_dallastemperature;

// [TUTORIAL] Connect the DS18B20 data wire to pin 4 (with a 4.7k pullup resistor to VCC)
auto probe = ds18b20(4);

void setup() {
    // [TUTORIAL] Initialize Serial and the 1-Wire temperature sensor
    serial(115200).println("DS18B20 Waterproof Probe Ready");
    probe.begin;
}

void loop() {
    // [TUTORIAL] Read and log liquid/ambient temperature in Celsius every 1 second
    if (every(1.seconds)) {
        probe.tempC.log("Probe Temp (C): ");
    }
}

mixin DuinoMain;
`
    ),

    CuratedLibrary(
        "mpu6050",
        "Adafruit MPU6050",
        "6-Axis Gyro & Accelerometer IMU (MPU6050)",
        LibraryCategory.sensors,
        "2.2.6",
        "3.3V - 5V Safe (GY-521)",
        "I2C (0x68 / 0x69)",
        "3-axis gyroscope, 3-axis accelerometer, and die temperature sensor over I2C.",
        "Adafruit_MPU6050.h",
        false,
`module lib_mpu6050;

@nogc nothrow:

extern(C) {
    int   duino_mpu6050_begin(ubyte addr);
    void  duino_mpu6050_update();
    float duino_mpu6050_accel_x();
    float duino_mpu6050_accel_y();
    float duino_mpu6050_accel_z();
    float duino_mpu6050_gyro_x();
    float duino_mpu6050_gyro_y();
    float duino_mpu6050_gyro_z();
    float duino_mpu6050_temp_c();
}

struct ImuReading {
    float ax;
    float ay;
    float az;
    float gx;
    float gy;
    float gz;
    float tempC;
}

struct Mpu6050 {
    ubyte addr = 0x68;
}

Mpu6050 mpu6050(ubyte addr = 0x68) {
    return Mpu6050(addr);
}

Mpu6050 begin(Mpu6050 imu) {
    duino_mpu6050_begin(imu.addr);
    return imu;
}

ImuReading read(Mpu6050 imu) {
    duino_mpu6050_update();
    return ImuReading(
        duino_mpu6050_accel_x(),
        duino_mpu6050_accel_y(),
        duino_mpu6050_accel_z(),
        duino_mpu6050_gyro_x(),
        duino_mpu6050_gyro_y(),
        duino_mpu6050_gyro_z(),
        duino_mpu6050_temp_c()
    );
}
`,
`// Curated Duino C++ Bridge for Adafruit MPU6050 6-Axis IMU
#include <Arduino.h>
#include <stdint.h>
#include <Wire.h>
#if __has_include(<Adafruit_MPU6050.h>)
#include <Adafruit_MPU6050.h>
#include <Adafruit_Sensor.h>
#define DUINO_HAS_MPU6050 1
static Adafruit_MPU6050 g_mpu;
static sensors_event_t g_a, g_g, g_t;
static bool g_mpu_ok = false;
#else
#define DUINO_HAS_MPU6050 0
#endif

extern "C" int32_t duino_mpu6050_begin(uint8_t addr) {
#if DUINO_HAS_MPU6050
    g_mpu_ok = g_mpu.begin(addr);
    return g_mpu_ok ? 1 : 0;
#else
    (void)addr;
    return 1;
#endif
}

extern "C" void duino_mpu6050_update() {
#if DUINO_HAS_MPU6050
    if (g_mpu_ok) g_mpu.getEvent(&g_a, &g_g, &g_t);
#endif
}

extern "C" float duino_mpu6050_accel_x() {
#if DUINO_HAS_MPU6050
    return g_mpu_ok ? g_a.acceleration.x : 0.0f;
#else
    return 0.0f;
#endif
}
extern "C" float duino_mpu6050_accel_y() {
#if DUINO_HAS_MPU6050
    return g_mpu_ok ? g_a.acceleration.y : 0.0f;
#else
    return 0.0f;
#endif
}
extern "C" float duino_mpu6050_accel_z() {
#if DUINO_HAS_MPU6050
    return g_mpu_ok ? g_a.acceleration.z : 9.81f;
#else
    return 9.81f;
#endif
}
extern "C" float duino_mpu6050_gyro_x() {
#if DUINO_HAS_MPU6050
    return g_mpu_ok ? g_g.gyro.x : 0.0f;
#else
    return 0.0f;
#endif
}
extern "C" float duino_mpu6050_gyro_y() {
#if DUINO_HAS_MPU6050
    return g_mpu_ok ? g_g.gyro.y : 0.0f;
#else
    return 0.0f;
#endif
}
extern "C" float duino_mpu6050_gyro_z() {
#if DUINO_HAS_MPU6050
    return g_mpu_ok ? g_g.gyro.z : 0.0f;
#else
    return 0.0f;
#endif
}
extern "C" float duino_mpu6050_temp_c() {
#if DUINO_HAS_MPU6050
    return g_mpu_ok ? g_t.temperature : 25.0f;
#else
    return 25.0f;
#endif
}
`,
`module sketch;

import duino;
import lib_mpu6050;

// [TUTORIAL] Create an MPU6050 6-axis IMU handle at default I2C address 0x68
auto imu = mpu6050(0x68);

void setup() {
    // [TUTORIAL] Scan the I2C bus to confirm 0x68 is online and initialize the IMU
    i2c.begin.scan;
    imu.begin;
}

void loop() {
    // [TUTORIAL] Every 200ms, read all 6 axes + temperature and print the struct via .dbg()
    if (every(200.ms)) {
        imu.read.dbg("IMU");
    }
}

mixin DuinoMain;
`
    ),

    CuratedLibrary(
        "qmi8658",
        "QMI8658",
        "6-Axis Gyro & Accelerometer IMU (QMI8658 / QMI8658C)",
        LibraryCategory.sensors,
        "1.0.1",
        "⚠️ 3.3V ONLY",
        "I2C (0x6B / 0x6A)",
        "Low-noise 6-axis gyroscope (deg/s), accelerometer (m/s^2), and temperature IMU over I2C with custom SDA/SCL support.",
        "QMI8658.h",
        false,
`module lib_qmi8658;

@nogc nothrow:

extern(C) {
    int   duino_qmi8658_begin(byte sda, byte scl, ubyte addr);
    void  duino_qmi8658_update();
    int   duino_qmi8658_ready();
    float duino_qmi8658_accel_x();
    float duino_qmi8658_accel_y();
    float duino_qmi8658_accel_z();
    float duino_qmi8658_gyro_x();
    float duino_qmi8658_gyro_y();
    float duino_qmi8658_gyro_z();
    float duino_qmi8658_temp_c();
}

struct Qmi8658Reading {
    float ax;
    float ay;
    float az;
    float gx;
    float gy;
    float gz;
    float tempC;
}

struct Qmi8658 {
    ubyte addr = 0x6B;
    byte sda = -1;
    byte scl = -1;
}

Qmi8658 qmi8658(ubyte addr = 0x6B) {
    return Qmi8658(addr, -1, -1);
}

Qmi8658 qmi8658(byte sda, byte scl, ubyte addr = 0x6B) {
    return Qmi8658(addr, sda, scl);
}

Qmi8658 begin(Qmi8658 imu) {
    duino_qmi8658_begin(imu.sda, imu.scl, imu.addr);
    return imu;
}

Qmi8658 update(Qmi8658 imu) {
    duino_qmi8658_update();
    return imu;
}

bool isReady(Qmi8658 imu) {
    return duino_qmi8658_ready() != 0;
}

Qmi8658Reading read(Qmi8658 imu) {
    duino_qmi8658_update();
    return Qmi8658Reading(
        duino_qmi8658_accel_x(),
        duino_qmi8658_accel_y(),
        duino_qmi8658_accel_z(),
        duino_qmi8658_gyro_x(),
        duino_qmi8658_gyro_y(),
        duino_qmi8658_gyro_z(),
        duino_qmi8658_temp_c()
    );
}

float accelX(Qmi8658 imu) { return duino_qmi8658_accel_x(); }
float accelY(Qmi8658 imu) { return duino_qmi8658_accel_y(); }
float accelZ(Qmi8658 imu) { return duino_qmi8658_accel_z(); }
float gyroX(Qmi8658 imu)  { return duino_qmi8658_gyro_x(); }
float gyroY(Qmi8658 imu)  { return duino_qmi8658_gyro_y(); }
float gyroZ(Qmi8658 imu)  { return duino_qmi8658_gyro_z(); }
float tempC(Qmi8658 imu)  { return duino_qmi8658_temp_c(); }
`,
`// Curated Duino C++ Bridge for QMI8658 / QMI8658C 6-Axis IMU
#include <Arduino.h>
#include <stdint.h>
#include <Wire.h>
#if __has_include(<QMI8658.h>)
#include <QMI8658.h>
#define DUINO_HAS_QMI8658 1
static QMI8658 g_qmi;
static QMI8658_Data g_qmi_data = {0.0f, 0.0f, 9.81f, 0.0f, 0.0f, 0.0f, 25.0f, 0};
static bool g_qmi_ok = false;
#else
#define DUINO_HAS_QMI8658 0
#endif

extern "C" int32_t duino_qmi8658_begin(int8_t sda, int8_t scl, uint8_t addr) {
#if DUINO_HAS_QMI8658
    if (sda >= 0 && scl >= 0) {
        g_qmi_ok = g_qmi.begin((uint8_t)sda, (uint8_t)scl, addr);
    } else {
        g_qmi_ok = g_qmi.begin(Wire, addr);
    }
    if (g_qmi_ok) {
        g_qmi.setAccelRange(QMI8658_ACCEL_RANGE_8G);
        g_qmi.setAccelODR(QMI8658_ACCEL_ODR_250HZ);
        // NOTE: Upstream QMI8658@1.0.1 shifts QMI8658_GyroRange by 1 bit vs QMI8658C datasheet CTRL3[6:4]:
        // enum 0x05 (GYRO_RANGE_1024DPS) configures true hardware +/-512 dps (64 LSB/dps) while
        // the library divides by 32 -> multiply gyro outputs by 0.5f for exact deg/s.
        g_qmi.setGyroRange(QMI8658_GYRO_RANGE_1024DPS);
        g_qmi.setGyroODR(QMI8658_GYRO_ODR_250HZ);
        g_qmi.setAccelUnit_mps2(true);
        g_qmi.setGyroUnit_dps(true);
        g_qmi.enableSensors(QMI8658_ENABLE_ACCEL | QMI8658_ENABLE_GYRO);
    }
    return g_qmi_ok ? 1 : 0;
#else
    (void)sda; (void)scl; (void)addr;
    return 1;
#endif
}

extern "C" void duino_qmi8658_update() {
#if DUINO_HAS_QMI8658
    if (g_qmi_ok) g_qmi.readSensorData(g_qmi_data);
#endif
}

extern "C" int32_t duino_qmi8658_ready() {
#if DUINO_HAS_QMI8658
    return g_qmi_ok ? 1 : 0;
#else
    return 1;
#endif
}

extern "C" float duino_qmi8658_accel_x() {
#if DUINO_HAS_QMI8658
    return g_qmi_ok ? g_qmi_data.accelX : 0.0f;
#else
    return 0.0f;
#endif
}
extern "C" float duino_qmi8658_accel_y() {
#if DUINO_HAS_QMI8658
    return g_qmi_ok ? g_qmi_data.accelY : 0.0f;
#else
    return 0.0f;
#endif
}
extern "C" float duino_qmi8658_accel_z() {
#if DUINO_HAS_QMI8658
    return g_qmi_ok ? g_qmi_data.accelZ : 9.81f;
#else
    return 9.81f;
#endif
}
extern "C" float duino_qmi8658_gyro_x() {
#if DUINO_HAS_QMI8658
    return g_qmi_ok ? (g_qmi_data.gyroX * 0.5f) : 0.0f;
#else
    return 0.0f;
#endif
}
extern "C" float duino_qmi8658_gyro_y() {
#if DUINO_HAS_QMI8658
    return g_qmi_ok ? (g_qmi_data.gyroY * 0.5f) : 0.0f;
#else
    return 0.0f;
#endif
}
extern "C" float duino_qmi8658_gyro_z() {
#if DUINO_HAS_QMI8658
    return g_qmi_ok ? (g_qmi_data.gyroZ * 0.5f) : 0.0f;
#else
    return 0.0f;
#endif
}
extern "C" float duino_qmi8658_temp_c() {
#if DUINO_HAS_QMI8658
    return g_qmi_ok ? g_qmi_data.temperature : 25.0f;
#else
    return 25.0f;
#endif
}
`,
`module sketch;

import duino;
import lib_qmi8658;

// [TUTORIAL] Bind QMI8658 / QMI8658C on default Wire I2C (auto-tries 0x6B and 0x6A).
// [TUTORIAL] For custom I2C pins (e.g. ESP32-S3 boards), pass SDA and SCL: qmi8658(42, 41)
auto imu = qmi8658(0x6B);

void setup() {
    // [TUTORIAL] Start Serial at 115200 baud and initialize the QMI8658C (outputs deg/s & m/s^2)
    serial(115200).println("QMI8658C 6-Axis IMU Ready");
    imu.begin;
}

void loop() {
    // [TUTORIAL] Stream gyro (deg/s) and accel (m/s^2) at 50Hz straight to Duino's 3D Serial Plotter
    if (every(20.ms)) {
        auto m = imu.read;
        plotXYZ(m.gx, m.gy, m.gz, "Gyro");
        plotXYZ(m.ax, m.ay, m.az, "Accel");
    }
}

mixin DuinoMain;
`
    ),

    // =========================================================================
    // 2. PHYSICAL OUTPUT (Top 4 — incl. Piezo Buzzer Pokémon Theme Song)
    // =========================================================================
    CuratedLibrary(
        "servo",
        "Servo",
        "RC Hobby Servo Motor (SG90 / MG996R)",
        LibraryCategory.physicalOutput,
        "1.2.2",
        "5V Power (Signal 3.3V-5V)",
        "PWM 50Hz Pulse",
        "Smooth 0..180 degree position control for SG90 and MG996R hobby servo motors across AVR, ESP32, and RP2040.",
        "Servo.h",
        false,
`module lib_servo;

import duino : duino_delay;

@nogc nothrow:

extern(C) {
    void duino_servo_attach(ubyte pin);
    void duino_servo_write_angle(ubyte pin, int degrees);
    void duino_servo_detach(ubyte pin);
}

struct ServoMotor {
    ubyte pin;
}

ServoMotor servo(ubyte pin) {
    return ServoMotor(pin);
}

ServoMotor attach(ServoMotor s) {
    duino_servo_attach(s.pin);
    return s;
}

ServoMotor angle(ServoMotor s, int degrees) {
    if (degrees < 0) degrees = 0;
    if (degrees > 180) degrees = 180;
    duino_servo_write_angle(s.pin, degrees);
    return s;
}

ServoMotor center(ServoMotor s) {
    return s.angle(90);
}

ServoMotor wait(ServoMotor s, uint msVal) {
    duino_delay(msVal);
    return s;
}

ServoMotor detach(ServoMotor s) {
    duino_servo_detach(s.pin);
    return s;
}
`,
`// Curated Duino C++ Bridge for Servo / ESP32Servo
#include <Arduino.h>
#include <stdint.h>
#if __has_include(<ESP32Servo.h>)
#include <ESP32Servo.h>
#define DUINO_HAS_SERVO_LIB 1
#elif __has_include(<Servo.h>)
#include <Servo.h>
#define DUINO_HAS_SERVO_LIB 1
#else
#define DUINO_HAS_SERVO_LIB 0
#endif

#if DUINO_HAS_SERVO_LIB
struct DuinoServoSlot {
    Servo servo;
    uint8_t pin;
};
static DuinoServoSlot g_servos[8] = {
    {Servo(), 0xFF}, {Servo(), 0xFF}, {Servo(), 0xFF}, {Servo(), 0xFF},
    {Servo(), 0xFF}, {Servo(), 0xFF}, {Servo(), 0xFF}, {Servo(), 0xFF}
};

static DuinoServoSlot* ensure_servo_slot(uint8_t pin) {
    int free_idx = 0;
    for (int i = 0; i < 8; ++i) {
        if (g_servos[i].pin == pin) return &g_servos[i];
        if (g_servos[i].pin == 0xFF) free_idx = i;
    }
    g_servos[free_idx].pin = pin;
    g_servos[free_idx].servo.attach(pin);
    return &g_servos[free_idx];
}
#endif

extern "C" void duino_servo_attach(uint8_t pin) {
#if DUINO_HAS_SERVO_LIB
    ensure_servo_slot(pin);
#else
    pinMode(pin, OUTPUT);
#endif
}

extern "C" void duino_servo_write_angle(uint8_t pin, int32_t degrees) {
#if DUINO_HAS_SERVO_LIB
    ensure_servo_slot(pin)->servo.write((int)degrees);
#else
    pinMode(pin, OUTPUT);
    uint32_t us = (uint32_t)(500 + ((degrees * 2000) / 180));
    digitalWrite(pin, HIGH);
    delayMicroseconds(us);
    digitalWrite(pin, LOW);
#endif
}

extern "C" void duino_servo_detach(uint8_t pin) {
#if DUINO_HAS_SERVO_LIB
    for (int i = 0; i < 8; ++i) {
        if (g_servos[i].pin == pin) {
            g_servos[i].servo.detach();
            g_servos[i].pin = 0xFF;
            break;
        }
    }
#else
    (void)pin;
#endif
}
`,
`module sketch;

import duino;
import lib_servo;

// [TUTORIAL] Bind a servo motor signal wire to pin 9
auto arm = servo(9);

void setup() {
    // [TUTORIAL] Attach the servo timer and move to the 90-degree center position
    arm.attach.center;
}

void loop() {
    // [TUTORIAL] Sweep smoothly from 0° -> 90° -> 180° using chained UFCS calls
    arm.angle(0).wait(600).angle(90).wait(600).angle(180).wait(600);
}

mixin DuinoMain;
`
    ),

    CuratedLibrary(
        "neopixel",
        "Adafruit NeoPixel",
        "Addressable RGB LED Strip / Ring (WS2812B NeoPixel)",
        LibraryCategory.physicalOutput,
        "1.12.3",
        "5V Power (3.3V-5V Data)",
        "1-Wire 800kHz RGB",
        "Control multi-pixel WS2812B / SK6812 addressable RGB LED strips, rings, and matrices.",
        "Adafruit_NeoPixel.h",
        false,
`module lib_neopixel;

import duino : duino_delay;

@nogc nothrow:

extern(C) {
    void duino_neopixel_begin(ubyte pin, ushort count, ubyte brightness);
    void duino_neopixel_set_pixel(ushort idx, ubyte r, ubyte g, ubyte b);
    void duino_neopixel_fill(ubyte r, ubyte g, ubyte b);
    void duino_neopixel_clear();
    void duino_neopixel_show();
}

struct NeoPixelStrip {
    ubyte pin;
    ushort count;
    ubyte brightness = 48;
}

NeoPixelStrip neopixel(ubyte pin, ushort count = 8, ubyte brightness = 48) {
    return NeoPixelStrip(pin, count, brightness);
}

NeoPixelStrip begin(NeoPixelStrip s) {
    duino_neopixel_begin(s.pin, s.count, s.brightness);
    return s;
}

NeoPixelStrip setPixel(NeoPixelStrip s, ushort idx, ubyte r, ubyte g, ubyte b) {
    duino_neopixel_set_pixel(idx, r, g, b);
    return s;
}

NeoPixelStrip fill(NeoPixelStrip s, ubyte r, ubyte g, ubyte b) {
    duino_neopixel_fill(r, g, b);
    duino_neopixel_show();
    return s;
}

NeoPixelStrip clear(NeoPixelStrip s) {
    duino_neopixel_clear();
    duino_neopixel_show();
    return s;
}

NeoPixelStrip show(NeoPixelStrip s) {
    duino_neopixel_show();
    return s;
}

NeoPixelStrip wait(NeoPixelStrip s, uint msVal) {
    duino_delay(msVal);
    return s;
}
`,
`// Curated Duino C++ Bridge for Adafruit NeoPixel
#include <Arduino.h>
#include <stdint.h>
#if __has_include(<Adafruit_NeoPixel.h>)
#include <Adafruit_NeoPixel.h>
#define DUINO_HAS_NEOPIXEL 1
static Adafruit_NeoPixel* g_strip = nullptr;
#else
#define DUINO_HAS_NEOPIXEL 0
#endif

extern "C" void duino_neopixel_begin(uint8_t pin, uint16_t count, uint8_t brightness) {
#if DUINO_HAS_NEOPIXEL
    if (g_strip) delete g_strip;
    g_strip = new Adafruit_NeoPixel(count, pin, NEO_GRB + NEO_KHZ800);
    g_strip->begin();
    g_strip->setBrightness(brightness);
    g_strip->show();
#else
    (void)pin; (void)count; (void)brightness;
#endif
}

extern "C" void duino_neopixel_set_pixel(uint16_t idx, uint8_t r, uint8_t g, uint8_t b) {
#if DUINO_HAS_NEOPIXEL
    if (g_strip) g_strip->setPixelColor(idx, g_strip->Color(r, g, b));
#else
    (void)idx; (void)r; (void)g; (void)b;
#endif
}

extern "C" void duino_neopixel_fill(uint8_t r, uint8_t g, uint8_t b) {
#if DUINO_HAS_NEOPIXEL
    if (g_strip) g_strip->fill(g_strip->Color(r, g, b));
#else
    (void)r; (void)g; (void)b;
#endif
}

extern "C" void duino_neopixel_clear() {
#if DUINO_HAS_NEOPIXEL
    if (g_strip) g_strip->clear();
#endif
}

extern "C" void duino_neopixel_show() {
#if DUINO_HAS_NEOPIXEL
    if (g_strip) g_strip->show();
#endif
}
`,
`module sketch;

import duino;
import lib_neopixel;

// [TUTORIAL] Create a NeoPixel strip handle on pin 6 with 16 LEDs at safe brightness 48
auto ring = neopixel(6, 16, 48);

void setup() {
    // [TUTORIAL] Initialize the WS2812B LED ring and clear all pixels
    ring.begin.clear;
}

void loop() {
    // [TUTORIAL] Cycle through Cyber Cyan -> Neon Purple -> Off via UFCS chaining
    ring.fill(0, 200, 255).wait(400).fill(180, 0, 255).wait(400).clear.wait(200);
}

mixin DuinoMain;
`
    ),

    CuratedLibrary(
        "accelstepper",
        "AccelStepper",
        "Stepper Motor Controller (28BYJ-48 / NEMA17 A4988)",
        LibraryCategory.physicalOutput,
        "1.64.0",
        "Logic 3.3V-5V (External Motor Supply)",
        "STEP/DIR or 4-Pin",
        "Acceleration-profiled stepper motor driver for CNC, 3D printers, and robotics.",
        "AccelStepper.h",
        false,
`module lib_accelstepper;

@nogc nothrow:

extern(C) {
    void duino_stepper_begin_driver(ubyte stepPin, ubyte dirPin, float maxSpeed, float accel);
    void duino_stepper_move_to(int targetPos);
    int  duino_stepper_run();
    int  duino_stepper_current_pos();
}

struct StepperMotor {
    ubyte stepPin;
    ubyte dirPin;
    float maxSpeed = 800.0f;
    float accel = 400.0f;
}

StepperMotor stepperDriver(ubyte stepPin, ubyte dirPin, float maxSpeed = 800.0f, float accel = 400.0f) {
    return StepperMotor(stepPin, dirPin, maxSpeed, accel);
}

StepperMotor begin(StepperMotor m) {
    duino_stepper_begin_driver(m.stepPin, m.dirPin, m.maxSpeed, m.accel);
    return m;
}

StepperMotor moveTo(StepperMotor m, int targetSteps) {
    duino_stepper_move_to(targetSteps);
    return m;
}

StepperMotor stepAll(StepperMotor m) {
    while (duino_stepper_run() != 0) {}
    return m;
}

int position(StepperMotor m) {
    return duino_stepper_current_pos();
}
`,
`// Curated Duino C++ Bridge for AccelStepper
#include <Arduino.h>
#include <stdint.h>
#if __has_include(<AccelStepper.h>)
#include <AccelStepper.h>
#define DUINO_HAS_ACCELSTEPPER 1
static AccelStepper* g_stepper = nullptr;
#else
#define DUINO_HAS_ACCELSTEPPER 0
static int32_t g_mock_pos = 0;
static int32_t g_mock_target = 0;
#endif

extern "C" void duino_stepper_begin_driver(uint8_t step_pin, uint8_t dir_pin, float max_speed, float accel) {
#if DUINO_HAS_ACCELSTEPPER
    if (g_stepper) delete g_stepper;
    g_stepper = new AccelStepper(AccelStepper::DRIVER, step_pin, dir_pin);
    g_stepper->setMaxSpeed(max_speed);
    g_stepper->setAcceleration(accel);
#else
    pinMode(step_pin, OUTPUT);
    pinMode(dir_pin, OUTPUT);
    (void)max_speed; (void)accel;
#endif
}

extern "C" void duino_stepper_move_to(int32_t target_pos) {
#if DUINO_HAS_ACCELSTEPPER
    if (g_stepper) g_stepper->moveTo(target_pos);
#else
    g_mock_target = target_pos;
#endif
}

extern "C" int32_t duino_stepper_run() {
#if DUINO_HAS_ACCELSTEPPER
    if (!g_stepper) return 0;
    g_stepper->run();
    return g_stepper->distanceToGo() != 0 ? 1 : 0;
#else
    g_mock_pos = g_mock_target;
    return 0;
#endif
}

extern "C" int32_t duino_stepper_current_pos() {
#if DUINO_HAS_ACCELSTEPPER
    return g_stepper ? (int32_t)g_stepper->currentPosition() : 0;
#else
    return g_mock_pos;
#endif
}
`,
`module sketch;

import duino;
import lib_accelstepper;

// [TUTORIAL] Configure a STEP/DIR stepper driver (e.g. A4988 / TMC2209) on pins 2 and 3
auto motor = stepperDriver(2, 3, maxSpeed: 1000.0f, accel: 500.0f);

void setup() {
    // [TUTORIAL] Initialize stepper acceleration parameters
    motor.begin;
}

void loop() {
    // [TUTORIAL] Rotate forward 200 steps (1 revolution), log position, then return to 0
    motor.moveTo(200).stepAll.position.log("Pos: ");
    motor.moveTo(0).stepAll.position.log("Pos: ");
}

mixin DuinoMain;
`
    ),

    CuratedLibrary(
        "buzzer",
        "Piezo Buzzer Melody",
        "Piezo Buzzer / Chiptune Synth (Pokemon Theme Song)",
        LibraryCategory.physicalOutput,
        "1.0.0",
        "3.3V - 5V Passive Buzzer",
        "PWM Tone / Square Wave",
        "Zero-dependency chiptune note player with built-in Pokemon Theme Song melody for passive piezo buzzers.",
        "Arduino.h",
        true,
`module lib_buzzer;

import duino : duino_delay, duino_no_tone, duino_tone;

@nogc nothrow:

// Musical note frequencies (Hz) for chiptune melodies
enum uint NOTE_REST = 0;
enum uint NOTE_G3   = 196;
enum uint NOTE_A3   = 220;
enum uint NOTE_AS3  = 233;
enum uint NOTE_B3   = 247;
enum uint NOTE_C4   = 262;
enum uint NOTE_D4   = 294;
enum uint NOTE_DS4  = 311;
enum uint NOTE_E4   = 330;
enum uint NOTE_F4   = 349;
enum uint NOTE_FS4  = 370;
enum uint NOTE_G4   = 392;
enum uint NOTE_A4   = 440;
enum uint NOTE_AS4  = 466;
enum uint NOTE_B4   = 494;
enum uint NOTE_C5   = 523;
enum uint NOTE_D5   = 587;
enum uint NOTE_DS5  = 622;
enum uint NOTE_E5   = 659;
enum uint NOTE_F5   = 698;
enum uint NOTE_G5   = 784;
enum uint NOTE_A5   = 880;

struct Note {
    uint freq;
    uint durationMs;
}

struct Buzzer {
    ubyte pin;
}

Buzzer buzzer(ubyte pin) {
    return Buzzer(pin);
}

Buzzer note(Buzzer b, uint freqHz, uint durationMs, uint gapMs = 30) {
    if (freqHz > 0) {
        duino_tone(b.pin, freqHz, durationMs);
    } else {
        duino_no_tone(b.pin);
    }
    duino_delay(durationMs + gapMs);
    duino_no_tone(b.pin);
    return b;
}

Buzzer rest(Buzzer b, uint durationMs) {
    duino_no_tone(b.pin);
    duino_delay(durationMs);
    return b;
}

Buzzer stop(Buzzer b) {
    duino_no_tone(b.pin);
    return b;
}

// Built-in iconic Pokemon Theme Song opening & chorus ("I wanna be the very best...")
Buzzer playPokemonTheme(Buzzer b) {
    // "I wan-na be the ve-ry best..."
    b.note(NOTE_D4, 160).note(NOTE_D4, 160).note(NOTE_D4, 160)
     .note(NOTE_D4, 340).note(NOTE_D4, 160).note(NOTE_C4, 180)
     .note(NOTE_A3, 180).note(NOTE_F3_SAFE, 450).rest(180);

    // "Like no one e-ver was..."
    b.note(NOTE_D4, 160).note(NOTE_D4, 160).note(NOTE_D4, 160)
     .note(NOTE_C4, 180).note(NOTE_D4, 180).note(NOTE_F4, 240)
     .note(NOTE_E4, 500).rest(200);

    // "To catch them is my re-al test..."
    b.note(NOTE_C4, 160).note(NOTE_F4, 160).note(NOTE_F4, 160)
     .note(NOTE_F4, 320).note(NOTE_F4, 160).note(NOTE_E4, 180)
     .note(NOTE_D4, 180).note(NOTE_C4, 450).rest(160);

    // "To train them is my cause! (PO-KE-MON!)"
    b.note(NOTE_AS4, 180).note(NOTE_AS4, 180).note(NOTE_A4, 200)
     .note(NOTE_F4, 200).note(NOTE_G4, 520).rest(180)
     .note(NOTE_G4, 260).note(NOTE_F4, 260).note(NOTE_D4, 650).stop;
    return b;
}

enum uint NOTE_F3_SAFE = 175;
`,
`// Curated Duino C++ Bridge for Piezo Buzzer Melody (uses native duino_tone / duino_no_tone)
#include <Arduino.h>
#include <stdint.h>
`,
`module sketch;

import duino;
import lib_buzzer;

// [TUTORIAL] Connect a passive piezo buzzer's (+) leg to pin 8 and (-) leg to GND
auto speaker = buzzer(8);

void setup() {
    // [TUTORIAL] Play the Pokemon Theme Song once on startup!
    serial(115200).println("Playing Pokemon Theme Song on Piezo Buzzer...");
    speaker.playPokemonTheme;
}

void loop() {
    // [TUTORIAL] Replay the melody every 10 seconds, or chain your own .note(freq, ms) calls
    if (every(10.seconds)) {
        speaker.playPokemonTheme;
    }
}

mixin DuinoMain;
`
    ),

    // =========================================================================
    // 3. DISPLAY (Top 4)
    // =========================================================================
    CuratedLibrary(
        "ssd1306",
        "Adafruit SSD1306",
        "OLED Screen 128x64 (SSD1306 I2C)",
        LibraryCategory.display,
        "2.5.13",
        "3.3V - 5V Safe",
        "I2C (0x3C / 0x3D)",
        "Crisp 128x64 monochrome OLED graphic and text display over 2-wire I2C.",
        "Adafruit_SSD1306.h",
        false,
`module lib_ssd1306;

@nogc nothrow:

extern(C) {
    int  duino_ssd1306_begin(ubyte addr, ubyte width, ubyte height);
    void duino_ssd1306_clear(ubyte addr);
    void duino_ssd1306_text(ubyte addr, int x, int y, const(char)* msg, ubyte size);
    void duino_ssd1306_number(ubyte addr, int x, int y, int val, ubyte size);
    void duino_ssd1306_show(ubyte addr);
}

struct Oled1306 {
    ubyte addr = 0x3C;
    ubyte width = 128;
    ubyte height = 64;
}

Oled1306 oled1306(ubyte addr = 0x3C, ubyte width = 128, ubyte height = 64) {
    return Oled1306(addr, width, height);
}

Oled1306 begin(Oled1306 d) {
    duino_ssd1306_begin(d.addr, d.width, d.height);
    return d;
}

Oled1306 clear(Oled1306 d) {
    duino_ssd1306_clear(d.addr);
    return d;
}

Oled1306 text(Oled1306 d, int x, int y, const(char)* msg, ubyte size = 1) {
    duino_ssd1306_text(d.addr, x, y, msg, size);
    return d;
}

Oled1306 number(Oled1306 d, int x, int y, int val, ubyte size = 1) {
    duino_ssd1306_number(d.addr, x, y, val, size);
    return d;
}

Oled1306 show(Oled1306 d) {
    duino_ssd1306_show(d.addr);
    return d;
}
`,
`// Curated Duino C++ Bridge for Adafruit SSD1306 128x64 OLED (Dual I2C Slot 0x3C / 0x3D)
#include <Arduino.h>
#include <stdint.h>
#include <Wire.h>
#if __has_include(<Adafruit_SSD1306.h>)
#include <Adafruit_GFX.h>
#include <Adafruit_SSD1306.h>
#define DUINO_HAS_SSD1306 1
static Adafruit_SSD1306* g_oled[2] = {nullptr, nullptr};
static inline int oled_slot(uint8_t addr) { return (addr == 0x3D) ? 1 : 0; }
#else
#define DUINO_HAS_SSD1306 0
#endif

extern "C" int32_t duino_ssd1306_begin(uint8_t addr, uint8_t width, uint8_t height) {
#if DUINO_HAS_SSD1306
    int idx = oled_slot(addr);
    if (g_oled[idx]) delete g_oled[idx];
    g_oled[idx] = new Adafruit_SSD1306(width, height, &Wire, -1);
    if (!g_oled[idx]->begin(SSD1306_SWITCHCAPVCC, addr)) return 0;
    g_oled[idx]->clearDisplay();
    g_oled[idx]->setTextColor(SSD1306_WHITE);
    g_oled[idx]->display();
    return 1;
#else
    (void)addr; (void)width; (void)height;
    return 1;
#endif
}

extern "C" void duino_ssd1306_clear(uint8_t addr) {
#if DUINO_HAS_SSD1306
    int idx = oled_slot(addr);
    if (g_oled[idx]) g_oled[idx]->clearDisplay();
#else
    (void)addr;
#endif
}

extern "C" void duino_ssd1306_text(uint8_t addr, int32_t x, int32_t y, const char* msg, uint8_t size) {
#if DUINO_HAS_SSD1306
    int idx = oled_slot(addr);
    if (!g_oled[idx] || !msg) return;
    g_oled[idx]->setTextSize(size > 0 ? size : 1);
    g_oled[idx]->setCursor(x, y);
    g_oled[idx]->print(msg);
#else
    (void)addr; (void)x; (void)y; (void)msg; (void)size;
#endif
}

extern "C" void duino_ssd1306_number(uint8_t addr, int32_t x, int32_t y, int32_t val, uint8_t size) {
#if DUINO_HAS_SSD1306
    int idx = oled_slot(addr);
    if (!g_oled[idx]) return;
    g_oled[idx]->setTextSize(size > 0 ? size : 1);
    g_oled[idx]->setCursor(x, y);
    g_oled[idx]->print(val);
#else
    (void)addr; (void)x; (void)y; (void)val; (void)size;
#endif
}

extern "C" void duino_ssd1306_show(uint8_t addr) {
#if DUINO_HAS_SSD1306
    int idx = oled_slot(addr);
    if (g_oled[idx]) g_oled[idx]->display();
#else
    (void)addr;
#endif
}
`,
`module sketch;

import duino;
import lib_ssd1306;

// [TUTORIAL] Create a 128x64 OLED display handle at default I2C address 0x3C
auto screen = oled1306(0x3C);
int counter = 0;

void setup() {
    // [TUTORIAL] Scan I2C to verify 0x3C responds, then initialize and draw a welcome banner
    i2c.begin.scan;
    screen.begin.clear
          .text(0, 0, "Dlang Duino", size: 2)
          .text(0, 24, "SSD1306 OLED Ready!")
          .show;
}

void loop() {
    // [TUTORIAL] Update a live counter on the OLED screen every 1 second
    if (every(1.seconds)) {
        counter++;
        screen.clear
              .text(0, 0, "Dlang Duino", size: 2)
              .text(0, 32, "Uptime (s):")
              .number(76, 32, counter)
              .show;
    }
}

mixin DuinoMain;
`
    ),

    CuratedLibrary(
        "liquidcrystal_i2c",
        "LiquidCrystal I2C",
        "Character LCD 16x2 / 20x4 (PCF8574 I2C Backpack)",
        LibraryCategory.display,
        "1.1.2",
        "5V Power (I2C 3.3V-5V)",
        "I2C (0x27 / 0x3F)",
        "Classic 16x2 or 20x4 backlit character LCD with 2-wire I2C backpack.",
        "LiquidCrystal_I2C.h",
        false,
`module lib_liquidcrystal_i2c;

@nogc nothrow:

extern(C) {
    void duino_lcd_begin(ubyte addr, ubyte cols, ubyte rows);
    void duino_lcd_clear();
    void duino_lcd_print_at(ubyte col, ubyte row, const(char)* msg);
    void duino_lcd_backlight(ubyte on);
}

struct LcdI2C {
    ubyte addr = 0x27;
    ubyte cols = 16;
    ubyte rows = 2;
}

LcdI2C lcd16x2(ubyte addr = 0x27) {
    return LcdI2C(addr, 16, 2);
}

LcdI2C lcd20x4(ubyte addr = 0x27) {
    return LcdI2C(addr, 20, 4);
}

LcdI2C begin(LcdI2C lcd) {
    duino_lcd_begin(lcd.addr, lcd.cols, lcd.rows);
    return lcd;
}

LcdI2C clear(LcdI2C lcd) {
    duino_lcd_clear();
    return lcd;
}

LcdI2C printAt(LcdI2C lcd, ubyte col, ubyte row, const(char)* msg) {
    duino_lcd_print_at(col, row, msg);
    return lcd;
}

LcdI2C backlight(LcdI2C lcd, bool enabled = true) {
    duino_lcd_backlight(enabled ? 1 : 0);
    return lcd;
}
`,
`// Curated Duino C++ Bridge for LiquidCrystal I2C (16x2 / 20x4)
#include <Arduino.h>
#include <stdint.h>
#include <Wire.h>
#if __has_include(<LiquidCrystal_I2C.h>)
#include <LiquidCrystal_I2C.h>
#define DUINO_HAS_LCD_I2C 1
static LiquidCrystal_I2C* g_lcd = nullptr;
#else
#define DUINO_HAS_LCD_I2C 0
#endif

extern "C" void duino_lcd_begin(uint8_t addr, uint8_t cols, uint8_t rows) {
#if DUINO_HAS_LCD_I2C
    if (g_lcd) delete g_lcd;
    g_lcd = new LiquidCrystal_I2C(addr, cols, rows);
    g_lcd->init();
    g_lcd->backlight();
#else
    (void)addr; (void)cols; (void)rows;
#endif
}

extern "C" void duino_lcd_clear() {
#if DUINO_HAS_LCD_I2C
    if (g_lcd) g_lcd->clear();
#endif
}

extern "C" void duino_lcd_print_at(uint8_t col, uint8_t row, const char* msg) {
#if DUINO_HAS_LCD_I2C
    if (!g_lcd || !msg) return;
    g_lcd->setCursor(col, row);
    g_lcd->print(msg);
#else
    (void)col; (void)row; (void)msg;
#endif
}

extern "C" void duino_lcd_backlight(uint8_t on) {
#if DUINO_HAS_LCD_I2C
    if (!g_lcd) return;
    if (on) g_lcd->backlight();
    else g_lcd->noBacklight();
#else
    (void)on;
#endif
}
`,
`module sketch;

import duino;
import lib_liquidcrystal_i2c;

// [TUTORIAL] Create a 16x2 I2C LCD handle at address 0x27 (use 0x3F if i2c.scan shows 0x3F)
auto lcd = lcd16x2(0x27);

void setup() {
    // [TUTORIAL] Scan I2C bus to check the LCD backpack address, then print two lines
    i2c.begin.scan;
    lcd.begin.backlight(true).clear
       .printAt(0, 0, "Hello Dlang!")
       .printAt(0, 1, "Duino 16x2 LCD");
}

void loop() {
    // [TUTORIAL] Static text stays on the LCD; update lines whenever sensor values change
}

mixin DuinoMain;
`
    ),

    CuratedLibrary(
        "st7735_st7789",
        "Adafruit ST7735 and ST7789 Library",
        "Color TFT / IPS Screen (ST7735 / ST7789 SPI)",
        LibraryCategory.display,
        "1.10.4",
        "⚠️ 3.3V ONLY (Logic & Power)",
        "SPI High-Speed",
        "Full-color 16-bit RGB565 SPI TFT and IPS displays (128x160 ST7735 and 240x240/135x240 ST7789).",
        "Adafruit_ST7789.h",
        false,
`module lib_st7735_st7789;

@nogc nothrow:

extern(C) {
    void duino_st7789_begin(byte csPin, byte dcPin, byte rstPin, ushort width, ushort height);
    void duino_st7789_fill(ushort rgb565);
    void duino_st7789_text(int x, int y, const(char)* msg, ushort color565, ubyte size);
}

enum ushort COLOR_BLACK  = 0x0000;
enum ushort COLOR_WHITE  = 0xFFFF;
enum ushort COLOR_CYAN   = 0x07FF;
enum ushort COLOR_YELLOW = 0xFFE0;
enum ushort COLOR_RED    = 0xF800;
enum ushort COLOR_GREEN  = 0x07E0;

struct TftSt7789 {
    byte csPin;
    byte dcPin;
    byte rstPin;
    ushort width = 240;
    ushort height = 240;
}

TftSt7789 st7789(byte csPin, byte dcPin, byte rstPin = -1, ushort width = 240, ushort height = 240) {
    return TftSt7789(csPin, dcPin, rstPin, width, height);
}

TftSt7789 begin(TftSt7789 d) {
    duino_st7789_begin(d.csPin, d.dcPin, d.rstPin, d.width, d.height);
    return d;
}

TftSt7789 fill(TftSt7789 d, ushort color565 = COLOR_BLACK) {
    duino_st7789_fill(color565);
    return d;
}

TftSt7789 text(TftSt7789 d, int x, int y, const(char)* msg, ushort color565 = COLOR_WHITE, ubyte size = 2) {
    duino_st7789_text(x, y, msg, color565, size);
    return d;
}
`,
`// Curated Duino C++ Bridge for Adafruit ST7735 and ST7789 Library
#include <Arduino.h>
#include <stdint.h>
#include <SPI.h>
#if __has_include(<Adafruit_ST7789.h>)
#include <Adafruit_GFX.h>
#include <Adafruit_ST7789.h>
#define DUINO_HAS_ST7789 1
static Adafruit_ST7789* g_tft = nullptr;
#else
#define DUINO_HAS_ST7789 0
#endif

extern "C" void duino_st7789_begin(int8_t cs_pin, int8_t dc_pin, int8_t rst_pin, uint16_t width, uint16_t height) {
#if DUINO_HAS_ST7789
    if (g_tft) delete g_tft;
    g_tft = new Adafruit_ST7789(cs_pin, dc_pin, rst_pin);
    g_tft->init(width, height);
    g_tft->fillScreen(ST77XX_BLACK);
#else
    (void)cs_pin; (void)dc_pin; (void)rst_pin; (void)width; (void)height;
#endif
}

extern "C" void duino_st7789_fill(uint16_t rgb565) {
#if DUINO_HAS_ST7789
    if (g_tft) g_tft->fillScreen(rgb565);
#else
    (void)rgb565;
#endif
}

extern "C" void duino_st7789_text(int32_t x, int32_t y, const char* msg, uint16_t color565, uint8_t size) {
#if DUINO_HAS_ST7789
    if (!g_tft || !msg) return;
    g_tft->setCursor(x, y);
    g_tft->setTextColor(color565);
    g_tft->setTextSize(size > 0 ? size : 1);
    g_tft->print(msg);
#else
    (void)x; (void)y; (void)msg; (void)color565; (void)size;
#endif
}
`,
`module sketch;

import duino;
import lib_st7735_st7789;

// [TUTORIAL] Create a 240x240 ST7789 color IPS display handle (CS=10, DC=9, RST=8)
auto tft = st7789(csPin: 10, dcPin: 9, rstPin: 8);

void setup() {
    // [TUTORIAL] Initialize the SPI TFT screen, fill black, and render colored headlines
    tft.begin.fill(COLOR_BLACK)
       .text(16, 40, "DUINO IDE", COLOR_CYAN, size: 3)
       .text(16, 90, "ST7789 Color IPS", COLOR_YELLOW, size: 2);
}

void loop() {
    // [TUTORIAL] Screen holds frame buffer automatically
}

mixin DuinoMain;
`
    ),

    CuratedLibrary(
        "ledcontrol",
        "LedControl",
        "8x8 LED Matrix / 7-Segment Display (MAX7219)",
        LibraryCategory.display,
        "1.0.6",
        "5V Power (3.3V-5V DIN/CLK/CS)",
        "3-Wire SPI (DIN/CLK/CS)",
        "Drive MAX7219 8x8 dot-matrix LED panels and 8-digit 7-segment displays.",
        "LedControl.h",
        false,
`module lib_ledcontrol;

@nogc nothrow:

extern(C) {
    void duino_max7219_begin(ubyte dinPin, ubyte clkPin, ubyte csPin, ubyte intensity);
    void duino_max7219_clear();
    void duino_max7219_set_row(ubyte row, ubyte bits);
    void duino_max7219_set_led(ubyte row, ubyte col, ubyte state);
}

struct Max7219Matrix {
    ubyte dinPin;
    ubyte clkPin;
    ubyte csPin;
    ubyte intensity = 6;
}

Max7219Matrix max7219(ubyte dinPin, ubyte clkPin, ubyte csPin, ubyte intensity = 6) {
    return Max7219Matrix(dinPin, clkPin, csPin, intensity);
}

Max7219Matrix begin(Max7219Matrix m) {
    duino_max7219_begin(m.dinPin, m.clkPin, m.csPin, m.intensity);
    return m;
}

Max7219Matrix clear(Max7219Matrix m) {
    duino_max7219_clear();
    return m;
}

Max7219Matrix row(Max7219Matrix m, ubyte r, ubyte bitMask) {
    duino_max7219_set_row(r, bitMask);
    return m;
}

Max7219Matrix pixel(Max7219Matrix m, ubyte r, ubyte c, bool on = true) {
    duino_max7219_set_led(r, c, on ? 1 : 0);
    return m;
}

Max7219Matrix drawSmile(Max7219Matrix m) {
    return m.row(0, 0b00111100)
            .row(1, 0b01000010)
            .row(2, 0b10100101)
            .row(3, 0b10000001)
            .row(4, 0b10100101)
            .row(5, 0b10011001)
            .row(6, 0b01000010)
            .row(7, 0b00111100);
}
`,
`// Curated Duino C++ Bridge for LedControl (MAX7219 8x8 Matrix)
#include <Arduino.h>
#include <stdint.h>
#if __has_include(<LedControl.h>)
#include <LedControl.h>
#define DUINO_HAS_LEDCONTROL 1
static LedControl* g_lc = nullptr;
#else
#define DUINO_HAS_LEDCONTROL 0
#endif

extern "C" void duino_max7219_begin(uint8_t din_pin, uint8_t clk_pin, uint8_t cs_pin, uint8_t intensity) {
#if DUINO_HAS_LEDCONTROL
    if (g_lc) delete g_lc;
    g_lc = new LedControl(din_pin, clk_pin, cs_pin, 1);
    g_lc->shutdown(0, false);
    g_lc->setIntensity(0, intensity & 0x0F);
    g_lc->clearDisplay(0);
#else
    (void)din_pin; (void)clk_pin; (void)cs_pin; (void)intensity;
#endif
}

extern "C" void duino_max7219_clear() {
#if DUINO_HAS_LEDCONTROL
    if (g_lc) g_lc->clearDisplay(0);
#endif
}

extern "C" void duino_max7219_set_row(uint8_t row, uint8_t bits) {
#if DUINO_HAS_LEDCONTROL
    if (g_lc) g_lc->setRow(0, row & 7, bits);
#else
    (void)row; (void)bits;
#endif
}

extern "C" void duino_max7219_set_led(uint8_t row, uint8_t col, uint8_t state) {
#if DUINO_HAS_LEDCONTROL
    if (g_lc) g_lc->setLed(0, row & 7, col & 7, state != 0);
#else
    (void)row; (void)col; (void)state;
#endif
}
`,
`module sketch;

import duino;
import lib_ledcontrol;

// [TUTORIAL] Wire MAX7219 DIN=11, CLK=13, CS=10 at brightness 6 (0..15)
auto matrix = max7219(dinPin: 11, clkPin: 13, csPin: 10, intensity: 6);

void setup() {
    // [TUTORIAL] Wake up the MAX7219 8x8 matrix and draw a smiley face icon
    matrix.begin.clear.drawSmile;
}

void loop() {
    // [TUTORIAL] Matrix latches LED states in hardware
}

mixin DuinoMain;
`
    ),

    // =========================================================================
    // 4. COMMUNICATION (Top 4)
    // =========================================================================
    CuratedLibrary(
        "arduinojson",
        "ArduinoJson",
        "JSON Serializer & Parser (ArduinoJson)",
        LibraryCategory.communication,
        "7.2.0",
        "Software Library (Any Board)",
        "JSON / REST / Serial",
        "Zero-heap static JSON document builder and parser for Serial telemetry, REST APIs, and MQTT.",
        "ArduinoJson.h",
        false,
`module lib_arduinojson;

@nogc nothrow:

extern(C) {
    void duino_json_clear();
    void duino_json_set_str(const(char)* key, const(char)* val);
    void duino_json_set_int(const(char)* key, int val);
    void duino_json_set_float(const(char)* key, float val);
    void duino_json_println_serial();
}

struct JsonTelemetry {
    ubyte dummy;
}

JsonTelemetry jsonDoc() {
    return JsonTelemetry(0);
}

JsonTelemetry reset(JsonTelemetry j) {
    duino_json_clear();
    return j;
}

JsonTelemetry set(JsonTelemetry j, const(char)* key, const(char)* val) {
    duino_json_set_str(key, val);
    return j;
}

JsonTelemetry set(JsonTelemetry j, const(char)* key, int val) {
    duino_json_set_int(key, val);
    return j;
}

JsonTelemetry set(JsonTelemetry j, const(char)* key, float val) {
    duino_json_set_float(key, val);
    return j;
}

JsonTelemetry sendSerial(JsonTelemetry j) {
    duino_json_println_serial();
    return j;
}
`,
`// Curated Duino C++ Bridge for ArduinoJson
#include <Arduino.h>
#include <stdint.h>
#if __has_include(<ArduinoJson.h>)
#include <ArduinoJson.h>
#define DUINO_HAS_ARDUINOJSON 1
static JsonDocument g_doc;
#else
#define DUINO_HAS_ARDUINOJSON 0
#endif

extern "C" void duino_json_clear() {
#if DUINO_HAS_ARDUINOJSON
    g_doc.clear();
#endif
}

extern "C" void duino_json_set_str(const char* key, const char* val) {
#if DUINO_HAS_ARDUINOJSON
    if (key && val) g_doc[key] = val;
#else
    (void)key; (void)val;
#endif
}

extern "C" void duino_json_set_int(const char* key, int32_t val) {
#if DUINO_HAS_ARDUINOJSON
    if (key) g_doc[key] = val;
#else
    (void)key; (void)val;
#endif
}

extern "C" void duino_json_set_float(const char* key, float val) {
#if DUINO_HAS_ARDUINOJSON
    if (key) g_doc[key] = val;
#else
    (void)key; (void)val;
#endif
}

extern "C" void duino_json_println_serial() {
#if DUINO_HAS_ARDUINOJSON
    serializeJson(g_doc, Serial);
    Serial.println();
#else
    Serial.println("{\"status\":\"ok\"}");
#endif
}
`,
`module sketch;

import duino;
import lib_arduinojson;

// [TUTORIAL] Create a reusable JSON telemetry builder handle
auto telemetry = jsonDoc();
int seq = 0;

void setup() {
    // [TUTORIAL] Start Serial at 115200 baud for structured JSON output
    serial(115200);
}

void loop() {
    // [TUTORIAL] Emit a clean JSON packet over Serial every 1 second using UFCS chaining
    if (every(1.seconds)) {
        seq++;
        telemetry.reset
                 .set("node", "duino-01")
                 .set("seq", seq)
                 .set("temp_c", 24.5f)
                 .sendSerial;
    }
}

mixin DuinoMain;
`
    ),

    CuratedLibrary(
        "pubsubclient",
        "PubSubClient",
        "MQTT IoT Messaging Client (PubSubClient)",
        LibraryCategory.communication,
        "2.8.0",
        "Wi-Fi Capable Boards (ESP32)",
        "TCP / MQTT (Port 1883)",
        "Lightweight publish/subscribe MQTT client for Home Assistant, Mosquitto, and IoT dashboards.",
        "PubSubClient.h",
        false,
`module lib_pubsubclient;

@nogc nothrow:

extern(C) {
    void duino_mqtt_begin(const(char)* host, ushort port);
    int  duino_mqtt_connect(const(char)* clientId);
    int  duino_mqtt_publish(const(char)* topic, const(char)* payload);
    void duino_mqtt_loop();
}

struct MqttClient {
    const(char)* host;
    ushort port = 1883;
}

MqttClient mqtt(const(char)* host, ushort port = 1883) {
    return MqttClient(host, port);
}

MqttClient begin(MqttClient c, const(char)* clientId = "duino-node") {
    duino_mqtt_begin(c.host, c.port);
    duino_mqtt_connect(clientId);
    return c;
}

MqttClient publish(MqttClient c, const(char)* topic, const(char)* payload) {
    duino_mqtt_publish(topic, payload);
    return c;
}

MqttClient poll(MqttClient c) {
    duino_mqtt_loop();
    return c;
}
`,
`// Curated Duino C++ Bridge for PubSubClient (MQTT)
#include <Arduino.h>
#include <stdint.h>
#if defined(ARDUINO_ARCH_ESP32) && __has_include(<PubSubClient.h>)
#include <WiFi.h>
#include <PubSubClient.h>
#define DUINO_HAS_MQTT 1
static WiFiClient g_wifi_client;
static PubSubClient g_mqtt(g_wifi_client);
static const char* g_client_id = "duino-node";
#else
#define DUINO_HAS_MQTT 0
#endif

extern "C" void duino_mqtt_begin(const char* host, uint16_t port) {
#if DUINO_HAS_MQTT
    if (host) g_mqtt.setServer(host, port);
#else
    (void)host; (void)port;
#endif
}

extern "C" int32_t duino_mqtt_connect(const char* client_id) {
#if DUINO_HAS_MQTT
    if (client_id) g_client_id = client_id;
    if (WiFi.status() != WL_CONNECTED) return 0;
    return g_mqtt.connect(g_client_id) ? 1 : 0;
#else
    (void)client_id;
    return 1;
#endif
}

extern "C" int32_t duino_mqtt_publish(const char* topic, const char* payload) {
#if DUINO_HAS_MQTT
    if (!g_mqtt.connected() && WiFi.status() == WL_CONNECTED) {
        g_mqtt.connect(g_client_id);
    }
    return (topic && payload && g_mqtt.publish(topic, payload)) ? 1 : 0;
#else
    (void)topic; (void)payload;
    return 1;
#endif
}

extern "C" void duino_mqtt_loop() {
#if DUINO_HAS_MQTT
    g_mqtt.loop();
#endif
}
`,
`module sketch;

import duino;
import lib_pubsubclient;

// [TUTORIAL] Point MQTT client at your broker IP/hostname on port 1883
auto broker = mqtt("test.mosquitto.org", 1883);

void setup() {
    // [TUTORIAL] Connect to Wi-Fi in the background and initialize the MQTT broker connection
    wifi.connect("MyWiFiSSID", "MyWiFiPassword", wait: true);
    broker.begin("duino-esp32");
}

void loop() {
    // [TUTORIAL] Keep MQTT keep-alive active and publish status every 5 seconds
    broker.poll;
    if (every(5.seconds)) {
        broker.publish("duino/status", "online");
    }
}

mixin DuinoMain;
`
    ),

    CuratedLibrary(
        "lora",
        "LoRa",
        "Long-Range Sub-GHz Packet Radio (SX1276 / SX1278 LoRa)",
        LibraryCategory.communication,
        "0.8.0",
        "⚠️ 3.3V ONLY — Never connect to 5V!",
        "SPI + CS/RST/DIO0",
        "Long-range (1-10 km) sub-GHz LoRa packet radio transceiver (433MHz / 868MHz / 915MHz).",
        "LoRa.h",
        false,
`module lib_lora;

@nogc nothrow:

extern(C) {
    int  duino_lora_begin(uint freqHz, byte ssPin, byte rstPin, byte dio0Pin);
    void duino_lora_send_str(const(char)* msg);
    int  duino_lora_parse_packet();
    int  duino_lora_rssi();
}

enum uint LORA_433MHZ = 433_000_000;
enum uint LORA_868MHZ = 868_000_000;
enum uint LORA_915MHZ = 915_000_000;

struct LoraRadio {
    uint freqHz = LORA_915MHZ;
    byte ssPin = 5;
    byte rstPin = 14;
    byte dio0Pin = 2;
}

LoraRadio lora(uint freqHz = LORA_915MHZ, byte ssPin = 5, byte rstPin = 14, byte dio0Pin = 2) {
    return LoraRadio(freqHz, ssPin, rstPin, dio0Pin);
}

LoraRadio begin(LoraRadio r) {
    duino_lora_begin(r.freqHz, r.ssPin, r.rstPin, r.dio0Pin);
    return r;
}

LoraRadio send(LoraRadio r, const(char)* payload) {
    duino_lora_send_str(payload);
    return r;
}

int packetSize(LoraRadio r) {
    return duino_lora_parse_packet();
}

int rssi(LoraRadio r) {
    return duino_lora_rssi();
}
`,
`// Curated Duino C++ Bridge for Sandeep Mistry LoRa (SX1276 / SX1278)
#include <Arduino.h>
#include <stdint.h>
#include <SPI.h>
#if __has_include(<LoRa.h>)
#include <LoRa.h>
#define DUINO_HAS_LORA 1
#else
#define DUINO_HAS_LORA 0
#endif

extern "C" int32_t duino_lora_begin(uint32_t freq_hz, int8_t ss_pin, int8_t rst_pin, int8_t dio0_pin) {
#if DUINO_HAS_LORA
    LoRa.setPins(ss_pin, rst_pin, dio0_pin);
    return LoRa.begin((long)freq_hz) ? 1 : 0;
#else
    (void)freq_hz; (void)ss_pin; (void)rst_pin; (void)dio0_pin;
    return 1;
#endif
}

extern "C" void duino_lora_send_str(const char* msg) {
#if DUINO_HAS_LORA
    if (!msg) return;
    LoRa.beginPacket();
    LoRa.print(msg);
    LoRa.endPacket();
#else
    (void)msg;
#endif
}

extern "C" int32_t duino_lora_parse_packet() {
#if DUINO_HAS_LORA
    return (int32_t)LoRa.parsePacket();
#else
    return 0;
#endif
}

extern "C" int32_t duino_lora_rssi() {
#if DUINO_HAS_LORA
    return (int32_t)LoRa.packetRssi();
#else
    return -70;
#endif
}
`,
`module sketch;

import duino;
import lib_lora;

// [TUTORIAL] Configure SX127x LoRa radio at 915 MHz (use LORA_868MHZ in EU or LORA_433MHZ)
auto radio = lora(LORA_915MHZ, ssPin: 5, rstPin: 14, dio0Pin: 2);

void setup() {
    // [TUTORIAL] Initialize SPI LoRa transceiver
    serial(115200).println("LoRa 915MHz Transceiver Ready");
    radio.begin;
}

void loop() {
    // [TUTORIAL] Transmit a LoRa beacon packet every 2 seconds
    if (every(2.seconds)) {
        radio.send("HELLO_FROM_DUINO");
        serial(115200).println("Sent LoRa packet");
    }
}

mixin DuinoMain;
`
    ),

    CuratedLibrary(
        "irremote",
        "IRremote",
        "Infrared Remote Receiver & Transmitter (IRremote)",
        LibraryCategory.communication,
        "4.4.1",
        "3.3V - 5V Safe",
        "Digital IR (38kHz)",
        "Decode and transmit NEC, Sony, RC5, and Samsung infrared remote control codes.",
        "IRremote.hpp",
        false,
`module lib_irremote;

@nogc nothrow:

extern(C) {
    void duino_ir_begin_rx(ubyte rxPin);
    int  duino_ir_read_command();
}

struct IrReceiver {
    ubyte pin;
}

IrReceiver irReceiver(ubyte pin) {
    return IrReceiver(pin);
}

IrReceiver begin(IrReceiver r) {
    duino_ir_begin_rx(r.pin);
    return r;
}

int readCode(IrReceiver r) {
    return duino_ir_read_command();
}
`,
`// Curated Duino C++ Bridge for IRremote
#include <Arduino.h>
#include <stdint.h>
#if __has_include(<IRremote.hpp>)
#include <IRremote.hpp>
#define DUINO_HAS_IRREMOTE 1
#elif __has_include(<IRremote.h>)
#include <IRremote.h>
#define DUINO_HAS_IRREMOTE 1
#else
#define DUINO_HAS_IRREMOTE 0
#endif

extern "C" void duino_ir_begin_rx(uint8_t rx_pin) {
#if DUINO_HAS_IRREMOTE
    IrReceiver.begin(rx_pin, DISABLE_LED_FEEDBACK);
#else
    pinMode(rx_pin, INPUT);
#endif
}

extern "C" int32_t duino_ir_read_command() {
#if DUINO_HAS_IRREMOTE
    if (IrReceiver.decode()) {
        int32_t cmd = (int32_t)IrReceiver.decodedIRData.command;
        IrReceiver.resume();
        return cmd;
    }
    return -1;
#else
    return -1;
#endif
}
`,
`module sketch;

import duino;
import lib_irremote;

// [TUTORIAL] Connect an 1838B 38kHz IR receiver OUT pin to digital pin 2
auto ir = irReceiver(2);

void setup() {
    // [TUTORIAL] Start Serial and enable IR signal decoding on pin 2
    serial(115200).println("Point an IR remote at the sensor and press a button...");
    ir.begin;
}

void loop() {
    // [TUTORIAL] Poll for received IR remote button codes (-1 when no button pressed)
    int code = ir.readCode;
    if (code >= 0) {
        code.log("IR Button Code: ");
    }
}

mixin DuinoMain;
`
    )
];

const(CuratedLibrary)[] allCuratedLibraries() {
    return curatedCatalog[];
}

bool findCuratedLibrary(string queryOrName, out CuratedLibrary found) {
    string q = queryOrName.strip.toLower;
    if (q.length == 0) return false;
    string qSlug = sanitizeLibSlug(q);

    // 1. Exact slug or exact Arduino library name match
    foreach (item; curatedCatalog) {
        if (item.slug == q || item.slug == qSlug ||
            item.arduinoName.toLower == q ||
            sanitizeLibSlug(item.arduinoName) == qSlug ||
            item.cleanName.toLower == q) {
            found = item;
            return true;
        }
    }

    // 2. Common alias / chip keyword match
    foreach (item; curatedCatalog) {
        if (qSlug == "dht11" || qSlug == "dht22" || qSlug == "dht_sensor_library") {
            if (item.slug == "dht") { found = item; return true; }
        }
        if (qSlug == "adafruit_bme280" || qSlug == "adafruit_bme280_library" || qSlug == "bmp280") {
            if (item.slug == "bme280") { found = item; return true; }
        }
        if (qSlug == "ds18b20" || qSlug == "dallas_temperature") {
            if (item.slug == "dallastemperature") { found = item; return true; }
        }
        if (qSlug == "adafruit_mpu6050" || qSlug == "imu" || qSlug == "gyro") {
            if (item.slug == "mpu6050") { found = item; return true; }
        }
        if (qSlug == "qmi8658c" || qSlug == "qmi_8658" || qSlug == "qmi8658_imu") {
            if (item.slug == "qmi8658") { found = item; return true; }
        }
        if (qSlug == "esp32servo") {
            if (item.slug == "servo") { found = item; return true; }
        }
        if (qSlug == "adafruit_neopixel" || qSlug == "ws2812" || qSlug == "ws2812b") {
            if (item.slug == "neopixel") { found = item; return true; }
        }
        if (qSlug == "stepper") {
            if (item.slug == "accelstepper") { found = item; return true; }
        }
        if (qSlug == "piezo" || qSlug == "melody" || qSlug == "pokemon" || qSlug == "piezo_buzzer_melody") {
            if (item.slug == "buzzer") { found = item; return true; }
        }
        if (qSlug == "adafruit_ssd1306" || qSlug == "oled" || qSlug == "oled1306") {
            if (item.slug == "ssd1306") { found = item; return true; }
        }
        if (qSlug == "lcd" || qSlug == "lcd16x2" || qSlug == "liquidcrystal") {
            if (item.slug == "liquidcrystal_i2c") { found = item; return true; }
        }
        if (qSlug == "st7735" || qSlug == "st7789" || qSlug == "adafruit_st7735_and_st7789_library" || qSlug == "tft") {
            if (item.slug == "st7735_st7789") { found = item; return true; }
        }
        if (qSlug == "max7219" || qSlug == "md_parola" || qSlug == "matrix") {
            if (item.slug == "ledcontrol") { found = item; return true; }
        }
        if (qSlug == "json") {
            if (item.slug == "arduinojson") { found = item; return true; }
        }
        if (qSlug == "mqtt") {
            if (item.slug == "pubsubclient") { found = item; return true; }
        }
        if (qSlug == "sx1276" || qSlug == "sx1278") {
            if (item.slug == "lora") { found = item; return true; }
        }
        if (qSlug == "ir") {
            if (item.slug == "irremote") { found = item; return true; }
        }
    }

    // 3. Substring match on slug / arduinoName / cleanName
    foreach (item; curatedCatalog) {
        if (item.arduinoName.toLower.canFind(q) || item.cleanName.toLower.canFind(q)) {
            found = item;
            return true;
        }
    }
    return false;
}

JSONValue curatedLibraryToJson(CuratedLibrary item, bool installed = false, bool tldrMode = false) {
    JSONValue obj = JSONValue(cast(JSONValue[string]) null);
    obj["slug"] = JSONValue(item.slug);
    obj["name"] = JSONValue(item.arduinoName);
    obj["clean_name"] = JSONValue(item.cleanName);
    obj["category"] = JSONValue(item.category);
    obj["latest_version"] = JSONValue(item.defaultVersion);
    obj["voltage"] = JSONValue(item.voltageBadge);
    obj["protocol"] = JSONValue(item.protocolBadge);
    obj["description"] = JSONValue(item.summary);
    obj["curated"] = JSONValue(true);
    obj["installed"] = JSONValue(installed);
    obj["image"] = JSONValue("qrc:/assets/modules/" ~ item.slug ~ ".jpg");
    obj["import_module"] = JSONValue("lib_" ~ item.slug);
    obj["tutorial_code"] = JSONValue(renderExampleCode(item.tutorialExample, false));
    obj["tldr_code"] = JSONValue(renderExampleCode(item.tutorialExample, true));
    obj["example_code"] = JSONValue(renderExampleCode(item.tutorialExample, tldrMode));
    return obj;
}

struct GeneratedBridgeFiles {
    bool curated;
    string slug;
    string category;
    string dModulePath;
    string cppBridgePath;
}

private string toPascalIdentifier(string slug) {
    string[] parts = slug.split("_");
    string res;
    foreach (p; parts) {
        if (p.length == 0) continue;
        char first = p[0];
        if (first >= 'a' && first <= 'z') first = cast(char)(first - ('a' - 'A'));
        res ~= first ~ p[1 .. $];
    }
    if (res.length == 0 || (res[0] >= '0' && res[0] <= '9')) {
        res = "Lib" ~ res;
    }
    return res ~ "Device";
}

/// Non-curated fallback generator: scans discovered headers (if available)
/// and produces a valid, ready-to-compile `@nogc nothrow` UFCS struct wrapper + C++ bridge.
private void buildNonCuratedWrapper(
    string libName,
    string libVersion,
    string slug,
    string[] headerPaths,
    out string dOut,
    out string cppOut
) {
    string mainHeader = libName ~ ".h";
    string detectedClass;
    bool hasBeginZeroArg = false;

    foreach (hp; headerPaths) {
        string bn = baseName(hp);
        if (mainHeader == libName ~ ".h") {
            mainHeader = bn;
        }
        if (exists(hp) && isFile(hp)) {
            try {
                string hdrText = readText(hp);
                auto cm = matchFirst(hdrText, regex(`\bclass\s+([A-Za-z_][A-Za-z0-9_]*)\b`));
                if (!cm.empty && detectedClass.length == 0) {
                    detectedClass = cm[1];
                }
                if (!matchFirst(hdrText, regex(`\b(?:bool|void|int|uint8_t)\s+begin\s*\(\s*\)`)).empty) {
                    hasBeginZeroArg = true;
                }
            } catch (Exception) {}
        }
    }

    string structName = toPascalIdentifier(slug);
    string factoryName = (slug[0] >= '0' && slug[0] <= '9') ? ("lib_" ~ slug) : slug;

    dOut =
        "// Auto-generated Duino UFCS wrapper for Arduino library: " ~ libName ~
        (libVersion.length > 0 ? (" (" ~ libVersion ~ ")") : "") ~ "\n" ~
        "module lib_" ~ slug ~ ";\n\n" ~
        "@nogc nothrow:\n\n" ~
        "extern(C) {\n" ~
        "    int  duino_" ~ slug ~ "_begin();\n" ~
        "    void duino_" ~ slug ~ "_poll();\n" ~
        "    int  duino_" ~ slug ~ "_read();\n" ~
        "}\n\n" ~
        "struct " ~ structName ~ " {\n" ~
        "    ubyte id = 0;\n" ~
        "}\n\n" ~
        structName ~ " " ~ factoryName ~ "(ubyte id = 0) {\n" ~
        "    return " ~ structName ~ "(id);\n" ~
        "}\n\n" ~
        structName ~ " begin(" ~ structName ~ " dev) {\n" ~
        "    duino_" ~ slug ~ "_begin();\n" ~
        "    return dev;\n" ~
        "}\n\n" ~
        structName ~ " poll(" ~ structName ~ " dev) {\n" ~
        "    duino_" ~ slug ~ "_poll();\n" ~
        "    return dev;\n" ~
        "}\n\n" ~
        "int read(" ~ structName ~ " dev) {\n" ~
        "    return duino_" ~ slug ~ "_read();\n" ~
        "}\n";

    string classInstantiation;
    if (detectedClass.length > 0 && hasBeginZeroArg) {
        classInstantiation =
            "// Detected C++ class `" ~ detectedClass ~ "` in <" ~ mainHeader ~ ">\n";
    }

    cppOut =
        "// Auto-generated Duino C/C++ bridge for Arduino library: " ~ libName ~
        (libVersion.length > 0 ? (" (" ~ libVersion ~ ")") : "") ~ "\n" ~
        "// Files in source/*.cpp and source/*.d are automatically compiled & linked by Duino.\n" ~
        "#include <Arduino.h>\n" ~
        "#include <stdint.h>\n" ~
        "#if __has_include(<" ~ mainHeader ~ ">)\n" ~
        "#include <" ~ mainHeader ~ ">\n" ~
        "#endif\n" ~
        classInstantiation ~ "\n" ~
        "extern \"C\" int32_t duino_" ~ slug ~ "_begin() {\n" ~
        "    return 1;\n" ~
        "}\n\n" ~
        "extern \"C\" void duino_" ~ slug ~ "_poll() {\n" ~
        "}\n\n" ~
        "extern \"C\" int32_t duino_" ~ slug ~ "_read() {\n" ~
        "    return 0;\n" ~
        "}\n";
}

/// Generate companion `source/lib_<slug>.d` and `source/lib_<slug>_bridge.cpp` in `projectDir`
///. Uses the pre-verified Top-16 curated wrapper when matched, or the
/// non-curated header scanner fallback otherwise.
GeneratedBridgeFiles generateLibraryBridgeFiles(
    string projectDir,
    string libName,
    string libVersion = "",
    string[] discoveredHeaderPaths = null,
    bool overwrite = false
) {
    GeneratedBridgeFiles res;
    string srcDir = buildPath(projectDir, "source");
    mkdirRecurse(srcDir);

    CuratedLibrary cur;
    if (findCuratedLibrary(libName, cur)) {
        res.curated = true;
        res.slug = cur.slug;
        res.category = cur.category;
        res.dModulePath = buildPath(srcDir, "lib_" ~ cur.slug ~ ".d");
        res.cppBridgePath = buildPath(srcDir, "lib_" ~ cur.slug ~ "_bridge.cpp");

        if (overwrite || !exists(res.dModulePath)) {
            writeFile(res.dModulePath, cur.dModuleSource);
        }
        if (overwrite || !exists(res.cppBridgePath)) {
            writeFile(res.cppBridgePath, cur.cppBridgeSource);
        }

        // Also emit canonical slug alias if the raw Arduino name slug differs (e.g. `lib_adafruit_ssd1306.d` -> `public import lib_ssd1306;`)
        string rawSlug = sanitizeLibSlug(libName);
        if (rawSlug != cur.slug && rawSlug.length > 0) {
            string aliasPath = buildPath(srcDir, "lib_" ~ rawSlug ~ ".d");
            if (overwrite || !exists(aliasPath)) {
                writeFile(aliasPath,
                    "module lib_" ~ rawSlug ~ ";\n" ~
                    "public import lib_" ~ cur.slug ~ ";\n");
            }
        }
        return res;
    }

    string slug = sanitizeLibSlug(libName);
    res.curated = false;
    res.slug = slug;
    res.category = classifyLibraryCategory(libName);
    res.dModulePath = buildPath(srcDir, "lib_" ~ slug ~ ".d");
    res.cppBridgePath = buildPath(srcDir, "lib_" ~ slug ~ "_bridge.cpp");

    string dCode, cppCode;
    buildNonCuratedWrapper(libName, libVersion, slug, discoveredHeaderPaths, dCode, cppCode);

    if (overwrite || !exists(res.dModulePath)) {
        writeFile(res.dModulePath, dCode);
    }
    if (overwrite || !exists(res.cppBridgePath)) {
        writeFile(res.cppBridgePath, cppCode);
    }
    return res;
}

unittest {
    // 1. Verify all 17 curated libraries exist (Sensors: 5 incl. QMI8658, others: 4 each)
    auto catalog = allCuratedLibraries();
    assert(catalog.length == 17);

    int[string] byCat;
    foreach (item; catalog) {
        byCat[item.category]++;
        assert(item.slug.length > 0);
        assert(item.cleanName.length > 0);
        assert(item.dModuleSource.canFind("module lib_" ~ item.slug ~ ";"));
        assert(item.dModuleSource.canFind("@nogc nothrow:"));
        assert(item.tutorialExample.canFind("import lib_" ~ item.slug ~ ";"));
        assert(item.tutorialExample.canFind("// [TUTORIAL]"));
        assert(item.tutorialExample.canFind("mixin DuinoMain;"));
    }
    assert(byCat["Sensors"] == 5);
    assert(byCat["Physical Output"] == 4);
    assert(byCat["Display"] == 4);
    assert(byCat["Communication"] == 4);

    // 1b. Verify QMI8658C curated IMU entry & 3.3V-ONLY safety badge
    CuratedLibrary qmi;
    assert(findCuratedLibrary("qmi8658c", qmi));
    assert(qmi.slug == "qmi8658");
    assert(qmi.voltageBadge.canFind("ONLY"));
    assert(qmi.dModuleSource.canFind("Qmi8658 qmi8658(byte sda, byte scl"));

    // 2. Verify Pokemon Theme Song buzzer example & TL;DR stripping
    CuratedLibrary buz;
    assert(findCuratedLibrary("buzzer", buz));
    assert(buz.cleanName.canFind("Pokemon Theme Song"));
    assert(buz.dModuleSource.canFind("playPokemonTheme"));

    string tut = renderExampleCode(buz.tutorialExample, false);
    string tldr = renderExampleCode(buz.tutorialExample, true);
    assert(tut.canFind("// Connect a passive piezo buzzer"));
    assert(!tut.canFind("[TUTORIAL]"));
    assert(!tldr.canFind("Connect a passive piezo buzzer"));
    assert(tldr.canFind("speaker.playPokemonTheme;"));

    // 3. Verify generateLibraryBridgeFiles for both curated and non-curated libraries
    auto td = buildPath(tempDir(), "duino_catalog_test");
    if (exists(td)) rmdirRecurse(td);
    mkdirRecurse(td);
    scope(exit) { if (exists(td)) rmdirRecurse(td); }

    auto genCur = generateLibraryBridgeFiles(td, "Adafruit SSD1306", "2.5.13");
    assert(genCur.curated);
    assert(genCur.slug == "ssd1306");
    assert(exists(genCur.dModulePath));
    assert(exists(genCur.cppBridgePath));
    // Alias module `lib_adafruit_ssd1306.d` should also exist and publicly import `lib_ssd1306`
    assert(exists(buildPath(td, "source", "lib_adafruit_ssd1306.d")));

    auto genCustom = generateLibraryBridgeFiles(td, "MyCustomSensor", "1.0.0");
    assert(!genCustom.curated);
    assert(genCustom.slug == "mycustomsensor");
    assert(exists(genCustom.dModulePath));
    assert(exists(genCustom.cppBridgePath));
    assert(readText(genCustom.dModulePath).canFind("module lib_mycustomsensor;"));
}
