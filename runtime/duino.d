module duino;

@nogc nothrow:

extern(C) alias IsrCallback = void function() @nogc nothrow;

extern(C) {
    float sqrtf(float x);
    float atan2f(float y, float x);
    float sinf(float x);
    float cosf(float x);
    float fabsf(float x);
}

version (DuinoHostTest) {
    import core.stdc.stdio : printf;
    import core.stdc.string : memcpy, memset, strcmp, strncpy;

    __gshared ubyte[64] duino_host_pin_mode_tbl;
    __gshared ubyte[64] duino_host_pin_state_tbl;
    __gshared int[64]   duino_host_analog_tbl;
    __gshared uint      duino_host_millis_val = 0;
    __gshared uint      duino_host_micros_val = 0;
    __gshared bool      duino_host_print_enabled = false;
    __gshared ubyte[250] duino_host_espnow_buf;
    __gshared uint       duino_host_espnow_len = 0;
    __gshared ubyte[6]   duino_host_espnow_mac = [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF];

    private struct HostNvsSlot {
        char[32] key = 0;
        ubyte[256] data = 0;
        uint len = 0;
        bool used = false;
    }
    private __gshared HostNvsSlot[32] duino_host_nvs_slots;

    private int duino_host_find_nvs(const(char)* key, bool createIfMissing) @nogc nothrow {
        if (key is null) return -1;
        foreach (i; 0 .. cast(int)duino_host_nvs_slots.length) {
            if (duino_host_nvs_slots[i].used && strcmp(duino_host_nvs_slots[i].key.ptr, key) == 0) {
                return i;
            }
        }
        if (!createIfMissing) return -1;
        foreach (i; 0 .. cast(int)duino_host_nvs_slots.length) {
            if (!duino_host_nvs_slots[i].used) {
                duino_host_nvs_slots[i].used = true;
                memset(duino_host_nvs_slots[i].key.ptr, 0, 32);
                strncpy(duino_host_nvs_slots[i].key.ptr, key, 31);
                return i;
            }
        }
        return 0;
    }

    extern(C) {
        void duino_pin_mode(ubyte pin, ubyte mode) { if (pin < 64) duino_host_pin_mode_tbl[pin] = mode; }
        void duino_digital_write(ubyte pin, ubyte val) { if (pin < 64) duino_host_pin_state_tbl[pin] = val ? 1 : 0; }
        int  duino_digital_read(ubyte pin) { return pin < 64 ? duino_host_pin_state_tbl[pin] : 0; }
        int  duino_analog_read(ubyte pin) { return pin < 64 ? duino_host_analog_tbl[pin] : 0; }
        int  duino_analog_read_mv(ubyte pin) { return pin < 64 ? ((duino_host_analog_tbl[pin] * 3300) / 4095) : 0; }
        void duino_analog_resolution(ubyte) {}
        void duino_pwm_config(ubyte, uint, ubyte) {}
        void duino_analog_write(ubyte pin, int val) { if (pin < 64) duino_host_analog_tbl[pin] = val; }
        void duino_tone(ubyte, uint, uint) {}
        void duino_no_tone(ubyte) {}
        int  duino_touch_read(ubyte) { return 0; }
        void duino_shift_out(ubyte, ubyte, ubyte, ubyte) {}
        void duino_attach_interrupt(ubyte, IsrCallback, ubyte) {}
        void duino_detach_interrupt(ubyte) {}
        void duino_delay(uint ms) { duino_host_millis_val += ms; duino_host_micros_val += ms * 1000; }
        void duino_delay_us(uint us) { duino_host_micros_val += us; duino_host_millis_val += us / 1000; }
        uint duino_millis() { return duino_host_millis_val; }
        uint duino_micros() { return duino_host_micros_val; }
        void duino_serial_begin(uint) {}
        void duino_serial_wait_host(uint) {}
        int  duino_serial_available() { return 0; }
        int  duino_serial_read() { return -1; }
        void duino_serial_print_str(const(char)* s) { if (duino_host_print_enabled && s !is null) printf("%s", s); }
        void duino_serial_println_str(const(char)* s) { if (duino_host_print_enabled) printf("%s\n", s !is null ? s : ""); }
        void duino_serial_print_int(int v) { if (duino_host_print_enabled) printf("%d", v); }
        void duino_serial_println_int(int v) { if (duino_host_print_enabled) printf("%d\n", v); }
        void duino_serial_print_float(float v, int dec) { if (duino_host_print_enabled) printf("%.*f", dec >= 0 ? dec : 2, cast(double)v); }
        void duino_serial_println_float(float v, int dec) { if (duino_host_print_enabled) printf("%.*f\n", dec >= 0 ? dec : 2, cast(double)v); }
        void duino_rgb_write(ubyte pin, ubyte r, ubyte g, ubyte b) { if (pin < 64) duino_host_pin_state_tbl[pin] = (r || g || b) ? 1 : 0; }
        uint duino_pulse_in(ubyte, ubyte, uint) { return 580; }
        void duino_i2c_begin(int, int, uint) {}
        int  duino_i2c_ping(ubyte) { return 0; }
        int  duino_i2c_write_reg(ubyte, ubyte, ubyte) { return 0; }
        int  duino_i2c_read_reg(ubyte, ubyte) { return 0; }
        int  duino_i2c_read_bytes(ubyte, ubyte, ubyte* buf, uint len) { if (buf !is null && len > 0) memset(buf, 0, len); return cast(int)len; }
        void duino_spi_begin(int, int, int) {}
        void duino_spi_begin_tx(uint) {}
        void duino_spi_end_tx() {}
        ubyte duino_spi_transfer(ubyte v) { return v; }
        void duino_wifi_connect(const(char)*, const(char)*, ubyte) {}
        int  duino_wifi_connected() { return 1; }
        int  duino_wifi_rssi() { return -55; }
        void duino_wifi_show_info() {}
        int  duino_espnow_init() { return 1; }
        int  duino_espnow_send(const(ubyte)* mac, const(ubyte)* data, uint len) {
            if (data !is null && len <= 250) {
                memcpy(duino_host_espnow_buf.ptr, data, len);
                duino_host_espnow_len = len;
                if (mac !is null) memcpy(duino_host_espnow_mac.ptr, mac, 6);
                return 1;
            }
            return 0;
        }
        int  duino_espnow_available() { return duino_host_espnow_len > 0 ? 1 : 0; }
        int  duino_espnow_recv(ubyte* outBuf, uint maxLen, ubyte* outMac) {
            if (duino_host_espnow_len == 0 || outBuf is null) return 0;
            uint n = duino_host_espnow_len < maxLen ? duino_host_espnow_len : maxLen;
            memcpy(outBuf, duino_host_espnow_buf.ptr, n);
            if (outMac !is null) memcpy(outMac, duino_host_espnow_mac.ptr, 6);
            duino_host_espnow_len = 0;
            return cast(int)n;
        }
        int  duino_nvs_put_int(const(char)* key, int val) {
            return duino_nvs_write_bytes(key, cast(const(ubyte)*)&val, cast(uint)int.sizeof);
        }
        int  duino_nvs_get_int(const(char)* key, int defaultVal) {
            int outVal = defaultVal;
            if (duino_nvs_read_bytes(key, cast(ubyte*)&outVal, cast(uint)int.sizeof) == cast(int)int.sizeof) return outVal;
            return defaultVal;
        }
        int  duino_nvs_put_float(const(char)* key, float val) {
            return duino_nvs_write_bytes(key, cast(const(ubyte)*)&val, cast(uint)float.sizeof);
        }
        float duino_nvs_get_float(const(char)* key, float defaultVal) {
            float outVal = defaultVal;
            if (duino_nvs_read_bytes(key, cast(ubyte*)&outVal, cast(uint)float.sizeof) == cast(int)float.sizeof) return outVal;
            return defaultVal;
        }
        int  duino_nvs_write_bytes(const(char)* key, const(ubyte)* data, uint len) {
            if (data is null || len == 0 || len > 256) return 0;
            int idx = duino_host_find_nvs(key, true);
            if (idx < 0) return 0;
            memcpy(duino_host_nvs_slots[idx].data.ptr, data, len);
            duino_host_nvs_slots[idx].len = len;
            return cast(int)len;
        }
        int  duino_nvs_read_bytes(const(char)* key, ubyte* outBuf, uint len) {
            if (outBuf is null || len == 0 || len > 256) return 0;
            int idx = duino_host_find_nvs(key, false);
            if (idx < 0 || duino_host_nvs_slots[idx].len < len) return 0;
            memcpy(outBuf, duino_host_nvs_slots[idx].data.ptr, len);
            return cast(int)len;
        }
        void duino_wdt_enable(uint) {}
        void duino_wdt_feed() {}
        void duino_wdt_disable() {}
        void duino_deep_sleep_ms(uint ms) { duino_host_millis_val += ms; }
        uint duino_free_heap() { return 262_144; }
        void duino_yield() {}
    }
} else {
    // C bridge functions implemented in the generated .ino shim
    extern(C) {
        void duino_pin_mode(ubyte pin, ubyte mode);
        void duino_digital_write(ubyte pin, ubyte val);
        int  duino_digital_read(ubyte pin);
        int  duino_analog_read(ubyte pin);
        int  duino_analog_read_mv(ubyte pin);
        void duino_analog_resolution(ubyte bits);
        void duino_pwm_config(ubyte pin, uint freq, ubyte bits);
        void duino_analog_write(ubyte pin, int val);
        void duino_tone(ubyte pin, uint freq, uint durationMs);
        void duino_no_tone(ubyte pin);
        int  duino_touch_read(ubyte pin);
        void duino_shift_out(ubyte dataPin, ubyte clockPin, ubyte msbFirst, ubyte val);
        void duino_attach_interrupt(ubyte pin, IsrCallback cb, ubyte mode);
        void duino_detach_interrupt(ubyte pin);
        void duino_delay(uint ms);
        void duino_delay_us(uint us);
        uint duino_millis();
        uint duino_micros();
        void duino_serial_begin(uint baud);
        void duino_serial_wait_host(uint timeoutMs);
        int  duino_serial_available();
        int  duino_serial_read();
        void duino_serial_print_str(const(char)* s);
        void duino_serial_println_str(const(char)* s);
        void duino_serial_print_int(int v);
        void duino_serial_println_int(int v);
        void duino_serial_print_float(float v, int decimals);
        void duino_serial_println_float(float v, int decimals);
        void duino_rgb_write(ubyte pin, ubyte r, ubyte g, ubyte b);
        uint duino_pulse_in(ubyte pin, ubyte state, uint timeoutUs);
        void duino_i2c_begin(int sda, int scl, uint hz);
        int  duino_i2c_ping(ubyte addr);
        int  duino_i2c_write_reg(ubyte addr, ubyte reg, ubyte val);
        int  duino_i2c_read_reg(ubyte addr, ubyte reg);
        int  duino_i2c_read_bytes(ubyte addr, ubyte reg, ubyte* buf, uint len);
        void duino_spi_begin(int sck, int miso, int mosi);
        void duino_spi_begin_tx(uint hz);
        void duino_spi_end_tx();
        ubyte duino_spi_transfer(ubyte val);
        void duino_wifi_connect(const(char)* ssid, const(char)* pass, ubyte waitForConn);
        int  duino_wifi_connected();
        int  duino_wifi_rssi();
        void duino_wifi_show_info();
        int  duino_espnow_init();
        int  duino_espnow_send(const(ubyte)* mac, const(ubyte)* data, uint len);
        int  duino_espnow_available();
        int  duino_espnow_recv(ubyte* outBuf, uint maxLen, ubyte* outMac);
        int  duino_nvs_put_int(const(char)* key, int val);
        int  duino_nvs_get_int(const(char)* key, int defaultVal);
        int  duino_nvs_put_float(const(char)* key, float val);
        float duino_nvs_get_float(const(char)* key, float defaultVal);
        int  duino_nvs_write_bytes(const(char)* key, const(ubyte)* data, uint len);
        int  duino_nvs_read_bytes(const(char)* key, ubyte* outBuf, uint len);
        void duino_wdt_enable(uint timeoutMs);
        void duino_wdt_feed();
        void duino_wdt_disable();
        void duino_deep_sleep_ms(uint durationMs);
        uint duino_free_heap();
        void duino_yield();
    }
}

enum ubyte INPUT = 0x0;
enum ubyte OUTPUT = 0x1;
enum ubyte INPUT_PULLUP = 0x2;
enum ubyte INPUT_PULLDOWN = 0x3;
enum ubyte OUTPUT_OPEN_DRAIN = 0x4;
enum ubyte LOW = 0x0;
enum ubyte HIGH = 0x1;
enum ubyte RISING = 0x1;
enum ubyte FALLING = 0x2;
enum ubyte CHANGE = 0x3;

// --- Duration & Non-Blocking Timer (`500.ms`, `if (every(500.ms))`) ---

struct DurationUs {
    uint usecs;
}

DurationUs us(uint v) {
    return DurationUs(v);
}

struct DurationMs {
    uint msecs;
}

DurationMs ms(uint v) {
    return DurationMs(v);
}

DurationMs seconds(uint v) {
    return DurationMs(v * 1000);
}

DurationMs minutes(uint v) {
    return DurationMs(v * 60_000);
}

DurationMs hours(uint v) {
    return DurationMs(v * 3_600_000);
}

bool every(string file = __FILE__, size_t line = __LINE__)(DurationMs d) {
    static uint lastRun = 0;
    static bool initialized = false;
    uint now = duino_millis();
    if (!initialized || (now - lastRun) >= d.msecs) {
        initialized = true;
        lastRun = now;
        return true;
    }
    return false;
}

// Reusable per-instance non-blocking timer for structs, state machines, and helper functions
struct Timer {
    uint lastRun = 0;
    bool initialized = false;
}

bool every(ref Timer t, DurationMs d) {
    uint now = duino_millis();
    if (!t.initialized || (now - t.lastRun) >= d.msecs) {
        t.initialized = true;
        t.lastRun = now;
        return true;
    }
    return false;
}

Timer reset(ref Timer t) {
    t.lastRun = duino_millis();
    t.initialized = true;
    return t;
}

// --- Pin & UFCS Hardware Chaining ---

struct Pin {
    ubyte id;
    bool isRgb = false;
}

private __gshared ulong duino_rgb_pin_mask = 0;

private Pin markPinGpio(Pin p) {
    if (p.id < 64) {
        duino_rgb_pin_mask &= ~(cast(ulong)1 << p.id);
    }
    p.isRgb = false;
    return p;
}

private Pin markPinRgb(Pin p) {
    if (p.id < 64) {
        duino_rgb_pin_mask |= (cast(ulong)1 << p.id);
    }
    p.isRgb = true;
    return p;
}

private bool isPinRgbMode(Pin p) {
    if (p.isRgb) return true;
    if (p.id < 64) {
        return (duino_rgb_pin_mask & (cast(ulong)1 << p.id)) != 0;
    }
    return false;
}

Pin pin(ubyte id) {
    return Pin(id);
}

Pin output(Pin p) {
    duino_pin_mode(p.id, OUTPUT);
    return markPinGpio(p);
}

Pin input(Pin p) {
    duino_pin_mode(p.id, INPUT);
    return markPinGpio(p);
}

Pin pullup(Pin p) {
    duino_pin_mode(p.id, INPUT_PULLUP);
    return markPinGpio(p);
}

Pin pulldown(Pin p) {
    duino_pin_mode(p.id, INPUT_PULLDOWN);
    return markPinGpio(p);
}

Pin openDrain(Pin p) {
    duino_pin_mode(p.id, OUTPUT_OPEN_DRAIN);
    return markPinGpio(p);
}

Pin high(Pin p) {
    duino_digital_write(p.id, HIGH);
    return markPinGpio(p);
}

Pin low(Pin p) {
    duino_digital_write(p.id, LOW);
    return markPinGpio(p);
}

Pin on(Pin p) {
    duino_digital_write(p.id, HIGH);
    return markPinGpio(p);
}

Pin write(Pin p, bool state) {
    duino_digital_write(p.id, state ? HIGH : LOW);
    return markPinGpio(p);
}

Pin write(Pin p, int state) {
    duino_digital_write(p.id, state ? HIGH : LOW);
    return markPinGpio(p);
}

Pin toggle(Pin p) {
    int cur = duino_digital_read(p.id);
    duino_digital_write(p.id, cur ? LOW : HIGH);
    return p;
}

Pin pwm(Pin p, int duty) {
    duino_analog_write(p.id, duty);
    return p;
}

Pin pwmPercent(Pin p, int pct) {
    if (pct < 0) pct = 0;
    if (pct > 100) pct = 100;
    duino_analog_write(p.id, (pct * 255) / 100);
    return p;
}

Pin pwmConfig(Pin p, uint freq = 5000, ubyte bits = 8) {
    duino_pwm_config(p.id, freq, bits);
    return p;
}

Pin tone(Pin p, uint freqHz, uint durationMs = 0) {
    duino_tone(p.id, freqHz, durationMs);
    return p;
}

Pin noTone(Pin p) {
    duino_no_tone(p.id);
    return p;
}

Pin servoUs(Pin p, uint pulseWidthUs) {
    if (pulseWidthUs < 400) pulseWidthUs = 400;
    if (pulseWidthUs > 2600) pulseWidthUs = 2600;
    duino_pin_mode(p.id, OUTPUT);
    duino_digital_write(p.id, HIGH);
    duino_delay_us(pulseWidthUs);
    duino_digital_write(p.id, LOW);
    return p;
}

Pin servoAngle(Pin p, int degrees) {
    if (degrees < 0) degrees = 0;
    if (degrees > 180) degrees = 180;
    uint us = cast(uint)(500 + ((degrees * 2000) / 180));
    return servoUs(p, us);
}

Pin shiftOut(Pin dataPin, Pin clockPin, ubyte val, bool msbFirst = true) {
    duino_shift_out(dataPin.id, clockPin.id, msbFirst ? 1 : 0, val);
    return dataPin;
}

Pin onRise(Pin p, IsrCallback cb) {
    duino_attach_interrupt(p.id, cb, RISING);
    return p;
}

Pin onFall(Pin p, IsrCallback cb) {
    duino_attach_interrupt(p.id, cb, FALLING);
    return p;
}

Pin onChange(Pin p, IsrCallback cb) {
    duino_attach_interrupt(p.id, cb, CHANGE);
    return p;
}

Pin detachInterrupt(Pin p) {
    duino_detach_interrupt(p.id);
    return p;
}

void wait(uint msVal) {
    duino_delay(msVal);
}

void wait(DurationMs d) {
    duino_delay(d.msecs);
}

void wait(DurationUs d) {
    duino_delay_us(d.usecs);
}

Pin wait(Pin p, uint msVal) {
    duino_delay(msVal);
    return p;
}

Pin wait(Pin p, DurationMs d) {
    duino_delay(d.msecs);
    return p;
}

Pin wait(Pin p, DurationUs d) {
    duino_delay_us(d.usecs);
    return p;
}

Pin waitUs(Pin p, uint usVal) {
    duino_delay_us(usVal);
    return p;
}

int read(Pin p) {
    return duino_digital_read(p.id);
}

int analogRead(Pin p) {
    return duino_analog_read(p.id);
}

int readMv(Pin p) {
    return duino_analog_read_mv(p.id);
}

float readVolts(Pin p) {
    return cast(float)duino_analog_read_mv(p.id) * 0.001f;
}

int touchRead(Pin p) {
    return duino_touch_read(p.id);
}

bool isHigh(Pin p) {
    return duino_digital_read(p.id) != 0;
}

bool isLow(Pin p) {
    return duino_digital_read(p.id) == 0;
}

bool pressed(Pin p, bool activeLow = true) {
    int v = duino_digital_read(p.id);
    return activeLow ? (v == 0) : (v != 0);
}

struct Debounce {
    uint lastChangeMs = 0;
    bool lastRaw = false;
    bool stable = false;
    bool initialized = false;
}

bool pressed(ref Debounce db, Pin p, DurationMs settle = DurationMs(25), bool activeLow = true) {
    bool raw = p.pressed(activeLow);
    uint now = duino_millis();
    if (!db.initialized) {
        db.initialized = true;
        db.lastRaw = raw;
        db.stable = raw;
        db.lastChangeMs = now;
        return raw;
    }
    if (raw != db.lastRaw) {
        db.lastRaw = raw;
        db.lastChangeMs = now;
    } else if ((now - db.lastChangeMs) >= settle.msecs) {
        db.stable = raw;
    }
    return db.stable;
}

bool debounced(string file = __FILE__, size_t line = __LINE__)(Pin p, DurationMs settle = DurationMs(25), bool activeLow = true) {
    static Debounce db;
    return db.pressed(p, settle, activeLow);
}

// Non-blocking pulse measurement (capped at 25ms default instead of Arduino's 1000ms freeze)
uint pulseUs(Pin p, ubyte state = HIGH, uint timeoutUs = 25_000) {
    return duino_pulse_in(p.id, state, timeoutUs);
}

// Read incoming PWM signal duty cycle as 0..100% (non-blocking 25ms default timeout)
int pwmReadPercent(Pin p, uint timeoutUs = 25_000) {
    uint highUs = duino_pulse_in(p.id, HIGH, timeoutUs);
    if (highUs == 0) {
        return duino_digital_read(p.id) ? 100 : 0;
    }
    uint lowUs = duino_pulse_in(p.id, LOW, timeoutUs);
    if (lowUs == 0) {
        return 100;
    }
    uint period = highUs + lowUs;
    return cast(int)((highUs * 100) / period);
}

// Read incoming PWM signal frequency in Hz (non-blocking 25ms default timeout)
int pwmReadHz(Pin p, uint timeoutUs = 25_000) {
    uint highUs = duino_pulse_in(p.id, HIGH, timeoutUs);
    if (highUs == 0) return 0;
    uint lowUs = duino_pulse_in(p.id, LOW, timeoutUs);
    if (lowUs == 0) return 0;
    uint period = highUs + lowUs;
    return period > 0 ? cast(int)(1_000_000 / period) : 0;
}

// --- Dedicated Hardware PWM Handle (`auto m = pwm(5, 5000, 8); m.duty(128).wait(200).percent(50)`) ---

struct Pwm {
    uint id;
    uint freq = 5000;
    uint bits = 8;
}

Pwm pwm(ubyte id, uint freq = 5000, ubyte bits = 8) {
    return Pwm(id, freq, bits);
}

Pwm begin(Pwm p) {
    duino_pwm_config(cast(ubyte)p.id, p.freq, cast(ubyte)p.bits);
    return p;
}

Pwm duty(Pwm p, int val) {
    duino_pwm_config(cast(ubyte)p.id, p.freq, cast(ubyte)p.bits);
    duino_analog_write(cast(ubyte)p.id, val);
    return p;
}

Pwm percent(Pwm p, float pct) {
    if (pct < 0.0f) pct = 0.0f;
    if (pct > 100.0f) pct = 100.0f;
    duino_pwm_config(cast(ubyte)p.id, p.freq, cast(ubyte)p.bits);
    int maxDuty = (1 << p.bits) - 1;
    int val = cast(int)((pct * cast(float)maxDuty) * 0.01f + 0.5f);
    duino_analog_write(cast(ubyte)p.id, val);
    return p;
}

Pwm off(Pwm p) {
    duino_analog_write(cast(ubyte)p.id, 0);
    return p;
}

Pwm wait(Pwm p, uint msVal) {
    duino_delay(msVal);
    return p;
}

Pwm wait(Pwm p, DurationMs d) {
    duino_delay(d.msecs);
    return p;
}

Pwm wait(Pwm p, DurationUs d) {
    duino_delay_us(d.usecs);
    return p;
}

// Ultrasonic distance helper in centimeters (returns 0 on timeout in <=25ms, never freezes for 1s)
int distanceCm(Pin echoPin, Pin trigPin, uint timeoutUs = 25_000) {
    trigPin.output.low;
    duino_pin_pulse_trig(trigPin.id);
    uint us = duino_pulse_in(echoPin.id, HIGH, timeoutUs);
    return cast(int)(us / 58);
}

private void duino_pin_pulse_trig(ubyte id) {
    duino_digital_write(id, HIGH);
    uint start = duino_micros();
    while ((duino_micros() - start) < 10) {}
    duino_digital_write(id, LOW);
}

// --- Addressable RGB / NeoPixel UFCS (`pin(48).rgb(255, 0, 0).wait(200)` or `.red`, `.green`, `.blue`, `.off`) ---

Pin rgb(Pin p, ubyte r, ubyte g, ubyte b) {
    duino_rgb_write(p.id, r, g, b);
    return markPinRgb(p);
}

Pin red(Pin p, ubyte brightness = 32) {
    duino_rgb_write(p.id, brightness, 0, 0);
    return markPinRgb(p);
}

Pin green(Pin p, ubyte brightness = 32) {
    duino_rgb_write(p.id, 0, brightness, 0);
    return markPinRgb(p);
}

Pin blue(Pin p, ubyte brightness = 32) {
    duino_rgb_write(p.id, 0, 0, brightness);
    return markPinRgb(p);
}

Pin purple(Pin p, ubyte brightness = 32) {
    duino_rgb_write(p.id, brightness, 0, brightness);
    return markPinRgb(p);
}

Pin cyan(Pin p, ubyte brightness = 32) {
    duino_rgb_write(p.id, 0, brightness, brightness);
    return markPinRgb(p);
}

Pin yellow(Pin p, ubyte brightness = 32) {
    duino_rgb_write(p.id, brightness, brightness, 0);
    return markPinRgb(p);
}

Pin off(Pin p) {
    if (isPinRgbMode(p)) {
        duino_rgb_write(p.id, 0, 0, 0);
    } else {
        duino_digital_write(p.id, LOW);
    }
    return p;
}

// --- ADC & Sensor Data Pipelines ---

struct Adc {
    ubyte id;
}

Adc adc(ubyte id) {
    return Adc(id);
}

int read(Adc a) {
    return duino_analog_read(a.id);
}

int readMv(Adc a) {
    return duino_analog_read_mv(a.id);
}

float readVolts(Adc a) {
    return cast(float)duino_analog_read_mv(a.id) * 0.001f;
}

Adc resolution(Adc a, ubyte bits) {
    duino_analog_resolution(bits);
    return a;
}

float toVolts(int rawAdc, int maxAdc = 4095, float vRef = 3.3f) {
    if (maxAdc <= 0) return 0.0f;
    return (cast(float)rawAdc * vRef) / cast(float)maxAdc;
}

int mapRange(int val, int inMin, int inMax, int outMin, int outMax) {
    if (inMax == inMin) return outMin;
    return outMin + ((val - inMin) * (outMax - outMin)) / (inMax - inMin);
}

float mapRange(int val, int inMin, int inMax, float outMin, float outMax) {
    if (inMax == inMin) return outMin;
    return outMin + (cast(float)(val - inMin) * (outMax - outMin)) / cast(float)(inMax - inMin);
}

float mapRange(float val, float inMin, float inMax, float outMin, float outMax) {
    if (inMax == inMin) return outMin;
    return outMin + ((val - inMin) * (outMax - outMin)) / (inMax - inMin);
}

int clamp(int val, int minVal, int maxVal) {
    if (val < minVal) return minVal;
    if (val > maxVal) return maxVal;
    return val;
}

float clamp(float val, float minVal, float maxVal) {
    if (val < minVal) return minVal;
    if (val > maxVal) return maxVal;
    return val;
}

int log(int val, const(char)* prefix = null) {
    if (prefix !is null) duino_serial_print_str(prefix);
    duino_serial_println_int(val);
    return val;
}

uint log(uint val, const(char)* prefix = null) {
    if (prefix !is null) duino_serial_print_str(prefix);
    duino_serial_println_int(cast(int)val);
    return val;
}

ubyte log(ubyte val, const(char)* prefix = null) {
    if (prefix !is null) duino_serial_print_str(prefix);
    duino_serial_println_int(cast(int)val);
    return val;
}

bool log(bool val, const(char)* prefix = null) {
    if (prefix !is null) duino_serial_print_str(prefix);
    duino_serial_println_str(val ? "true" : "false");
    return val;
}

float log(float val, const(char)* prefix = null, int decimals = 2) {
    if (prefix !is null) duino_serial_print_str(prefix);
    duino_serial_println_float(val, decimals);
    return val;
}

// --- Live Serial Plotter UFCS (`pin(3).readVolts.plot("Pin 3 V")`, `plotXY`, `plotXYZ`) ---
// Emits Teleplot-compatible `>Name:Value` frames and returns the value unchanged for chaining.

int plot(int val, const(char)* channel = "CH1") {
    duino_serial_print_str(">");
    duino_serial_print_str(channel !is null ? channel : "CH1");
    duino_serial_print_str(":");
    duino_serial_println_int(val);
    return val;
}

uint plot(uint val, const(char)* channel = "CH1") {
    duino_serial_print_str(">");
    duino_serial_print_str(channel !is null ? channel : "CH1");
    duino_serial_print_str(":");
    duino_serial_println_int(cast(int)val);
    return val;
}

ubyte plot(ubyte val, const(char)* channel = "CH1") {
    duino_serial_print_str(">");
    duino_serial_print_str(channel !is null ? channel : "CH1");
    duino_serial_print_str(":");
    duino_serial_println_int(cast(int)val);
    return val;
}

bool plot(bool val, const(char)* channel = "CH1") {
    duino_serial_print_str(">");
    duino_serial_print_str(channel !is null ? channel : "CH1");
    duino_serial_print_str(":");
    duino_serial_println_int(val ? 1 : 0);
    return val;
}

float plot(float val, const(char)* channel = "CH1", int decimals = 3) {
    duino_serial_print_str(">");
    duino_serial_print_str(channel !is null ? channel : "CH1");
    duino_serial_print_str(":");
    duino_serial_println_float(val, decimals);
    return val;
}

void plotXY(float x, float y, const(char)* label = "XY", int decimals = 3) {
    const(char)* name = label !is null ? label : "XY";
    duino_serial_print_str(">");
    duino_serial_print_str(name);
    duino_serial_print_str(".X:");
    duino_serial_print_float(x, decimals);
    duino_serial_print_str(",");
    duino_serial_print_str(name);
    duino_serial_print_str(".Y:");
    duino_serial_println_float(y, decimals);
}

void plotXYZ(float x, float y, float z, const(char)* label = "XYZ", int decimals = 3) {
    const(char)* name = label !is null ? label : "XYZ";
    duino_serial_print_str(">");
    duino_serial_print_str(name);
    duino_serial_print_str(".X:");
    duino_serial_print_float(x, decimals);
    duino_serial_print_str(",");
    duino_serial_print_str(name);
    duino_serial_print_str(".Y:");
    duino_serial_print_float(y, decimals);
    duino_serial_print_str(",");
    duino_serial_print_str(name);
    duino_serial_print_str(".Z:");
    duino_serial_println_float(z, decimals);
}

private void duino_dbg_print_value(T)(T val) {
    static if (is(T == struct)) {
        duino_serial_print_str((T.stringof ~ " { ").ptr);
        static foreach (i, _; val.tupleof) {
            static if (i > 0) {
                duino_serial_print_str(", ");
            }
            duino_serial_print_str((__traits(identifier, val.tupleof[i]) ~ "=").ptr);
            duino_dbg_print_value(val.tupleof[i]);
        }
        duino_serial_print_str(" }");
    } else static if (is(T == E[N], E, size_t N)) {
        duino_serial_print_str("[");
        static foreach (idx; 0 .. N) {
            static if (idx > 0) duino_serial_print_str(", ");
            duino_dbg_print_value(val[idx]);
        }
        duino_serial_print_str("]");
    } else static if (is(T == bool)) {
        duino_serial_print_str(val ? "true" : "false");
    } else static if (is(T == float) || is(T == double)) {
        duino_serial_print_float(cast(float)val, 3);
    } else static if (is(T : const(char)*)) {
        duino_serial_print_str(val !is null ? val : "(null)");
    } else static if (is(T : long)) {
        duino_serial_print_int(cast(int)val);
    } else {
        duino_serial_print_str("?");
    }
}

T dbg(T)(T val, const(char)* label = null) {
    if (label !is null) {
        duino_serial_print_str(label);
        duino_serial_print_str(": ");
    }
    duino_dbg_print_value(val);
    duino_serial_println_str("");
    return val;
}

// --- Non-Blocking Serial (`serial(115200).println(...)`, `serial.available`, `serial.readByte`) ---

struct SerialPort {
    uint baud = 115200;
}

private __gshared bool duino_serial_started = false;
private __gshared uint duino_serial_cur_baud = 0;

private void duino_serial_ensure_started(uint baud) {
    if (!duino_serial_started || duino_serial_cur_baud != baud) {
        duino_serial_started = true;
        duino_serial_cur_baud = baud;
        duino_serial_begin(baud);
    }
}

SerialPort serial(uint baud = 115200) {
    if (!__ctfe) {
        duino_serial_ensure_started(baud);
    }
    return SerialPort(baud);
}

SerialPort waitForHost(SerialPort s, uint timeoutMs = 1500) {
    duino_serial_ensure_started(s.baud);
    duino_serial_wait_host(timeoutMs);
    return s;
}

bool available(SerialPort s) {
    duino_serial_ensure_started(s.baud);
    return duino_serial_available() > 0;
}

int readByte(SerialPort s) {
    duino_serial_ensure_started(s.baud);
    if (duino_serial_available() <= 0) return -1;
    return duino_serial_read();
}

SerialPort print(SerialPort s, const(char)* msg) {
    duino_serial_ensure_started(s.baud);
    duino_serial_print_str(msg);
    return s;
}

SerialPort print(SerialPort s, int v) {
    duino_serial_ensure_started(s.baud);
    duino_serial_print_int(v);
    return s;
}

SerialPort println(SerialPort s, const(char)* msg) {
    duino_serial_ensure_started(s.baud);
    duino_serial_println_str(msg);
    return s;
}

SerialPort println(SerialPort s, int v) {
    duino_serial_ensure_started(s.baud);
    duino_serial_println_int(v);
    return s;
}

SerialPort print(SerialPort s, float v, int decimals = 2) {
    duino_serial_ensure_started(s.baud);
    duino_serial_print_float(v, decimals);
    return s;
}

SerialPort println(SerialPort s, float v, int decimals = 2) {
    duino_serial_ensure_started(s.baud);
    duino_serial_println_float(v, decimals);
    return s;
}

// --- Non-Blocking I2C (`i2c.begin`, `i2c.ping(0x76)`, `i2c.device(0x76).readBytes!2(0xFA)`) ---
// Guaranteed <= 5ms hardware timeout so a loose SDA/SCL wire never hangs loop()

struct I2CBus {
    int sda = -1;
    int scl = -1;
    uint hz = 400_000;
}

struct I2CDevice {
    ubyte addr;
    int sda = -1;
    int scl = -1;
    uint hz = 400_000;
}

private __gshared bool duino_i2c_started = false;
private __gshared int duino_i2c_cur_sda = -1;
private __gshared int duino_i2c_cur_scl = -1;
private __gshared uint duino_i2c_cur_hz = 0;

private void duino_i2c_ensure_started(int sda, int scl, uint hz, bool updateHz = true) {
    bool hasPins = (sda != -1 || scl != -1);
    bool pinsChanged = hasPins && (sda != duino_i2c_cur_sda || scl != duino_i2c_cur_scl);
    bool hzChanged = updateHz && hz != duino_i2c_cur_hz;
    if (!duino_i2c_started || pinsChanged || hzChanged) {
        duino_i2c_started = true;
        if (hasPins) {
            duino_i2c_cur_sda = sda;
            duino_i2c_cur_scl = scl;
        }
        if (updateHz || duino_i2c_cur_hz == 0) {
            duino_i2c_cur_hz = hz;
        }
        duino_i2c_begin(duino_i2c_cur_sda, duino_i2c_cur_scl, duino_i2c_cur_hz);
    }
}

I2CBus i2c(int sda = -1, int scl = -1, uint hz = 400_000) {
    if (__ctfe) {
        return I2CBus(sda, scl, hz);
    }
    duino_i2c_ensure_started(sda, scl, hz, true);
    return I2CBus(duino_i2c_cur_sda, duino_i2c_cur_scl, duino_i2c_cur_hz);
}

I2CBus begin(I2CBus bus, uint hz = 400_000) {
    duino_i2c_started = true;
    if (bus.sda != -1 || bus.scl != -1) {
        duino_i2c_cur_sda = bus.sda;
        duino_i2c_cur_scl = bus.scl;
    }
    duino_i2c_cur_hz = hz;
    duino_i2c_begin(duino_i2c_cur_sda, duino_i2c_cur_scl, hz);
    return I2CBus(duino_i2c_cur_sda, duino_i2c_cur_scl, hz);
}

I2CDevice device(I2CBus bus, ubyte addr) {
    return I2CDevice(addr, bus.sda, bus.scl, bus.hz);
}

bool ping(I2CBus bus, ubyte addr) {
    duino_i2c_ensure_started(bus.sda, bus.scl, bus.hz, false);
    return duino_i2c_ping(addr) != 0;
}

bool ping(I2CDevice dev) {
    duino_i2c_ensure_started(dev.sda, dev.scl, dev.hz, false);
    return duino_i2c_ping(dev.addr) != 0;
}

private const(char)* duino_i2c_hint(ubyte addr) {
    switch (addr) {
        case 0x20: .. case 0x27:
            return " (e.g. PCF8574 LCD Backpack / IO Expander)";
        case 0x29:
            return " (e.g. VL53L0X / VL53L1X Laser Distance / TSL2591)";
        case 0x38:
            return " (e.g. AHT10 / AHT20 Temp & Humidity / FT6236 Touch)";
        case 0x39:
            return " (e.g. APDS9960 Gesture / TSL2561 Light)";
        case 0x3C:
        case 0x3D:
            return " (e.g. SSD1306 / SH1106 OLED Display)";
        case 0x40:
            return " (e.g. INA219 Current Sensor / PCA9685 Servo / HTU21D)";
        case 0x44:
        case 0x45:
            return " (e.g. SHT31 / SHT40 Temp & Humidity)";
        case 0x48: .. case 0x4B:
            return " (e.g. ADS1115 16-bit ADC / TMP102 / PCF8591)";
        case 0x50: .. case 0x57:
            return " (e.g. AT24Cxx EEPROM / MAX30102 Pulse Oximeter)";
        case 0x5A:
            return " (e.g. MLX90614 IR Thermometer / MPR121 Touch / CCS811)";
        case 0x60:
            return " (e.g. Si5351 Clock / MPL3115A2 Barometer / ATECC608)";
        case 0x68:
        case 0x69:
            return " (e.g. MPU6050 IMU / DS3231 RTC / BMI160)";
        case 0x6A:
        case 0x6B:
            return " (e.g. QMI8658C / LSM6DS3 6-Axis IMU)";
        case 0x76:
        case 0x77:
            return " (e.g. BME280 / BMP280 / BME680 Environmental Sensor)";
        default:
            return "";
    }
}

private void duino_print_hex_addr(ubyte addr) {
    enum char[16] hexDigits = "0123456789ABCDEF";
    char[5] buf = ['0', 'x', '0', '0', '\0'];
    buf[2] = hexDigits[(addr >> 4) & 0x0F];
    buf[3] = hexDigits[addr & 0x0F];
    duino_serial_print_str(buf.ptr);
}

I2CBus scan(I2CBus bus) {
    duino_i2c_ensure_started(bus.sda, bus.scl, bus.hz, false);
    serial(115200);
    duino_serial_println_str("[I2C] Scanning I2C bus (0x08..0x77)...");
    int count = 0;
    foreach (ubyte addr; 0x08 .. 0x78) {
        if (duino_i2c_ping(addr) != 0) {
            count++;
            duino_serial_print_str("[I2C] ");
            duino_print_hex_addr(addr);
            duino_serial_print_str(" found");
            duino_serial_println_str(duino_i2c_hint(addr));
        }
    }
    if (count == 0) {
        duino_serial_println_str("[I2C] No devices found — check SDA/SCL wiring and pullups.");
    } else {
        duino_serial_print_str("[I2C] Scan complete: ");
        duino_serial_print_int(count);
        duino_serial_println_str(count == 1 ? " device responding." : " devices responding.");
    }
    return bus;
}

I2CBus writeReg(I2CBus bus, ubyte addr, ubyte reg, ubyte val) {
    duino_i2c_ensure_started(bus.sda, bus.scl, bus.hz, false);
    duino_i2c_write_reg(addr, reg, val);
    return bus;
}

I2CDevice writeReg(I2CDevice dev, ubyte reg, ubyte val) {
    duino_i2c_ensure_started(dev.sda, dev.scl, dev.hz, false);
    duino_i2c_write_reg(dev.addr, reg, val);
    return dev;
}

int readReg(I2CBus bus, ubyte addr, ubyte reg) {
    duino_i2c_ensure_started(bus.sda, bus.scl, bus.hz, false);
    return duino_i2c_read_reg(addr, reg);
}

int readReg(I2CDevice dev, ubyte reg) {
    duino_i2c_ensure_started(dev.sda, dev.scl, dev.hz, false);
    return duino_i2c_read_reg(dev.addr, reg);
}

ubyte[N] readBytes(size_t N)(I2CDevice dev, ubyte reg) {
    duino_i2c_ensure_started(dev.sda, dev.scl, dev.hz, false);
    ubyte[N] buf = 0;
    duino_i2c_read_bytes(dev.addr, reg, buf.ptr, cast(uint)N);
    return buf;
}

// --- SPI (`auto spiBus = spi.begin(sck: 18, mosi: 23, miso: 19);`) ---

struct SpiBus {
    int sck = -1;
    int miso = -1;
    int mosi = -1;
}

SpiBus spi() {
    return SpiBus(-1, -1, -1);
}

SpiBus begin(SpiBus bus, int sck = -1, int miso = -1, int mosi = -1) {
    duino_spi_begin(sck, miso, mosi);
    return SpiBus(sck, miso, mosi);
}

SpiBus lock(SpiBus bus, uint hz = 1_000_000) {
    duino_spi_begin_tx(hz);
    return bus;
}

SpiBus unlock(SpiBus bus) {
    duino_spi_end_tx();
    return bus;
}

ubyte transfer(SpiBus bus, ubyte data) {
    return duino_spi_transfer(data);
}

// --- Non-Blocking Wi-Fi (`wifi.connect("SSID", "Pass")`, `wifi.isConnected`, `wifi.rssi`, `.showInfo`) ---

struct WifiManager {
    ubyte dummy;
}

WifiManager wifi() {
    return WifiManager(0);
}

WifiManager connect(WifiManager w, const(char)* ssid, const(char)* pass, bool wait = false) {
    duino_wifi_connect(ssid, pass, wait ? 1 : 0);
    return w;
}

bool isConnected(WifiManager w) {
    return duino_wifi_connected() != 0;
}

int rssi(WifiManager w) {
    return duino_wifi_rssi();
}

WifiManager showInfo(WifiManager w) {
    duino_wifi_show_info();
    return w;
}

// --- ESP-NOW (`espNow.init`, `msg.broadcast`, `msg.sendTo(mac)`) ---

struct EspNow {
    ubyte dummy;
    EspNow init() @nogc nothrow {
        duino_espnow_init();
        return this;
    }
}

EspNow espNow() {
    return EspNow(0);
}

EspNow begin(EspNow e) {
    duino_espnow_init();
    return e;
}

T broadcast(T)(T val) {
    static assert(T.sizeof <= 250, "ESP-NOW packet size must be <= 250 bytes");
    duino_espnow_send(null, cast(const(ubyte)*)&val, cast(uint)T.sizeof);
    return val;
}

T sendTo(T)(T val, ubyte[6] mac) {
    static assert(T.sizeof <= 250, "ESP-NOW packet size must be <= 250 bytes");
    duino_espnow_send(mac.ptr, cast(const(ubyte)*)&val, cast(uint)T.sizeof);
    return val;
}

bool available(EspNow e) {
    return duino_espnow_available() != 0;
}

bool recv(T)(EspNow e, ref T outPacket) {
    static assert(T.sizeof <= 250, "ESP-NOW packet size must be <= 250 bytes");
    return duino_espnow_recv(cast(ubyte*)&outPacket, cast(uint)T.sizeof, null) == cast(int)T.sizeof;
}

bool recvFrom(T)(EspNow e, ref T outPacket, ref ubyte[6] senderMac) {
    static assert(T.sizeof <= 250, "ESP-NOW packet size must be <= 250 bytes");
    return duino_espnow_recv(cast(ubyte*)&outPacket, cast(uint)T.sizeof, senderMac.ptr) == cast(int)T.sizeof;
}

// --- Non-Volatile Storage (`nvs.putInt("boot", 1)`, `nvs.getInt("boot", 0)`, `cfg.save("cfg")`, `cfg.load("cfg")`) ---

struct NvsStorage {
    ubyte dummy;
}

NvsStorage nvs() {
    return NvsStorage(0);
}

NvsStorage putInt(NvsStorage s, const(char)* key, int val) {
    duino_nvs_put_int(key, val);
    return s;
}

int getInt(NvsStorage s, const(char)* key, int defaultVal = 0) {
    return duino_nvs_get_int(key, defaultVal);
}

NvsStorage putFloat(NvsStorage s, const(char)* key, float val) {
    duino_nvs_put_float(key, val);
    return s;
}

float getFloat(NvsStorage s, const(char)* key, float defaultVal = 0.0f) {
    return duino_nvs_get_float(key, defaultVal);
}

T save(T)(T val, const(char)* key = "data") {
    static assert(T.sizeof <= 256, "NVS struct size must be <= 256 bytes");
    duino_nvs_write_bytes(key, cast(const(ubyte)*)&val, cast(uint)T.sizeof);
    return val;
}

T load(T)(ref T target, const(char)* key = "data") {
    static assert(T.sizeof <= 256, "NVS struct size must be <= 256 bytes");
    duino_nvs_read_bytes(key, cast(ubyte*)&target, cast(uint)T.sizeof);
    return target;
}

// --- Hardware Watchdog (`watchdog.enable(5.seconds)`, `watchdog.feed`, `watchdog.disable`) ---

struct Watchdog {
    ubyte dummy;
}

Watchdog watchdog() {
    return Watchdog(0);
}

Watchdog enable(Watchdog w, DurationMs timeout = DurationMs(5000)) {
    duino_wdt_enable(timeout.msecs);
    return w;
}

Watchdog feed(Watchdog w) {
    duino_wdt_feed();
    return w;
}

Watchdog disable(Watchdog w) {
    duino_wdt_disable();
    return w;
}

// --- Power Management & Deep Sleep (`power.deepSleep(10.seconds)`) ---

struct PowerManager {
    ubyte dummy;
}

PowerManager power() {
    return PowerManager(0);
}

void deepSleep(PowerManager p, DurationMs duration) {
    duino_deep_sleep_ms(duration.msecs);
}

// --- System Telemetry (`sys.freeHeap`, `sys.uptimeMs`, `sys.uptimeSeconds`) ---

struct SystemInfo {
    ubyte dummy;
}

SystemInfo sys() {
    return SystemInfo(0);
}

uint freeHeap(SystemInfo s) {
    return duino_free_heap();
}

uint uptimeMs(SystemInfo s) {
    return duino_millis();
}

uint uptimeSeconds(SystemInfo s) {
    return duino_millis() / 1000;
}

// --- Zero-Allocation Embedded Data Structures, Filters, PID, String Builder & CRC ---

struct RingBuffer(T, size_t N = 16) {
    static assert(N > 0 && N <= 4096, "RingBuffer capacity N must be in 1..4096");
    T[N] data;
    uint head = 0;
    uint tail = 0;
    uint count = 0;

    bool push(T val) @nogc nothrow {
        if (count >= N) return false;
        data[head] = val;
        head = cast(uint)((head + 1) % N);
        count++;
        return true;
    }

    bool pop(ref T outVal) @nogc nothrow {
        if (count == 0) return false;
        outVal = data[tail];
        tail = cast(uint)((tail + 1) % N);
        count--;
        return true;
    }

    uint len() const @nogc nothrow { return count; }
    bool empty() const @nogc nothrow { return count == 0; }
    bool full() const @nogc nothrow { return count >= N; }
    void clear() @nogc nothrow { head = 0; tail = 0; count = 0; }
}

struct MovingAverage(size_t N = 8) {
    static assert(N > 0 && N <= 256, "MovingAverage window N must be in 1..256");
    float[N] samples = 0.0f;
    uint index = 0;
    uint count = 0;
    float sum = 0.0f;
}

float feed(size_t N)(ref MovingAverage!N ma, float sample) {
    if (ma.count >= N) {
        ma.sum -= ma.samples[ma.index];
    } else {
        ma.count++;
    }
    ma.samples[ma.index] = sample;
    ma.sum += sample;
    ma.index = cast(uint)((ma.index + 1) % N);
    return ma.count > 0 ? (ma.sum / cast(float)ma.count) : sample;
}

float value(size_t N)(ref const MovingAverage!N ma) {
    return ma.count > 0 ? (ma.sum / cast(float)ma.count) : 0.0f;
}

void reset(size_t N)(ref MovingAverage!N ma) {
    ma.index = 0;
    ma.count = 0;
    ma.sum = 0.0f;
}

struct Pid {
    float kp = 1.0f;
    float ki = 0.0f;
    float kd = 0.0f;
    float minOut = 0.0f;
    float maxOut = 255.0f;
    float integral = 0.0f;
    float prevError = 0.0f;
    uint lastMs = 0;
    bool initialized = false;
}

Pid pid()(float kp, float ki = 0.0f, float kd = 0.0f, float minOut = 0.0f, float maxOut = 255.0f) {
    return Pid(kp, ki, kd, minOut, maxOut);
}

float compute()(ref Pid p, float setpoint, float measured) {
    uint now = duino_millis();
    float err = setpoint - measured;
    float dt = 0.01f;
    if (p.initialized && now > p.lastMs) {
        dt = cast(float)(now - p.lastMs) * 0.001f;
    }
    p.lastMs = now;
    p.integral += err * dt;
    if (p.ki > 0.0f) {
        float maxInt = p.maxOut / p.ki;
        float minInt = p.minOut / p.ki;
        if (p.integral > maxInt) p.integral = maxInt;
        if (p.integral < minInt) p.integral = minInt;
    }
    float deriv = p.initialized && dt > 0.0f ? ((err - p.prevError) / dt) : 0.0f;
    p.prevError = err;
    p.initialized = true;
    float outVal = (p.kp * err) + (p.ki * p.integral) + (p.kd * deriv);
    if (outVal < p.minOut) outVal = p.minOut;
    if (outVal > p.maxOut) outVal = p.maxOut;
    return outVal;
}

Pid reset()(ref Pid p) {
    p.integral = 0.0f;
    p.prevError = 0.0f;
    p.initialized = false;
    return p;
}

struct StrBuf(size_t N = 64) {
    static assert(N >= 4 && N <= 1024, "StrBuf capacity N must be in 4..1024");
    char[N] buf = 0;
    uint len = 0;

    ref StrBuf!N clear() return @nogc nothrow {
        buf[0] = '\0';
        len = 0;
        return this;
    }

    ref StrBuf!N put(const(char)* s) return @nogc nothrow {
        if (s is null) return this;
        while (*s != '\0' && len + 1 < N) {
            buf[len++] = *s++;
        }
        buf[len] = '\0';
        return this;
    }

    ref StrBuf!N put(uint v) return @nogc nothrow {
        char[12] tmp = 0;
        int idx = 0;
        if (v == 0) {
            tmp[idx++] = '0';
        } else {
            while (v > 0 && idx < 11) {
                tmp[idx++] = cast(char)('0' + (v % 10));
                v /= 10;
            }
        }
        while (idx > 0 && len + 1 < N) {
            buf[len++] = tmp[--idx];
        }
        buf[len] = '\0';
        return this;
    }

    ref StrBuf!N put(int v) return @nogc nothrow {
        if (v < 0) {
            if (len + 1 < N) buf[len++] = '-';
            buf[len] = '\0';
            uint uv = (v == int.min) ? 2147483648U : cast(uint)(-v);
            return put(uv);
        }
        return put(cast(uint)v);
    }

    ref StrBuf!N put(float v, int decimals = 2) return @nogc nothrow {
        if (v < 0.0f) {
            if (len + 1 < N) buf[len++] = '-';
            buf[len] = '\0';
            v = -v;
        }
        int whole = cast(int)v;
        put(whole);
        if (decimals > 0 && len + 1 < N) {
            buf[len++] = '.';
            float frac = v - cast(float)whole;
            foreach (_; 0 .. decimals) {
                frac *= 10.0f;
                int d = cast(int)(frac + 0.0001f);
                if (d < 0) d = 0;
                if (d > 9) d = 9;
                if (len + 1 < N) buf[len++] = cast(char)('0' + d);
                frac -= cast(float)d;
            }
            buf[len] = '\0';
        }
        return this;
    }

    const(char)* cstr() const return @nogc nothrow {
        return buf.ptr;
    }
}

StrBuf!N strBuf(size_t N = 64)() {
    StrBuf!N b;
    return b;
}

ubyte crc8()(const(ubyte)* data, uint len) {
    ubyte crc = 0;
    if (data is null) return 0;
    foreach (i; 0 .. len) {
        ubyte inByte = data[i];
        foreach (_; 0 .. 8) {
            ubyte mix = (crc ^ inByte) & 0x01;
            crc >>= 1;
            if (mix) crc ^= 0x8C;
            inByte >>= 1;
        }
    }
    return crc;
}

ubyte crc8(T)(T val) {
    return crc8()(cast(const(ubyte)*)&val, cast(uint)T.sizeof);
}

ushort crc16()(const(ubyte)* data, uint len) {
    ushort crc = 0xFFFF;
    if (data is null) return crc;
    foreach (i; 0 .. len) {
        crc ^= cast(ushort)data[i];
        foreach (_; 0 .. 8) {
            if (crc & 1) crc = cast(ushort)((crc >> 1) ^ 0xA001);
            else crc >>= 1;
        }
    }
    return crc;
}

ushort crc16(T)(T val) {
    return crc16()(cast(const(ubyte)*)&val, cast(uint)T.sizeof);
}

// --- Zero-Boilerplate Entry Mixin (`mixin DuinoMain;`) ---
// Both `void setup()` and `void loop()` are mandatory, while user sketches
// and custom modules do NOT need to write `@nogc nothrow:` boilerplate (`F12`).

mixin template DuinoMain() {
    extern(C) void duino_entry_setup() {
        setup();
    }
    extern(C) void duino_entry_loop() {
        loop();
    }
}
