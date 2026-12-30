module builder;

import catalog : allCuratedLibraries, CuratedLibrary, findCuratedLibrary, generateLibraryBridgeFiles, sanitizeLibSlug;
import detect : boardHardwareId, DetectedBoard, findArduinoCli, findEsptool, isMacAddressString,
    isTermuxUsbPort, startTermuxUsbBridge, TermuxUsbBridge;
import project : duinoRootDir, DuinoProject, formatConfigLabel, GitLibSpec, isProjectLocked, projectToJson;
import std.algorithm : canFind, endsWith, min, startsWith;
import std.array : array, join, replicate;
import std.conv : to;
import std.file : copy, dirEntries, exists, getcwd, isDir, isFile, mkdirRecurse, readText, remove, rmdirRecurse, SpanMode, tempDir, writeFile = write;
import std.format : format;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : absolutePath, baseName, buildPath, dirName;
import std.process : environment, execute, pipeProcess, Redirect, spawnProcess, wait;
import std.regex : matchAll, matchFirst, regex, replaceAll;
import std.stdio : File, stderr, stdout, write, writef, writefln, writeln;
import std.string : indexOf, lineSplitter, replace, split, strip, toLower;

string buildInoBridge(bool includeWire, bool includeWifi, bool includeSpi = false, bool includeEspNow = false, bool includeNvs = false) {
    string hdr =
`#include <Arduino.h>
#include <stdint.h>
#include <string.h>
`;
    if (includeWire) {
        hdr ~= "#include <Wire.h>\n";
    }
    if (includeSpi) {
        hdr ~= "#include <SPI.h>\n";
    }
    if (includeWifi || includeEspNow) {
        hdr ~= "#if defined(ARDUINO_ARCH_ESP32)\n#include <WiFi.h>\n#endif\n";
    }
    if (includeEspNow) {
        hdr ~= "#if defined(ARDUINO_ARCH_ESP32)\n#include <esp_now.h>\n#endif\n";
    }
    if (includeNvs) {
        hdr ~= "#if defined(ARDUINO_ARCH_ESP32)\n#include <Preferences.h>\n#elif __has_include(<EEPROM.h>)\n#include <EEPROM.h>\n#endif\n";
    }
    hdr ~= "#if defined(ARDUINO_ARCH_ESP32) && __has_include(<esp_task_wdt.h>)\n#include <esp_task_wdt.h>\n#elif defined(ARDUINO_ARCH_AVR) && __has_include(<avr/wdt.h>)\n#include <avr/wdt.h>\n#endif\n";

    string body = `
extern "C" void duino_entry_setup();
extern "C" void duino_entry_loop();

#if defined(ARDUINO_ARCH_ESP32)
static uint64_t duino_pwm_pin_mask = 0ULL;
static inline void duino_detach_pwm_if_active(uint8_t pin) {
  if (pin < 64 && (duino_pwm_pin_mask & (1ULL << pin))) {
    duino_pwm_pin_mask &= ~(1ULL << pin);
#if defined(ESP_ARDUINO_VERSION_MAJOR) && ESP_ARDUINO_VERSION_MAJOR >= 3
    ledcDetach(pin);
#endif
  }
}
static inline void duino_mark_pwm_active(uint8_t pin) {
  if (pin < 64) {
    duino_pwm_pin_mask |= (1ULL << pin);
  }
}
#else
static inline void duino_detach_pwm_if_active(uint8_t pin) { (void)pin; }
static inline void duino_mark_pwm_active(uint8_t pin) { (void)pin; }
#endif

extern "C" void duino_pin_mode(uint8_t pin, uint8_t mode) {
  duino_detach_pwm_if_active(pin);
  uint8_t m = INPUT;
  if (mode == 1) m = OUTPUT;
  else if (mode == 2) m = INPUT_PULLUP;
#if defined(INPUT_PULLDOWN)
  else if (mode == 3) m = INPUT_PULLDOWN;
#endif
#if defined(OUTPUT_OPEN_DRAIN)
  else if (mode == 4) m = OUTPUT_OPEN_DRAIN;
#else
  else if (mode == 4) m = OUTPUT;
#endif
  pinMode(pin, m);
}
extern "C" void duino_digital_write(uint8_t pin, uint8_t val) {
  duino_detach_pwm_if_active(pin);
  digitalWrite(pin, val);
}
extern "C" int32_t duino_digital_read(uint8_t pin) { return (int32_t)digitalRead(pin); }
extern "C" int32_t duino_analog_read(uint8_t pin) { return (int32_t)analogRead(pin); }
#if defined(ARDUINO_ARCH_RP2040)
static uint8_t duino_adc_bits = 10;
#endif
extern "C" int32_t duino_analog_read_mv(uint8_t pin) {
#if defined(ARDUINO_ARCH_ESP32)
  return (int32_t)analogReadMilliVolts(pin);
#elif defined(ARDUINO_ARCH_RP2040)
  uint32_t max_adc = (1UL << duino_adc_bits) - 1UL;
  if (max_adc == 0) max_adc = 1023UL;
  return (int32_t)(((uint32_t)analogRead(pin) * 3300UL) / max_adc);
#else
  return (int32_t)((analogRead(pin) * 5000L) / 1023L);
#endif
}
extern "C" void duino_analog_resolution(uint8_t bits) {
#if defined(ARDUINO_ARCH_ESP32)
  analogReadResolution(bits);
#elif defined(ARDUINO_ARCH_RP2040)
  if (bits >= 1 && bits <= 16) duino_adc_bits = bits;
  analogReadResolution(bits);
#else
  (void)bits;
#endif
}
extern "C" void duino_pwm_config(uint8_t pin, uint32_t freq, uint8_t bits) {
  duino_mark_pwm_active(pin);
#if defined(ARDUINO_ARCH_ESP32)
  analogWriteFrequency(pin, freq);
  analogWriteResolution(pin, bits);
#elif defined(ARDUINO_ARCH_RP2040)
  (void)pin;
  analogWriteFreq(freq);
  analogWriteResolution(bits);
#else
  (void)pin; (void)freq; (void)bits;
#endif
}
extern "C" void duino_analog_write(uint8_t pin, int32_t val) {
  duino_mark_pwm_active(pin);
  analogWrite(pin, (int)val);
}
extern "C" void duino_tone(uint8_t pin, uint32_t freq, uint32_t duration_ms) {
  if (duration_ms > 0) tone(pin, (unsigned int)freq, (unsigned long)duration_ms);
  else tone(pin, (unsigned int)freq);
}
extern "C" void duino_no_tone(uint8_t pin) { noTone(pin); }
extern "C" int32_t duino_touch_read(uint8_t pin) {
#if defined(SOC_TOUCH_SENSOR_SUPPORTED) && SOC_TOUCH_SENSOR_SUPPORTED
  return (int32_t)touchRead(pin);
#else
  return (int32_t)analogRead(pin);
#endif
}
extern "C" void duino_shift_out(uint8_t data_pin, uint8_t clock_pin, uint8_t msb_first, uint8_t val) {
  shiftOut(data_pin, clock_pin, msb_first ? MSBFIRST : LSBFIRST, val);
}
extern "C" void duino_attach_interrupt(uint8_t pin, void (*cb)(void), uint8_t mode) {
  auto m = CHANGE;
  if (mode == 1) m = RISING;
  else if (mode == 2) m = FALLING;
  attachInterrupt(digitalPinToInterrupt(pin), cb, m);
}
extern "C" void duino_detach_interrupt(uint8_t pin) {
  detachInterrupt(digitalPinToInterrupt(pin));
}
extern "C" void duino_delay(uint32_t ms) { delay(ms); }
extern "C" uint32_t duino_millis() { return (uint32_t)millis(); }
extern "C" uint32_t duino_micros() { return (uint32_t)micros(); }
extern "C" void duino_delay_us(uint32_t us) { delayMicroseconds(us); }

// 1. Non-blocking Serial TX & RX (0ms timeout so closed monitor or empty RX never stalls loop)
extern "C" void duino_serial_wait_host(uint32_t timeout_ms) {
#if (defined(ARDUINO_ARCH_ESP32) && ARDUINO_USB_CDC_ON_BOOT) || defined(ARDUINO_ARCH_RP2040)
  uint32_t start = millis();
  while (!Serial && (millis() - start) < timeout_ms) {
    delay(10);
  }
  if (Serial) {
    delay(50);
  }
#else
  (void)timeout_ms;
#endif
}
extern "C" void duino_serial_begin(uint32_t baud) {
  Serial.begin(baud);
  Serial.setTimeout(0);
#if defined(ARDUINO_ARCH_ESP32) && ARDUINO_USB_CDC_ON_BOOT
  Serial.setTxTimeoutMs(0);
  duino_serial_wait_host(1500);
#endif
}
extern "C" int32_t duino_serial_available() { return (int32_t)Serial.available(); }
extern "C" int32_t duino_serial_read() { return (int32_t)Serial.read(); }
extern "C" void duino_serial_print_str(const char* s) { Serial.print(s); }
extern "C" void duino_serial_println_str(const char* s) { Serial.println(s); }
extern "C" void duino_serial_print_int(int32_t v) { Serial.print(v); }
extern "C" void duino_serial_println_int(int32_t v) { Serial.println(v); }
extern "C" void duino_serial_print_float(float v, int32_t decimals) { Serial.print(v, (int)decimals); }
extern "C" void duino_serial_println_float(float v, int32_t decimals) { Serial.println(v, (int)decimals); }

// 2. Zero-library NeoPixel / RGB LED
extern "C" void duino_rgb_write(uint8_t pin, uint8_t r, uint8_t g, uint8_t b) {
#if defined(ARDUINO_ARCH_ESP32)
  rgbLedWrite(pin, r, g, b);
#else
  digitalWrite(pin, (r || g || b) ? HIGH : LOW);
#endif
}

// 3. Capped pulseIn (defaults to 25ms max instead of Arduino's 1000ms freeze)
extern "C" uint32_t duino_pulse_in(uint8_t pin, uint8_t state, uint32_t timeout_us) {
  return (uint32_t)pulseIn(pin, state, timeout_us);
}
`;

    if (includeWire) {
        body ~= `
// 4. Non-blocking I2C with strict hardware bus timeout & auto-reset on loose wire (5ms max)
extern "C" void duino_i2c_begin(int32_t sda, int32_t scl, uint32_t hz) {
#if defined(ARDUINO_ARCH_ESP32)
  if (sda >= 0 && scl >= 0) Wire.begin(sda, scl, hz);
  else Wire.begin();
  Wire.setTimeOut(5);
#elif defined(WIRE_HAS_TIMEOUT)
  (void)sda; (void)scl;
  Wire.begin();
  Wire.setClock(hz);
  Wire.setWireTimeout(5000, true);
#else
  (void)sda; (void)scl;
  Wire.begin();
  Wire.setClock(hz);
#endif
}
extern "C" int32_t duino_i2c_ping(uint8_t addr) {
  Wire.beginTransmission(addr);
  return (int32_t)(Wire.endTransmission() == 0 ? 1 : 0);
}
extern "C" int32_t duino_i2c_write_reg(uint8_t addr, uint8_t reg, uint8_t val) {
  Wire.beginTransmission(addr);
  Wire.write(reg);
  Wire.write(val);
  return (int32_t)Wire.endTransmission();
}
extern "C" int32_t duino_i2c_read_reg(uint8_t addr, uint8_t reg) {
  Wire.beginTransmission(addr);
  Wire.write(reg);
  if (Wire.endTransmission(false) != 0) return -1;
  if (Wire.requestFrom(addr, (uint8_t)1) != 1) return -1;
  return (int32_t)Wire.read();
}
extern "C" int32_t duino_i2c_read_bytes(uint8_t addr, uint8_t reg, uint8_t* buf, uint32_t len) {
  Wire.beginTransmission(addr);
  Wire.write(reg);
  if (Wire.endTransmission(false) != 0) return -1;
  uint32_t got = (uint32_t)Wire.requestFrom(addr, (uint8_t)len);
  for (uint32_t i = 0; i < got && i < len; ++i) {
    buf[i] = (uint8_t)Wire.read();
  }
  return (int32_t)got;
}
`;
    }

    if (includeSpi) {
        body ~= `
// 4b. SPI Bridge
extern "C" void duino_spi_begin(int32_t sck, int32_t miso, int32_t mosi) {
#if defined(ARDUINO_ARCH_ESP32)
  if (sck >= 0 && miso >= 0 && mosi >= 0) SPI.begin(sck, miso, mosi, -1);
  else SPI.begin();
#else
  (void)sck; (void)miso; (void)mosi;
  SPI.begin();
#endif
}
extern "C" void duino_spi_begin_tx(uint32_t hz) {
  SPI.beginTransaction(SPISettings(hz, MSBFIRST, SPI_MODE0));
}
extern "C" void duino_spi_end_tx() {
  SPI.endTransaction();
}
extern "C" uint8_t duino_spi_transfer(uint8_t val) {
  return (uint8_t)SPI.transfer(val);
}
`;
    }

    if (includeWifi) {
        body ~= `
// 5. Non-blocking Wi-Fi (background state machine, never freezes loop unless wait=1)
extern "C" void duino_wifi_connect(const char* ssid, const char* pass, uint8_t wait_for_conn) {
#if defined(ARDUINO_ARCH_ESP32)
  WiFi.mode(WIFI_STA);
  WiFi.setAutoReconnect(true);
  WiFi.begin(ssid, pass);
  if (wait_for_conn) {
    uint32_t start = millis();
    while (WiFi.status() != WL_CONNECTED && (millis() - start) < 10000) {
      delay(50);
    }
  }
#else
  (void)ssid; (void)pass; (void)wait_for_conn;
#endif
}
extern "C" int32_t duino_wifi_connected() {
#if defined(ARDUINO_ARCH_ESP32)
  return WiFi.status() == WL_CONNECTED ? 1 : 0;
#else
  return 0;
#endif
}
extern "C" int32_t duino_wifi_rssi() {
#if defined(ARDUINO_ARCH_ESP32)
  return (int32_t)WiFi.RSSI();
#else
  return 0;
#endif
}
extern "C" void duino_wifi_show_info() {
#if defined(ARDUINO_ARCH_ESP32)
  Serial.print("WiFi IP: ");
  Serial.print(WiFi.localIP());
  Serial.print(" | RSSI: ");
  Serial.print(WiFi.RSSI());
  Serial.print(" | MAC: ");
  Serial.println(WiFi.macAddress());
#endif
}
`;
    }

    if (includeEspNow) {
        body ~= `
// 5b. Bidirectional ESP-NOW Bridge (250-byte max packet validated at compile time in D)
#if defined(ARDUINO_ARCH_ESP32)
static uint8_t  duino_espnow_rx_buf[250];
static uint32_t duino_espnow_rx_len = 0;
static uint8_t  duino_espnow_rx_mac[6] = {0};
static volatile bool duino_espnow_has_rx = false;

#if defined(ESP_ARDUINO_VERSION_MAJOR) && ESP_ARDUINO_VERSION_MAJOR >= 3
static void duino_espnow_on_recv(const esp_now_recv_info_t* info, const uint8_t* data, int len) {
  if (!data || len <= 0) return;
  uint32_t n = (uint32_t)len > 250U ? 250U : (uint32_t)len;
  memcpy(duino_espnow_rx_buf, data, n);
  if (info && info->src_addr) memcpy(duino_espnow_rx_mac, info->src_addr, 6);
  duino_espnow_rx_len = n;
  duino_espnow_has_rx = true;
}
#else
static void duino_espnow_on_recv(const uint8_t* mac, const uint8_t* data, int len) {
  if (!data || len <= 0) return;
  uint32_t n = (uint32_t)len > 250U ? 250U : (uint32_t)len;
  memcpy(duino_espnow_rx_buf, data, n);
  if (mac) memcpy(duino_espnow_rx_mac, mac, 6);
  duino_espnow_rx_len = n;
  duino_espnow_has_rx = true;
}
#endif
#endif

extern "C" int32_t duino_espnow_init() {
#if defined(ARDUINO_ARCH_ESP32)
  WiFi.mode(WIFI_STA);
  if (esp_now_init() != ESP_OK) return 0;
  esp_now_register_recv_cb(duino_espnow_on_recv);
  uint8_t bcast[6] = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF};
  if (!esp_now_is_peer_exist(bcast)) {
    esp_now_peer_info_t peer = {};
    memcpy(peer.peer_addr, bcast, 6);
    peer.channel = 0;
    peer.encrypt = false;
    esp_now_add_peer(&peer);
  }
  return 1;
#else
  return 0;
#endif
}
extern "C" int32_t duino_espnow_send(const uint8_t* mac, const uint8_t* data, uint32_t len) {
#if defined(ARDUINO_ARCH_ESP32)
  uint8_t bcast[6] = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF};
  const uint8_t* target = mac ? mac : bcast;
  if (!esp_now_is_peer_exist(target)) {
    esp_now_peer_info_t peer = {};
    memcpy(peer.peer_addr, target, 6);
    peer.channel = 0;
    peer.encrypt = false;
    if (esp_now_add_peer(&peer) != ESP_OK) return 0;
  }
  return esp_now_send(target, data, (size_t)len) == ESP_OK ? 1 : 0;
#else
  (void)mac; (void)data; (void)len;
  return 0;
#endif
}
extern "C" int32_t duino_espnow_available() {
#if defined(ARDUINO_ARCH_ESP32)
  return duino_espnow_has_rx ? 1 : 0;
#else
  return 0;
#endif
}
extern "C" int32_t duino_espnow_recv(uint8_t* out_buf, uint32_t max_len, uint8_t* out_mac) {
#if defined(ARDUINO_ARCH_ESP32)
  if (!duino_espnow_has_rx || !out_buf) return 0;
  uint32_t n = duino_espnow_rx_len < max_len ? duino_espnow_rx_len : max_len;
  memcpy(out_buf, duino_espnow_rx_buf, n);
  if (out_mac) memcpy(out_mac, duino_espnow_rx_mac, 6);
  duino_espnow_has_rx = false;
  return (int32_t)n;
#else
  (void)out_buf; (void)max_len; (void)out_mac;
  return 0;
#endif
}
`;
    }

    if (includeNvs) {
        body ~= `
// 5c. Non-Volatile Flash / EEPROM Storage Bridge
#if !defined(ARDUINO_ARCH_ESP32) && __has_include(<EEPROM.h>)
static uint16_t duino_eeprom_slot_offset(const char* key) {
  uint32_t h = 2166136261UL;
  if (key) {
    while (*key) {
      h ^= (uint8_t)(*key++);
      h *= 16777619UL;
    }
  }
  return (uint16_t)((h % 14UL) * 64UL);
}
#endif
extern "C" int32_t duino_nvs_write_bytes(const char* key, const uint8_t* data, uint32_t len) {
  if (!key || !data || len == 0 || len > 256) return 0;
#if defined(ARDUINO_ARCH_ESP32)
  Preferences prefs;
  if (!prefs.begin("duino", false)) return 0;
  size_t w = prefs.putBytes(key, data, (size_t)len);
  prefs.end();
  return (int32_t)w;
#elif __has_include(<EEPROM.h>)
  if (len > 60) return 0;
  uint16_t base = duino_eeprom_slot_offset(key);
  EEPROM.update(base, 0xA5);
  EEPROM.update(base + 1, (uint8_t)len);
  for (uint16_t i = 0; i < (uint16_t)len; ++i) {
    EEPROM.update(base + 2 + i, data[i]);
  }
  return (int32_t)len;
#else
  return 0;
#endif
}
extern "C" int32_t duino_nvs_read_bytes(const char* key, uint8_t* out_buf, uint32_t len) {
  if (!key || !out_buf || len == 0 || len > 256) return 0;
#if defined(ARDUINO_ARCH_ESP32)
  Preferences prefs;
  if (!prefs.begin("duino", true)) return 0;
  size_t r = prefs.getBytes(key, out_buf, (size_t)len);
  prefs.end();
  return (int32_t)r;
#elif __has_include(<EEPROM.h>)
  if (len > 60) return 0;
  uint16_t base = duino_eeprom_slot_offset(key);
  if (EEPROM.read(base) != 0xA5 || EEPROM.read(base + 1) < (uint8_t)len) return 0;
  for (uint16_t i = 0; i < (uint16_t)len; ++i) {
    out_buf[i] = EEPROM.read(base + 2 + i);
  }
  return (int32_t)len;
#else
  return 0;
#endif
}
extern "C" int32_t duino_nvs_put_int(const char* key, int32_t val) {
  return duino_nvs_write_bytes(key, (const uint8_t*)&val, sizeof(int32_t));
}
extern "C" int32_t duino_nvs_get_int(const char* key, int32_t default_val) {
  int32_t v = default_val;
  if (duino_nvs_read_bytes(key, (uint8_t*)&v, sizeof(int32_t)) == (int32_t)sizeof(int32_t)) return v;
  return default_val;
}
extern "C" int32_t duino_nvs_put_float(const char* key, float val) {
  return duino_nvs_write_bytes(key, (const uint8_t*)&val, sizeof(float));
}
extern "C" float duino_nvs_get_float(const char* key, float default_val) {
  float v = default_val;
  if (duino_nvs_read_bytes(key, (uint8_t*)&v, sizeof(float)) == (int32_t)sizeof(float)) return v;
  return default_val;
}
`;
    }

    body ~= `
// 6. Hardware Watchdog, Power Management, System Telemetry & Cooperative Yield
extern "C" void duino_wdt_enable(uint32_t timeout_ms) {
#if defined(ARDUINO_ARCH_ESP32) && __has_include(<esp_task_wdt.h>)
#if defined(ESP_ARDUINO_VERSION_MAJOR) && ESP_ARDUINO_VERSION_MAJOR >= 3
  esp_task_wdt_config_t cfg = { .timeout_ms = timeout_ms, .idle_core_mask = 0, .trigger_panic = true };
  esp_task_wdt_reconfigure(&cfg);
#else
  esp_task_wdt_init(timeout_ms / 1000U > 0 ? timeout_ms / 1000U : 1U, true);
#endif
  esp_task_wdt_add(NULL);
#elif defined(ARDUINO_ARCH_AVR) && __has_include(<avr/wdt.h>)
  (void)timeout_ms;
  wdt_enable(WDTO_2S);
#else
  (void)timeout_ms;
#endif
}
extern "C" void duino_wdt_feed() {
#if defined(ARDUINO_ARCH_ESP32) && __has_include(<esp_task_wdt.h>)
  esp_task_wdt_reset();
#elif defined(ARDUINO_ARCH_AVR) && __has_include(<avr/wdt.h>)
  wdt_reset();
#endif
}
extern "C" void duino_wdt_disable() {
#if defined(ARDUINO_ARCH_ESP32) && __has_include(<esp_task_wdt.h>)
  esp_task_wdt_delete(NULL);
#elif defined(ARDUINO_ARCH_AVR) && __has_include(<avr/wdt.h>)
  wdt_disable();
#endif
}
extern "C" void duino_deep_sleep_ms(uint32_t duration_ms) {
#if defined(ARDUINO_ARCH_ESP32)
  esp_sleep_enable_timer_wakeup((uint64_t)duration_ms * 1000ULL);
  esp_deep_sleep_start();
#else
  delay(duration_ms);
#endif
}
extern "C" uint32_t duino_free_heap() {
#if defined(ARDUINO_ARCH_ESP32)
  return (uint32_t)ESP.getFreeHeap();
#elif defined(ARDUINO_ARCH_RP2040)
  return (uint32_t)rp2040.getFreeHeap();
#elif defined(__AVR__)
  extern int __heap_start, *__brkval;
  int v;
  return (uint32_t)((int)&v - (__brkval == 0 ? (int)&__heap_start : (int)__brkval));
#else
  return 0;
#endif
}
extern "C" void duino_yield() { yield(); }

void setup() {
  duino_entry_setup();
}

void loop() {
  duino_entry_loop();
}
`;
    return hdr ~ body;
}

string inferFqbn(DetectedBoard b) {
    if (b.fqbn.length > 0 && !b.fqbn.canFind("esp32_family")) return b.fqbn;
    auto c = b.chip.toLower;
    if (c.canFind("esp32-s3")) return "esp32:esp32:esp32s3:CDCOnBoot=cdc";
    if (c.canFind("esp32-c3")) return "esp32:esp32:esp32c3:CDCOnBoot=cdc";
    if (c.canFind("esp32-c6")) return "esp32:esp32:esp32c6:CDCOnBoot=cdc";
    if (c.canFind("esp32"))    return "esp32:esp32:esp32";
    if (c.canFind("rp2040") || c.canFind("pico")) return "rp2040:rp2040:rpipico";
    if (c.canFind("uno"))      return "arduino:avr:uno";
    return "arduino:avr:uno";
}

string normalizeFqbnForBuild(string fqbn, DetectedBoard b) {
    // Enable USB CDC on boot automatically for native USB ESP32-S3/C3/C6 (303a:1001) so serial(115200).println works over USB
    if ((fqbn == "esp32:esp32:esp32s3" || fqbn == "esp32:esp32:esp32c3" || fqbn == "esp32:esp32:esp32c6")
        && (b.vendorId == "303a" || b.port.canFind("ttyACM"))) {
        return fqbn ~ ":CDCOnBoot=cdc";
    }
    return fqbn;
}

bool isXtensaTarget(string fqbn) {
    if (fqbn.canFind("esp32c") || fqbn.canFind("esp32h") || fqbn.canFind("esp32p")) {
        return false; // RISC-V ESP32 variants
    }
    return fqbn.canFind("esp32") || fqbn.canFind("esp8266");
}

bool needsNoTlsStaticLowering(string fqbn) {
    return fqbn.canFind("esp32c") || fqbn.canFind("esp32h") || fqbn.canFind("esp32p")
        || fqbn.canFind("rp2040") || fqbn.canFind("rpipico");
}

void stripLlvmThreadLocal(string llPath) {
    string ir = readText(llPath);
    ir = replaceAll(ir, regex(`thread_local\([^)]*\)\s+`), "");
    ir = replaceAll(ir, regex(`\bthread_local\s+`), "");
    writeFile(llPath, ir);
}

string extractPlatformId(string fqbn) {
    auto parts = fqbn.split(":");
    if (parts.length >= 2) {
        return parts[0] ~ ":" ~ parts[1];
    }
    return "";
}

struct ResourceMetrics {
    int flashBytes;
    int flashMax;
    int flashPercent;
    int ramBytes;
    int ramMax;
    int ramPercent;
    bool hasFlash;
    bool hasRam;
}

struct BuildResult {
    bool ok;
    int exitCode;
    string stage;
    string message;
    string fqbn;
    string port;
    string log;
    ResourceMetrics resources;
    string[] errors;
    bool partitionOverflow;
    string suggestedFqbn;
}

string applyEsp32HugeAppPartition(string fqbn) {
    auto f = fqbn.strip;
    if (f.length == 0) return f;
    auto parts = f.split(":");
    if (parts.length < 3) return f ~ ":PartitionScheme=huge_app";
    if (parts.length == 3) return f ~ ":PartitionScheme=huge_app";
    string[] opts = parts[3].split(",");
    bool replaced = false;
    foreach (ref opt; opts) {
        if (opt.startsWith("PartitionScheme=")) {
            opt = "PartitionScheme=huge_app";
            replaced = true;
        }
    }
    if (!replaced) opts ~= "PartitionScheme=huge_app";
    return parts[0] ~ ":" ~ parts[1] ~ ":" ~ parts[2] ~ ":" ~ opts.join(",");
}

bool isEsp32DefaultPartitionOverflow(string fqbn, string log, ResourceMetrics res) {
    auto lowFqbn = fqbn.toLower;
    if (!lowFqbn.canFind("esp32")) return false;
    if (lowFqbn.canFind("partitionscheme=huge_app")) return false;
    auto lowLog = log.toLower;
    bool textOverflow = lowLog.canFind("sketch too big") ||
                        lowLog.canFind("text section exceeds available space") ||
                        lowLog.canFind("region `iram0_2_seg' overflowed") ||
                        lowLog.canFind("region `drom0_0_seg' overflowed") ||
                        lowLog.canFind("region `irom0_0_seg' overflowed") ||
                        lowLog.canFind("will not fit in region");
    bool metricOverflow = res.hasFlash && (res.flashPercent >= 100 || (res.flashMax > 0 && res.flashBytes > res.flashMax));
    return textOverflow || metricOverflow;
}

long parseCommaNumber(string s) {
    string cleaned = s.strip.replace(",", "");
    if (cleaned.length == 0) return 0;
    try {
        return cleaned.to!long;
    } catch (Exception) {
        return 0;
    }
}

private int safePercent(long bytes, long maxBytes, string explicitPct) {
    if (explicitPct.length > 0) {
        try {
            return explicitPct.strip.to!int;
        } catch (Exception) {}
    }
    if (maxBytes <= 0) return 0;
    long pct = (bytes * 100L) / maxBytes;
    if (pct > int.max) return int.max;
    if (pct < 0) return 0;
    return cast(int)pct;
}

private int clampInt(long v) {
    if (v <= 0) return 0;
    if (v > int.max) return int.max;
    return cast(int)v;
}

ResourceMetrics parseResourceMetrics(string log) {
    ResourceMetrics res;
    if (log.length == 0) return res;

    auto flashRe = regex(r"Sketch uses\s+([0-9,]+)\s+bytes(?:\s*\((\d+)%\))?");
    auto ramRe   = regex(r"Global variables use\s+([0-9,]+)\s+bytes(?:\s*\((\d+)%\))?");
    auto maxRe   = regex(r"Maximum is\s+([0-9,]+)\s+bytes");

    bool foundFlash = false;
    string flashBytesStr, flashPctStr, flashPost;
    foreach (m; matchAll(log, flashRe)) {
        foundFlash = true;
        flashBytesStr = m[1];
        flashPctStr = m.length > 2 ? m[2] : "";
        flashPost = m.post;
    }
    if (foundFlash) {
        res.hasFlash = true;
        long fBytes = parseCommaNumber(flashBytesStr);
        long fMax = 0;
        string window = flashPost.length > 320 ? flashPost[0 .. 320] : flashPost;
        auto ramStop = window.indexOf("Global variables use");
        if (ramStop >= 0) window = window[0 .. ramStop];
        auto mm = matchFirst(window, maxRe);
        if (!mm.empty) {
            fMax = parseCommaNumber(mm[1]);
        }
        res.flashBytes = clampInt(fBytes);
        res.flashMax = clampInt(fMax);
        res.flashPercent = safePercent(fBytes, fMax, flashPctStr);
    }

    bool foundRam = false;
    string ramBytesStr, ramPctStr, ramPost;
    foreach (m; matchAll(log, ramRe)) {
        foundRam = true;
        ramBytesStr = m[1];
        ramPctStr = m.length > 2 ? m[2] : "";
        ramPost = m.post;
    }
    if (foundRam) {
        res.hasRam = true;
        long rBytes = parseCommaNumber(ramBytesStr);
        long rMax = 0;
        string window = ramPost.length > 320 ? ramPost[0 .. 320] : ramPost;
        auto flashStop = window.indexOf("Sketch uses");
        if (flashStop >= 0) window = window[0 .. flashStop];
        auto mm = matchFirst(window, maxRe);
        if (!mm.empty) {
            rMax = parseCommaNumber(mm[1]);
        }
        res.ramBytes = clampInt(rBytes);
        res.ramMax = clampInt(rMax);
        res.ramPercent = safePercent(rBytes, rMax, ramPctStr);
    }

    return res;
}

string[] extractBuildErrors(string log, string fallbackMessage = "") {
    string[] errs;
    bool[string] seen;
    foreach (rawLine; log.lineSplitter) {
        auto s = rawLine.strip;
        if (s.length == 0) continue;
        auto low = s.toLower;
        // Actionable missing-library import hint when a sketch imports `lib_<slug>`
        auto mImp = matchFirst(s, regex(`module\s+` ~ "`?" ~ `(lib_[a-zA-Z0-9_]+)` ~ "`?" ~ `\s+is in file`));
        if (!mImp.empty) {
            string missingMod = mImp[1];
            string shortSlug = missingMod.startsWith("lib_") ? missingMod[4 .. $] : missingMod;
            string hint = "Missing library '" ~ missingMod ~ "'. Run 'duino lib add " ~ shortSlug ~ "' to install it.";
            if (!(hint in seen)) {
                seen[hint] = true;
                errs ~= hint;
            }
        }
        bool isErr = low.canFind("error:") ||
                     low.canFind("fatal error:") ||
                     s.canFind("[ERROR]") ||
                     low.canFind("undefined reference") ||
                     low.canFind("collect2: error") ||
                     low.canFind("sketch too big") ||
                     low.canFind("overflowed by") ||
                     low.canFind("will not fit in region") ||
                     low.canFind("error compiling") ||
                     low.canFind("failed uploading") ||
                     low.canFind("a fatal error occurred") ||
                     s.startsWith("Error:");
        if (isErr && !(s in seen)) {
            seen[s] = true;
            errs ~= s;
            if (errs.length >= 50) break;
        }
    }
    if (errs.length == 0 && fallbackMessage.strip.length > 0) {
        errs ~= fallbackMessage.strip;
    }
    return errs;
}

string formatBytes(long bytes) {
    if (bytes < 0) return "-" ~ formatBytes(-bytes);
    string s = bytes.to!string;
    if (s.length <= 3) return s;
    string outStr;
    size_t count = 0;
    foreach_reverse (ch; s) {
        if (count > 0 && count % 3 == 0) {
            outStr = "," ~ outStr;
        }
        outStr = ch ~ outStr;
        count++;
    }
    return outStr;
}

string memoryColorCode(int percent, bool useColor = true) {
    if (!useColor || environment.get("NO_COLOR", "").length > 0) return "";
    if (percent >= 90) return "\x1b[31m";
    if (percent >= 75) return "\x1b[33m";
    return "\x1b[32m";
}

string formatMemoryBar(int percent, int width = 20, bool useColor = true) {
    if (width < 1) width = 1;
    int clamped = percent < 0 ? 0 : (percent > 100 ? 100 : percent);
    int filled = (clamped * width + 50) / 100;
    if (filled < 0) filled = 0;
    if (filled > width) filled = width;

    string bar = "[" ~ "#".replicate(filled) ~ ".".replicate(width - filled) ~ "]";
    string color = memoryColorCode(percent, useColor);
    if (color.length == 0) return bar;
    return color ~ bar ~ "\x1b[0m";
}

void printMemorySummaryBanner(ResourceMetrics m, string fqbn, bool ok = true) {
    if (!m.hasFlash && !m.hasRam) return;
    bool useColor = environment.get("NO_COLOR", "").length == 0;
    string bold = useColor ? "\x1b[1m" : "";
    string reset = useColor ? "\x1b[0m" : "";

    writeln();
    writeln("+------------------------------------------------------------+");
    writeln("|                    FIRMWARE MEMORY USAGE                   |");
    writeln("+------------------------------------------------------------+");
    if (fqbn.length > 0) {
        writefln("  Target : %s", fqbn);
    }
    if (m.hasFlash) {
        string c = memoryColorCode(m.flashPercent, useColor);
        string maxStr = m.flashMax > 0 ? (" / " ~ formatBytes(m.flashMax)) : "";
        string overTag = m.flashPercent >= 100 ? (useColor ? " \x1b[31m[OVERFLOW]\x1b[0m" : " [OVERFLOW]") : "";
        writefln("  Flash  : %s %s%3d%%%s (%s%s bytes)%s",
            formatMemoryBar(m.flashPercent, 20, useColor),
            bold ~ c, m.flashPercent, reset,
            formatBytes(m.flashBytes), maxStr, overTag);
    }
    if (m.hasRam) {
        string c = memoryColorCode(m.ramPercent, useColor);
        string maxStr = m.ramMax > 0 ? (" / " ~ formatBytes(m.ramMax)) : "";
        string overTag = m.ramPercent >= 100 ? (useColor ? " \x1b[31m[OVERFLOW]\x1b[0m" : " [OVERFLOW]") : "";
        writefln("  RAM    : %s %s%3d%%%s (%s%s bytes)%s",
            formatMemoryBar(m.ramPercent, 20, useColor),
            bold ~ c, m.ramPercent, reset,
            formatBytes(m.ramBytes), maxStr, overTag);
    }
    if (!ok) {
        writeln("  Status : Build reported errors (see compiler output above)");
    }
    writeln("+------------------------------------------------------------+");
    stdout.flush();
}

JSONValue resourcesToJson(ResourceMetrics r) {
    JSONValue obj = JSONValue(cast(JSONValue[string]) null);
    obj["flash_bytes"] = JSONValue(r.flashBytes);
    obj["flash_max"] = JSONValue(r.flashMax);
    obj["flash_percent"] = JSONValue(r.flashPercent);
    obj["ram_bytes"] = JSONValue(r.ramBytes);
    obj["ram_max"] = JSONValue(r.ramMax);
    obj["ram_percent"] = JSONValue(r.ramPercent);
    return obj;
}

void saveLastBuildMetrics(string dir, string fqbn, bool ok, ResourceMetrics m) {
    if (!m.hasFlash && !m.hasRam) return;
    try {
        string buildRoot = buildPath(dir, ".build");
        mkdirRecurse(buildRoot);
        JSONValue obj = JSONValue(cast(JSONValue[string]) null);
        obj["fqbn"] = JSONValue(fqbn);
        obj["ok"] = JSONValue(ok);
        obj["has_flash"] = JSONValue(m.hasFlash);
        obj["has_ram"] = JSONValue(m.hasRam);
        obj["resources"] = resourcesToJson(m);
        writeFile(buildPath(buildRoot, "last_build.json"), obj.toPrettyString() ~ "\n");
    } catch (Exception) {}
}

bool fqbnMatchesCached(string savedFqbn, string expectedFqbn) {
    if (expectedFqbn.strip.length == 0 || expectedFqbn.strip.toLower == "auto") return true;
    if (savedFqbn == expectedFqbn) return true;
    if (savedFqbn.startsWith(expectedFqbn ~ ":") || expectedFqbn.startsWith(savedFqbn ~ ":")) return true;
    return false;
}

bool loadLastBuildMetrics(string dir, string expectedFqbn, out ResourceMetrics outRes) {
    string p = buildPath(dir, ".build", "last_build.json");
    if (!exists(p) || !isFile(p)) return false;
    try {
        auto root = parseJSON(readText(p));
        if (root.type != JSONType.object) return false;
        string savedFqbn = ("fqbn" in root && root["fqbn"].type == JSONType.string) ? root["fqbn"].str : "";
        if (!fqbnMatchesCached(savedFqbn, expectedFqbn)) return false;
        if ("resources" !in root || root["resources"].type != JSONType.object) return false;
        auto r = root["resources"];
        outRes.flashBytes = ("flash_bytes" in r) ? cast(int)r["flash_bytes"].integer : 0;
        outRes.flashMax = ("flash_max" in r) ? cast(int)r["flash_max"].integer : 0;
        outRes.flashPercent = ("flash_percent" in r) ? cast(int)r["flash_percent"].integer : 0;
        outRes.ramBytes = ("ram_bytes" in r) ? cast(int)r["ram_bytes"].integer : 0;
        outRes.ramMax = ("ram_max" in r) ? cast(int)r["ram_max"].integer : 0;
        outRes.ramPercent = ("ram_percent" in r) ? cast(int)r["ram_percent"].integer : 0;
        outRes.hasFlash = ("has_flash" in root)
            ? root["has_flash"].boolean
            : (outRes.flashMax > 0 || outRes.flashBytes > 0);
        outRes.hasRam = ("has_ram" in root)
            ? root["has_ram"].boolean
            : (outRes.ramMax > 0 || outRes.ramBytes > 0);
        return outRes.hasFlash || outRes.hasRam;
    } catch (Exception) {
        return false;
    }
}

JSONValue buildResultToJson(string command, DuinoProject proj, BuildResult res, string hardwareId = "") {
    string targetStr = res.fqbn.length > 0 ? res.fqbn : (proj.fqbn.length > 0 ? proj.fqbn : proj.boardName);
    JSONValue[] errArr;
    if (!res.ok) {
        auto errs = res.errors.length > 0 ? res.errors : extractBuildErrors(res.log, res.message);
        foreach (e; errs) {
            errArr ~= JSONValue(e);
        }
    }

    JSONValue obj = JSONValue(cast(JSONValue[string]) null);
    obj["ok"] = JSONValue(res.ok);
    obj["target"] = JSONValue(targetStr);
    obj["resources"] = resourcesToJson(res.resources);
    obj["errors"] = JSONValue(errArr);
    obj["command"] = JSONValue(command);
    obj["project"] = JSONValue(proj.name);
    obj["fqbn"] = JSONValue(res.fqbn.length > 0 ? res.fqbn : proj.fqbn);
    obj["port"] = JSONValue(res.port);
    obj["hardware_id"] = JSONValue(hardwareId.length > 0 ? hardwareId : proj.hardwareId);
    obj["stage"] = JSONValue(res.stage);
    obj["message"] = JSONValue(res.message);
    obj["error"] = JSONValue(res.ok ? "" : res.message);
    obj["partition_overflow"] = JSONValue(res.partitionOverflow);
    if (res.suggestedFqbn.length > 0) {
        obj["suggested_fqbn"] = JSONValue(res.suggestedFqbn);
    }
    obj["log"] = JSONValue(res.log);
    return obj;
}

JSONValue flashResultToJson(DuinoProject proj, BuildResult res, string expectedHwId, string detectedHwId) {
    auto obj = buildResultToJson("flash", proj, res, detectedHwId);
    obj["expected_hardware_id"] = JSONValue(expectedHwId);
    obj["detected_hardware_id"] = JSONValue(detectedHwId);
    return obj;
}

JSONValue flashErrorToJson(string projName, string stage, string err, string expectedHwId, string detectedHwId) {
    JSONValue obj = JSONValue(cast(JSONValue[string]) null);
    obj["ok"] = JSONValue(false);
    obj["command"] = JSONValue("flash");
    if (projName.length > 0) obj["project"] = JSONValue(projName);
    obj["stage"] = JSONValue(stage);
    obj["error"] = JSONValue(err);
    obj["message"] = JSONValue(err);
    obj["expected_hardware_id"] = JSONValue(expectedHwId);
    obj["detected_hardware_id"] = JSONValue(detectedHwId);
    obj["resources"] = resourcesToJson(ResourceMetrics.init);
    obj["errors"] = JSONValue([JSONValue(err)]);
    obj["log"] = JSONValue("");
    return obj;
}

JSONValue statusResultToJson(
    DuinoProject proj,
    string workingDir,
    bool connected,
    DetectedBoard matchedBoard,
    string detectedHwId = "",
    bool hasLastRes = false,
    ResourceMetrics lastRes = ResourceMetrics.init
) {
    JSONValue obj = JSONValue(cast(JSONValue[string]) null);
    if (!proj.loaded) {
        obj["ok"] = JSONValue(false);
        obj["loaded"] = JSONValue(false);
        obj["connected"] = JSONValue(false);
        obj["port"] = JSONValue("");
        obj["hardware_id"] = JSONValue("");
        obj["mac"] = JSONValue("");
        obj["fqbn"] = JSONValue("");
        obj["locked"] = JSONValue(false);
        obj["target_match"] = JSONValue(false);
        obj["board_mismatch"] = JSONValue(false);
        obj["detected_hardware_id"] = JSONValue("");
        obj["error"] = JSONValue("No active Duino project found in this folder. Please run 'duino init'.");
        return obj;
    }

    bool locked = isProjectLocked(proj);
    bool targetMatch = connected;
    bool boardMismatch = locked && !connected && detectedHwId.length > 0;
    string portOut = connected ? matchedBoard.port : "";
    string matchedHwId = connected ? boardHardwareId(matchedBoard) : detectedHwId;
    string macOut = "";
    if (connected) {
        if (matchedBoard.mac.length > 0) {
            macOut = matchedBoard.mac.toLower;
        } else if (isMacAddressString(matchedHwId)) {
            macOut = matchedHwId.toLower;
        }
    }

    obj["ok"] = JSONValue(true);
    obj["loaded"] = JSONValue(true);
    obj["working_dir"] = JSONValue(workingDir);
    obj["connected"] = JSONValue(connected);
    obj["port"] = JSONValue(portOut);
    obj["hardware_id"] = JSONValue(proj.hardwareId);
    obj["mac"] = JSONValue(macOut);
    obj["fqbn"] = JSONValue(proj.fqbn);
    obj["locked"] = JSONValue(locked);
    obj["target_match"] = JSONValue(targetMatch);
    obj["board_mismatch"] = JSONValue(boardMismatch);
    obj["detected_hardware_id"] = JSONValue(matchedHwId);
    obj["config_format"] = JSONValue(formatConfigLabel(proj.configFormat));
    obj["project"] = projectToJson(proj);

    if (connected) {
        JSONValue bObj = JSONValue(cast(JSONValue[string]) null);
        bObj["port"] = JSONValue(matchedBoard.port);
        bObj["chip"] = JSONValue(matchedBoard.chip);
        bObj["fqbn"] = JSONValue(matchedBoard.fqbn);
        bObj["hardware_id"] = JSONValue(matchedHwId);
        bObj["mac"] = JSONValue(macOut);
        bObj["runtime"] = JSONValue(matchedBoard.runtime);
        bObj["has_user_files"] = JSONValue(matchedBoard.hasUserFiles);
        obj["board"] = bObj;
    } else {
        obj["board"] = JSONValue(null);
    }

    if (hasLastRes && (lastRes.hasFlash || lastRes.hasRam)) {
        obj["resources"] = resourcesToJson(lastRes);
    }
    return obj;
}

bool ensureCoreInstalled(string fqbn, bool quiet = false, string* logOut = null) {
    auto platformId = extractPlatformId(fqbn);
    if (platformId.length == 0) return true;

    auto cli = findArduinoCli();
    auto listRes = execute([cli, "core", "list"]);
    if (listRes.status == 0 && listRes.output.canFind(platformId)) {
        return true;
    }

    string[] extraArgs;
    if (platformId == "rp2040:rp2040") {
        extraArgs = ["--additional-urls", "https://github.com/earlephilhower/arduino-pico/releases/download/global/package_rp2040_index.json"];
        execute([cli, "core", "update-index"] ~ extraArgs);
    }

    if (!quiet) {
        writefln("[*] Board core '%s' is not installed yet. Installing automatically via arduino-cli...", platformId);
        stdout.flush();
        auto pid = spawnProcess([cli, "core", "install", platformId] ~ extraArgs);
        if (wait(pid) != 0) {
            writefln("[ERROR] Failed to install Arduino core '%s'.", platformId);
            return false;
        }
    } else {
        if (logOut !is null) {
            *logOut ~= "[*] Installing missing Arduino core: " ~ platformId ~ "\n";
        }
        auto res = execute([cli, "core", "install", platformId] ~ extraArgs);
        if (logOut !is null && res.output.length > 0) {
            *logOut ~= res.output ~ "\n";
        }
        if (res.status != 0) {
            return false;
        }
    }
    return true;
}

string avrMcpuForFqbn(string fqbn) {
    auto low = fqbn.toLower;
    if (low.canFind("mega") || low.canFind("atmega2560") || low.canFind("megaadk")) {
        return "atmega2560";
    }
    if (low.canFind("atmega1280")) {
        return "atmega1280";
    }
    if (low.canFind("leonardo") || low.canFind("micro") || low.canFind("yun") ||
        low.canFind("esplora") || low.canFind("robot") || low.canFind("atmega32u4")) {
        return "atmega32u4";
    }
    if (low.canFind("nanoevery") || low.canFind("uno2018") || low.canFind("atmega4809")) {
        return "atmega4809";
    }
    if (low.canFind("attiny85") || low.canFind("gemma") || low.canFind("trinket")) {
        return "attiny85";
    }
    if (low.canFind("attiny84")) {
        return "attiny84";
    }
    if (low.canFind("attiny13")) {
        return "attiny13a";
    }
    if (low.canFind("atmega168") || low.canFind("diecimila")) {
        return "atmega168";
    }
    return "atmega328p";
}

string[] ldcTargetFlags(string fqbn) {
    auto low = fqbn.toLower;
    if (low.startsWith("arduino:avr:") || low.startsWith("arduino:megaavr:") || low.canFind(":avr:")) {
        return ["-mtriple=avr", "-mcpu=" ~ avrMcpuForFqbn(fqbn)];
    }
    if (low.canFind("esp32c3") || low.canFind("esp32c6") || low.canFind("esp32h2") || isXtensaTarget(fqbn)) {
        return ["-mtriple=riscv32-unknown-none-elf", "-mcpu=generic-rv32", "-mattr=+m,+c"];
    }
    if (low.canFind("rp2040") || low.canFind("rpipico")) {
        return ["-mtriple=thumbv6m-none-eabi", "-mcpu=cortex-m0plus"];
    }
    return ["-mtriple=avr", "-mcpu=" ~ avrMcpuForFqbn(fqbn)];
}

void backupBoardFiles(DetectedBoard b, bool quiet = false) {
    if (b.mountPoint.length == 0 || !exists(b.mountPoint)) return;
    string backupDir = buildPath(getcwd(), "backups");
    mkdirRecurse(backupDir);
    if (!quiet) {
        writefln("[*] Backing up user files from %s to %s/...", b.mountPoint, backupDir);
        stdout.flush();
    } else {
        stderr.writefln("[*] Backing up user files from %s to %s/...", b.mountPoint, backupDir);
        stderr.flush();
    }
    foreach (f; dirEntries(b.mountPoint, SpanMode.shallow)) {
        if (f.isFile && f.name.endsWith(".py")) {
            auto dest = buildPath(backupDir, baseName(f.name));
            copy(f.name, dest);
            if (!quiet) {
                writefln("    Saved %s", dest);
                stdout.flush();
            } else {
                stderr.writefln("    Saved %s", dest);
                stderr.flush();
            }
        }
    }
}

bool ensureLibsInstalled(
    string[string] libs,
    bool quiet = false,
    string* logOut = null,
    GitLibSpec[string] gitLibs = null,
    string[string] pathLibs = null,
    string[]* extraLdcImportDirs = null,
    string[]* extraDSourceFiles = null,
    string[]* extraArduinoLibDirs = null
) {
    auto cli = findArduinoCli();
    string[string] installed;
    if (libs.length > 0) {
        auto listRes = execute([cli, "lib", "list", "--format", "json"]);
        if (listRes.status == 0) {
            try {
                auto root = parseJSON(listRes.output);
                if ("installed_libraries" in root && root["installed_libraries"].type == JSONType.array) {
                    foreach (item; root["installed_libraries"].array) {
                        if ("library" !in item) continue;
                        auto lib = item["library"];
                        string name = ("name" in lib) ? lib["name"].str : "";
                        string ver = ("version" in lib) ? lib["version"].str : "";
                        if (name.length > 0) installed[name] = ver;
                    }
                }
            } catch (Exception) {}
        }
    }

    // 1. Official Arduino Registry Dependencies (`lib "<Name>" "<Version>"`)
    foreach (libName, libVer; libs) {
        CuratedLibrary cur;
        if (findCuratedLibrary(libName, cur) && cur.headerOnlyBuiltin) {
            continue;
        }
        if (libName in installed && (libVer.length == 0 || installed[libName] == libVer)) {
            continue;
        }
        string spec = libVer.length > 0 ? (libName ~ "@" ~ libVer) : libName;
        if (!quiet) {
            writefln("[*] Installing pinned Arduino library '%s' via arduino-cli...", spec);
            stdout.flush();
            auto pid = spawnProcess([cli, "lib", "install", spec]);
            if (wait(pid) != 0) {
                writefln("[ERROR] Failed to install Arduino library '%s'.", spec);
                return false;
            }
        } else {
            if (logOut !is null) {
                *logOut ~= "[*] Installing pinned Arduino library: " ~ spec ~ "\n";
            }
            auto res = execute([cli, "lib", "install", spec]);
            if (logOut !is null && res.output.length > 0) {
                *logOut ~= res.output ~ "\n";
            }
            if (res.status != 0) {
                return false;
            }
        }
    }

    // Helper to scan a local or cloned directory for Dlang sources and C/C++ Arduino headers
    void registerLocalLibDir(string libName, string dirPath) {
        string absDir = absolutePath(dirPath);
        string srcSub = buildPath(absDir, "src");
        string dRoot = (exists(buildPath(absDir, "source")) && isDir(buildPath(absDir, "source")))
            ? buildPath(absDir, "source")
            : ((exists(srcSub) && isDir(srcSub)) ? srcSub : absDir);

        string[] hdrs;
        bool hasDFiles = false;
        foreach (scanDir; [absDir, dRoot]) {
            if (!exists(scanDir) || !isDir(scanDir)) continue;
            foreach (entry; dirEntries(scanDir, SpanMode.shallow)) {
                if (!entry.isFile) continue;
                if (entry.name.endsWith(".d")) {
                    hasDFiles = true;
                    if (extraDSourceFiles !is null && !(*extraDSourceFiles).canFind(entry.name)) {
                        *extraDSourceFiles ~= entry.name;
                    }
                } else if (entry.name.endsWith(".h") || entry.name.endsWith(".hpp")) {
                    hdrs ~= entry.name;
                }
            }
        }
        if (hasDFiles && extraLdcImportDirs !is null && !(*extraLdcImportDirs).canFind(dRoot)) {
            *extraLdcImportDirs ~= dRoot;
        }
        if (extraArduinoLibDirs !is null && !(*extraArduinoLibDirs).canFind(absDir)) {
            *extraArduinoLibDirs ~= absDir;
        }
        generateLibraryBridgeFiles(getcwd(), libName, "", hdrs);
    }

    // 2. Git Dependencies (`lib_git "<Name>" "<Url>" ["<Tag>"]`) — supports both Arduino C++ & pure Dlang repos
    foreach (libName, gSpec; gitLibs) {
        if (gSpec.url.strip.length == 0) return false;
        string slug = sanitizeLibSlug(libName);
        string cloneDir = buildPath(getcwd(), ".duino", "libs", slug);
        if (!exists(cloneDir)) {
            mkdirRecurse(dirName(cloneDir));
            string[] gitCmd = ["git", "clone", "--depth", "1"];
            if (gSpec.tag.length > 0) {
                gitCmd ~= ["--branch", gSpec.tag];
            }
            gitCmd ~= [gSpec.url, cloneDir];
            if (!quiet) {
                writefln("[*] Cloning Git library '%s' from %s...", libName, gSpec.url);
                stdout.flush();
            } else if (logOut !is null) {
                *logOut ~= "[*] Cloning Git library '" ~ libName ~ "' from " ~ gSpec.url ~ "\n";
            }
            auto gRes = execute(gitCmd);
            if (logOut !is null && gRes.output.length > 0) *logOut ~= gRes.output ~ "\n";
            if (gRes.status != 0) {
                if (!quiet) writefln("[ERROR] Failed to clone Git library '%s' (%s).", libName, gSpec.url);
                return false;
            }
        }
        registerLocalLibDir(libName, cloneDir);
    }

    // 3. Local Path Dependencies (`lib_path "<Name>" "<Path>"`)
    foreach (libName, relOrAbsPath; pathLibs) {
        if (relOrAbsPath.strip.length == 0 || !exists(relOrAbsPath) || !isDir(relOrAbsPath)) {
            string msg = "Local library path not found for '" ~ libName ~ "': " ~ relOrAbsPath;
            if (logOut !is null) *logOut ~= "[ERROR] " ~ msg ~ "\n";
            if (!quiet) writefln("[ERROR] %s", msg);
            return false;
        }
        registerLocalLibDir(libName, relOrAbsPath);
    }

    return true;
}

struct StreamedCmdResult {
    int status;
    string output;
}

/// Run a subprocess while streaming stdout+stderr chunks live to `targetStream`
/// (use `stderr` when `--json` is active so `stdout` remains pure JSON).
StreamedCmdResult executeStreaming(string[] cmd, File targetStream) {
    import core.sys.posix.unistd : posixRead = read;
    StreamedCmdResult result;
    string[string] env = ["PYTHONUNBUFFERED": "1"];
    auto pipes = pipeProcess(cmd, Redirect.stdout | Redirect.stderrToStdout, env);
    int fd = pipes.stdout.fileno;
    char[256] buf;
    while (true) {
        auto n = posixRead(fd, buf.ptr, buf.length);
        if (n <= 0) break;
        auto chunk = buf[0 .. cast(size_t)n];
        result.output ~= cast(string)chunk.idup;
        targetStream.rawWrite(chunk);
        targetStream.flush();
    }
    result.status = wait(pipes.pid);
    return result;
}

StreamedCmdResult executeStreamingToStderr(string[] cmd) {
    return executeStreaming(cmd, stderr);
}

BuildResult compileProject(
    DetectedBoard b,
    string dSourcePath,
    bool flash = true,
    bool quiet = false,
    string[string] libs = null,
    GitLibSpec[string] gitLibs = null,
    string[string] pathLibs = null
) {
    BuildResult res;
    res.port = b.port;
    string rootDir = duinoRootDir();
    string runtimeDir = buildPath(rootDir, "runtime");
    string runtimePath = buildPath(runtimeDir, "duino.d");
    string ll2cScript = buildPath(rootDir, "scripts", "duino_ll2c.py");
    if (!exists(dSourcePath)) {
        res.exitCode = 1;
        res.stage = "init";
        res.message = "Source file not found: " ~ absolutePath(dSourcePath);
        res.errors = extractBuildErrors(res.log, res.message);
        if (!quiet) writefln("\n[ERROR] %s", res.message);
        return res;
    }

    string[] extraLdcImports;
    string[] extraDSources;
    string[] extraArduinoLibraries;
    if (!ensureLibsInstalled(libs, quiet, &res.log, gitLibs, pathLibs, &extraLdcImports, &extraDSources, &extraArduinoLibraries)) {
        res.exitCode = 1;
        res.stage = "libs";
        res.message = "Failed to install pinned project libraries";
        res.errors = extractBuildErrors(res.log, res.message);
        return res;
    }

    string srcDir = dirName(dSourcePath);
    if (srcDir.length > 0 && libs.length > 0) {
        string projRoot = dirName(srcDir);
        if (projRoot.length == 0) projRoot = ".";
        foreach (libName, libVer; libs) {
            generateLibraryBridgeFiles(projRoot, libName, libVer);
        }
    }
    string[] dSources = [dSourcePath];
    string[] cShimSources;
    if (srcDir.length > 0 && exists(srcDir) && isDir(srcDir)) {
        auto mainAbs = absolutePath(dSourcePath);
        foreach (entry; dirEntries(srcDir, SpanMode.depth)) {
            if (!entry.isFile) continue;
            if (entry.name.endsWith(".d") && absolutePath(entry.name) != mainAbs) {
                dSources ~= entry.name;
            } else if (entry.name.endsWith(".c") || entry.name.endsWith(".cpp")
                    || entry.name.endsWith(".h") || entry.name.endsWith(".hpp")) {
                cShimSources ~= entry.name;
            }
        }
    }
    foreach (ed; extraDSources) {
        if (!dSources.canFind(ed)) dSources ~= ed;
    }
    string[] ldcImportFlags = ["-I=" ~ srcDir, "-I=" ~ runtimeDir];
    foreach (impDir; extraLdcImports) {
        ldcImportFlags ~= ("-I=" ~ impDir);
    }

    string fqbn = normalizeFqbnForBuild(inferFqbn(b), b);
    res.fqbn = fqbn;
    string buildDir = buildPath(getcwd(), ".build", "sketch");
    mkdirRecurse(buildDir);

    void writeIfChanged(string path, string content) {
        if (exists(path) && isFile(path)) {
            try {
                if (readText(path) == content) return;
            } catch (Exception) {}
        }
        writeFile(path, content);
    }

    void copyIfChanged(string srcPath, string dstPath) {
        if (exists(dstPath) && isFile(dstPath)) {
            try {
                if (readText(srcPath) == readText(dstPath)) return;
            } catch (Exception) {}
        }
        try { copy(srcPath, dstPath); } catch (Exception) {}
    }

    // Remove only stale shims or mismatched backend files (.S vs .c) so unchanged files keep their mtimes
    bool[string] activeShims;
    foreach (shim; cShimSources) {
        activeShims[baseName(shim)] = true;
    }
    bool xtensaMode = isXtensaTarget(fqbn);
    foreach (entry; dirEntries(buildDir, SpanMode.shallow)) {
        if (!entry.isFile) continue;
        auto bn = baseName(entry.name);
        if (bn == "duino_app.c" && !xtensaMode) {
            try { remove(entry.name); } catch (Exception) {}
        } else if (bn == "duino_app.S" && xtensaMode) {
            try { remove(entry.name); } catch (Exception) {}
        } else if ((bn.endsWith(".c") || bn.endsWith(".cpp") || bn.endsWith(".h") || bn.endsWith(".hpp")) &&
                   bn != "duino_app.c" && !(bn in activeShims)) {
            try { remove(entry.name); } catch (Exception) {}
        }
    }
    foreach (shim; cShimSources) {
        copyIfChanged(shim, buildPath(buildDir, baseName(shim)));
    }

    string inoPath = buildPath(buildDir, "sketch.ino");
    string asmPath = buildPath(buildDir, "duino_app.S");
    string cPath   = buildPath(buildDir, "duino_app.c");

    if (!quiet) {
        writefln("\n[1/3] Compiling Dlang (-betterC) source: %s", absolutePath(dSourcePath));
        stdout.flush();
    } else {
        stderr.writefln("[1/3] Compiling Dlang (-betterC) source: %s", absolutePath(dSourcePath));
        stderr.flush();
    }

    string findCrossTool(string toolName) {
        import core.sys.posix.unistd : access, X_OK;
        import std.string : toStringz;
        auto homeDir = environment.get("HOME", "").strip;
        if (homeDir.length > 0) {
            auto crossCand = buildPath(homeDir, ".local", "share", "duino", "cross-bin", toolName);
            if (exists(crossCand) && !isDir(crossCand) && access(crossCand.toStringz, X_OK) == 0) {
                return crossCand;
            }
        }
        return toolName;
    }

    string crossLdc2 = findCrossTool("ldc2");
    string crossOpt  = findCrossTool("opt");
    string crossLlc  = findCrossTool("llc");

    if (isXtensaTarget(fqbn)) {
        string rawLl = buildPath(buildDir, "duino_raw.ll");
        string minLl = buildPath(buildDir, "duino_min.ll");
        string[] ldcCmd = [crossLdc2, "-singleobj"] ~ ldcTargetFlags(fqbn) ~ [
            "-betterC", "-Oz", "-output-ll"
        ] ~ ldcImportFlags ~ dSources ~ [
            runtimePath,
            "-of=" ~ rawLl
        ];
        auto ldcRes = execute(ldcCmd);
        res.log ~= ldcRes.output;
        if (ldcRes.status != 0) {
            res.exitCode = 1;
            res.stage = "compile_d";
            res.message = "Error compiling Dlang code";
            res.errors = extractBuildErrors(res.log, res.message);
            if (!quiet) {
                writeln("Error compiling Dlang code:");
                writeln(ldcRes.output);
            }
            return res;
        }
        auto optRes = execute([
            crossOpt,
            "-passes=internalize,inline,function(sroa,lower-switch,reg2mem),globaldce",
            "-internalize-public-api-list=duino_entry_setup,duino_entry_loop",
            "-S", rawLl, "-o", minLl
        ]);
        res.log ~= optRes.output;
        if (optRes.status != 0) {
            res.exitCode = 1;
            res.stage = "opt";
            res.message = "Error optimizing Dlang LLVM IR";
            res.errors = extractBuildErrors(res.log, res.message);
            if (!quiet) {
                writeln("Error optimizing Dlang LLVM IR:");
                writeln(optRes.output);
            }
            return res;
        }
        auto cRes = execute([
            "python3",
            ll2cScript,
            minLl, cPath
        ]);
        res.log ~= cRes.output;
        if (cRes.status != 0) {
            res.exitCode = 1;
            res.stage = "ll2c";
            res.message = "Error lowering Dlang LLVM IR to Xtensa C";
            res.errors = extractBuildErrors(res.log, res.message);
            if (!quiet) {
                writeln("Error lowering Dlang LLVM IR to Xtensa C:");
                writeln(cRes.output);
            }
            return res;
        }
        if (exists(rawLl)) try { remove(rawLl); } catch (Exception) {}
        if (exists(minLl)) try { remove(minLl); } catch (Exception) {}
        if (!quiet) writeln("      Dlang compiled cleanly to Xtensa C backend (duino_app.c).");
    } else if (needsNoTlsStaticLowering(fqbn)) {
        string rawLl = buildPath(buildDir, "duino_raw.ll");
        string minLl = buildPath(buildDir, "duino_min.ll");
        auto flags = ldcTargetFlags(fqbn);
        string[] ldcCmd = [crossLdc2, "-singleobj"] ~ flags ~ [
            "-relocation-model=static",
            "-betterC", "-Oz", "-output-ll"
        ] ~ ldcImportFlags ~ dSources ~ [
            runtimePath,
            "-of=" ~ rawLl
        ];

        auto ldcRes = execute(ldcCmd);
        res.log ~= ldcRes.output;
        if (ldcRes.status != 0) {
            res.exitCode = 1;
            res.stage = "compile_d";
            res.message = "Error compiling Dlang code";
            res.errors = extractBuildErrors(res.log, res.message);
            if (!quiet) {
                writeln("Error compiling Dlang code:");
                writeln(ldcRes.output);
            }
            return res;
        }

        auto optRes = execute([
            crossOpt,
            "-passes=internalize,inline,globaldce",
            "-internalize-public-api-list=duino_entry_setup,duino_entry_loop",
            "-S", rawLl, "-o", minLl
        ]);
        res.log ~= optRes.output;
        if (exists(rawLl)) try { remove(rawLl); } catch (Exception) {}
        if (optRes.status != 0) {
            if (exists(minLl)) try { remove(minLl); } catch (Exception) {}
            res.exitCode = 1;
            res.stage = "opt";
            res.message = "Error optimizing Dlang LLVM IR";
            res.errors = extractBuildErrors(res.log, res.message);
            if (!quiet) {
                writeln("Error optimizing Dlang LLVM IR:");
                writeln(optRes.output);
            }
            return res;
        }

        // Bare-metal FreeRTOS / RP2040 linkers discard .got.plt and have no TLS TP setup;
        // strip Dlang default thread_local so globals emit into static .data/.bss.
        stripLlvmThreadLocal(minLl);

        string[] llcCmd = [crossLlc] ~ flags ~ [
            "-relocation-model=static", "-O2",
            minLl, "-o", asmPath
        ];
        auto llcRes = execute(llcCmd);
        res.log ~= llcRes.output;
        if (exists(minLl)) try { remove(minLl); } catch (Exception) {}
        if (llcRes.status != 0) {
            res.exitCode = 1;
            res.stage = "llc";
            res.message = "Error lowering Dlang LLVM IR to target assembly";
            res.errors = extractBuildErrors(res.log, res.message);
            if (!quiet) {
                writeln("Error lowering Dlang LLVM IR to target assembly:");
                writeln(llcRes.output);
            }
            return res;
        }
        if (!quiet) writeln("      Dlang compiled cleanly to static bare-metal assembly.");
    } else {
        string[] ldcCmd = [crossLdc2, "-singleobj"] ~ ldcTargetFlags(fqbn) ~ [
            "-betterC", "-Oz", "-output-s"
        ] ~ ldcImportFlags ~ dSources ~ [
            runtimePath,
            "-of=" ~ asmPath
        ];

        auto ldcRes = execute(ldcCmd);
        res.log ~= ldcRes.output;
        if (ldcRes.status != 0) {
            res.exitCode = 1;
            res.stage = "compile_d";
            res.message = "Error compiling Dlang code";
            res.errors = extractBuildErrors(res.log, res.message);
            if (!quiet) {
                writeln("Error compiling Dlang code:");
                writeln(ldcRes.output);
            }
            return res;
        }
        if (!quiet) writeln("      Dlang compiled cleanly to target assembly.");
    }

    string emittedCode = exists(cPath) ? readText(cPath) : (exists(asmPath) ? readText(asmPath) : "");
    bool usesWire   = emittedCode.canFind("duino_i2c_");
    bool usesWifi   = emittedCode.canFind("duino_wifi_");
    bool usesSpi    = emittedCode.canFind("duino_spi_");
    bool usesEspNow = emittedCode.canFind("duino_espnow_");
    bool usesNvs    = emittedCode.canFind("duino_nvs_");
    writeIfChanged(inoPath, buildInoBridge(usesWire, usesWifi, usesSpi, usesEspNow, usesNvs));

    if (!ensureCoreInstalled(fqbn, quiet, &res.log)) {
        res.exitCode = 1;
        res.stage = "core";
        res.message = "Failed to install required Arduino core for " ~ fqbn;
        res.errors = extractBuildErrors(res.log, res.message);
        return res;
    }

    auto cli = findArduinoCli();
    string outputDir = buildPath(getcwd(), ".build", "out");
    string cacheDir  = buildPath(getcwd(), ".build", "cache");
    mkdirRecurse(outputDir);
    mkdirRecurse(cacheDir);
    string[] compileCmd = [cli, "compile", "--fqbn", fqbn, "--build-path", cacheDir, "--output-dir", outputDir];
    foreach (libDir; extraArduinoLibraries) {
        if (exists(buildPath(libDir, "library.properties")) || exists(buildPath(libDir, "src"))) {
            compileCmd ~= ["--library", libDir];
        }
    }
    compileCmd ~= buildDir;

    if (!quiet) {
        writefln("[2/3] Linking firmware with arduino-cli (FQBN: %s)...", fqbn);
        stdout.flush();
        auto compRes = executeStreaming(compileCmd, stdout);
        res.log ~= compRes.output;
        res.resources = parseResourceMetrics(res.log);
        if (res.resources.hasFlash || res.resources.hasRam) {
            saveLastBuildMetrics(getcwd(), fqbn, compRes.status == 0, res.resources);
            printMemorySummaryBanner(res.resources, fqbn, compRes.status == 0);
        }
        if (compRes.status != 0) {
            res.exitCode = 1;
            res.stage = "compile_arduino";
            res.partitionOverflow = isEsp32DefaultPartitionOverflow(fqbn, res.log, res.resources);
            if (res.partitionOverflow) {
                res.suggestedFqbn = applyEsp32HugeAppPartition(fqbn);
                res.message = "Sketch exceeds default 1.2MB ESP32 app partition (can switch to 3MB 'huge_app' partition)";
            } else {
                res.message = "arduino-cli compile failed";
            }
            res.errors = extractBuildErrors(res.log, res.message);
            writeln("Error: arduino-cli compile failed.");
            return res;
        }
    } else {
        stderr.writefln("[2/3] Linking firmware with arduino-cli (FQBN: %s)...", fqbn);
        stderr.flush();
        auto compRes = executeStreamingToStderr(compileCmd);
        res.log ~= compRes.output;
        res.resources = parseResourceMetrics(res.log);
        if (res.resources.hasFlash || res.resources.hasRam) {
            saveLastBuildMetrics(getcwd(), fqbn, compRes.status == 0, res.resources);
        }
        if (compRes.status != 0) {
            res.exitCode = 1;
            res.stage = "compile_arduino";
            res.partitionOverflow = isEsp32DefaultPartitionOverflow(fqbn, res.log, res.resources);
            if (res.partitionOverflow) {
                res.suggestedFqbn = applyEsp32HugeAppPartition(fqbn);
                res.message = "Sketch exceeds default 1.2MB ESP32 app partition (can switch to 3MB 'huge_app' partition)";
            } else {
                res.message = "arduino-cli compile failed";
            }
            res.errors = extractBuildErrors(res.log, res.message);
            return res;
        }
    }

    if (!flash) {
        res.ok = true;
        res.exitCode = 0;
        res.stage = "done";
        res.message = "Built " ~ dSourcePath ~ " for " ~ fqbn;
        if (!quiet) writefln("\n[SUCCESS] Built %s (%s)!", dSourcePath, fqbn);
        return res;
    }

    // Direct UF2 flashing for boards in BOOTSEL mass-storage mode (e.g., Raspberry Pi Pico RPI-RP2)
    string uf2Mount = b.mountPoint;
    if (uf2Mount.length == 0 && b.port.startsWith("uf2:")) {
        uf2Mount = b.port["uf2:".length .. $];
    }
    if (uf2Mount.length > 0 && exists(buildPath(uf2Mount, "INFO_UF2.TXT"))) {
        string uf2File = buildPath(outputDir, "sketch.ino.uf2");
        if (!exists(uf2File)) {
            foreach (de; dirEntries(outputDir, "*.uf2", SpanMode.shallow)) {
                uf2File = de.name;
                break;
            }
        }
        if (exists(uf2File)) {
            if (!quiet) {
                writefln("[3/3] Flashing UF2 firmware to %s...", uf2Mount);
                stdout.flush();
            } else {
                stderr.writefln("[3/3] Flashing UF2 firmware to %s...", uf2Mount);
                stderr.flush();
            }
            try {
                import std.file : copy;
                copy(uf2File, buildPath(uf2Mount, "duino_firmware.uf2"));
                res.log ~= "Copied UF2 firmware " ~ uf2File ~ " to " ~ uf2Mount ~ "\n";
                res.ok = true;
                res.exitCode = 0;
                res.stage = "done";
                res.message = "Flashed " ~ dSourcePath ~ " via UF2 to " ~ uf2Mount;
                if (!quiet) writefln("\n[SUCCESS] Flashed %s via UF2 to %s!", dSourcePath, uf2Mount);
                return res;
            } catch (Exception e) {
                res.exitCode = 1;
                res.stage = "upload";
                res.message = "UF2 copy failed: " ~ e.msg;
                res.errors = [res.message];
                return res;
            }
        }
    }

    string uploadPort = b.port;
    TermuxUsbBridge uploadBridge;
    if (isTermuxUsbPort(b.port)) {
        bool isEspTarget = fqbn.toLower.startsWith("esp32:");
        if (isEspTarget) {
            uploadBridge = startTermuxUsbBridge(b.port, "rfc2217", 115200, false, false);
        } else {
            uploadBridge = startTermuxUsbBridge(b.port, "pty", 115200, true, false);
        }
        if (!uploadBridge.active) {
            res.exitCode = 1;
            res.stage = "upload";
            res.message = "Failed to open Termux USB bridge for " ~ b.port ~ " (check Termux:API USB permission and libusb)";
            res.errors = [res.message];
            if (!quiet) writeln("Error: " ~ res.message);
            return res;
        }
        uploadPort = uploadBridge.endpoint;
    }
    scope(exit) {
        if (uploadBridge.active) uploadBridge.stop();
    }

    if (!quiet) {
        writefln("[3/3] Flashing firmware to %s...", b.port);
        stdout.flush();
        auto upRes = executeStreaming([cli, "upload", "-p", uploadPort, "--fqbn", fqbn, "--input-dir", cacheDir, buildDir], stdout);
        res.log ~= upRes.output;
        if (upRes.status != 0) {
            res.exitCode = 1;
            res.stage = "upload";
            res.message = "arduino-cli upload failed";
            res.errors = extractBuildErrors(res.log, res.message);
            writeln("Error: arduino-cli upload failed.");
            return res;
        }
    } else {
        stderr.writefln("[3/3] Flashing firmware to %s...", b.port);
        stderr.flush();
        auto upRes = executeStreamingToStderr([cli, "upload", "-p", uploadPort, "--fqbn", fqbn, "--input-dir", cacheDir, buildDir]);
        res.log ~= upRes.output;
        if (upRes.status != 0) {
            res.exitCode = 1;
            res.stage = "upload";
            res.message = "arduino-cli upload failed";
            res.errors = extractBuildErrors(res.log, res.message);
            return res;
        }
    }

    res.ok = true;
    res.exitCode = 0;
    res.stage = "done";
    res.message = "Flashed " ~ dSourcePath ~ " -> " ~ b.chip ~ " (" ~ b.port ~ ")";
    if (!quiet) writefln("\n[SUCCESS] Flashed %s -> %s (%s)!", dSourcePath, b.chip, b.port);
    return res;
}

int compileAndFlash(
    DetectedBoard b,
    string dSourcePath,
    string[string] libs = null,
    GitLibSpec[string] gitLibs = null,
    string[string] pathLibs = null
) {
    return compileProject(b, dSourcePath, true, false, libs, gitLibs, pathLibs).exitCode;
}

unittest {
    // 1. parseCommaNumber & formatBytes
    assert(parseCommaNumber("301,194") == 301194);
    assert(parseCommaNumber(" 1,310,720 ") == 1310720);
    assert(parseCommaNumber("abc") == 0);
    assert(formatBytes(0) == "0");
    assert(formatBytes(924) == "924");
    assert(formatBytes(301194) == "301,194");
    assert(formatBytes(1310720) == "1,310,720");

    // 2. parseResourceMetrics: AVR standard
    auto avr = parseResourceMetrics(
        "Sketch uses 924 bytes (2%) of program storage space. Maximum is 32256 bytes.\n" ~
        "Global variables use 9 bytes (0%) of dynamic memory, leaving 2039 bytes for local variables. Maximum is 2048 bytes.\n"
    );
    assert(avr.hasFlash && avr.hasRam);
    assert(avr.flashBytes == 924 && avr.flashMax == 32256 && avr.flashPercent == 2);
    assert(avr.ramBytes == 9 && avr.ramMax == 2048 && avr.ramPercent == 0);

    // 3. parseResourceMetrics: ESP32 comma-formatted
    auto esp = parseResourceMetrics(
        "Sketch uses 301,194 bytes (22%) of program storage space. Maximum is 1,310,720 bytes.\n" ~
        "Global variables use 14,576 bytes (4%) of dynamic memory, leaving 313,104 bytes for local variables. Maximum is 327,680 bytes.\n"
    );
    assert(esp.hasFlash && esp.hasRam);
    assert(esp.flashBytes == 301194 && esp.flashMax == 1310720 && esp.flashPercent == 22);
    assert(esp.ramBytes == 14576 && esp.ramMax == 327680 && esp.ramPercent == 4);

    // 4. parseResourceMetrics: multiline, missing (X%), large 32MB long math, max==0 safe, overflow
    auto multiline = parseResourceMetrics(
        "Sketch uses 16,777,216 bytes of program storage space.\nMaximum is 33,554,432 bytes.\n" ~
        "Global variables use 100 bytes of dynamic memory.\nMaximum is 0 bytes.\n"
    );
    assert(multiline.hasFlash && multiline.flashPercent == 50);
    assert(multiline.hasRam && multiline.ramMax == 0 && multiline.ramPercent == 0);

    auto overflow = parseResourceMetrics(
        "Sketch uses 35000 bytes (108%) of program storage space. Maximum is 32256 bytes.\n" ~
        "Sketch too big; see https://support.arduino.cc/...\n"
    );
    assert(overflow.hasFlash && overflow.flashPercent == 108);
    assert(!overflow.hasRam);

    auto empty = parseResourceMetrics("Compiling sketch...\n");
    assert(!empty.hasFlash && !empty.hasRam);

    // 5. extractBuildErrors
    auto errs = extractBuildErrors("info line\nsketch.ino:4:1: error: 'foo' was not declared\ncollect2: error: ld returned 1 exit status\n", "fallback");
    assert(errs.length == 2);
    assert(errs[0].canFind("error: 'foo'"));
    assert(extractBuildErrors("nothing bad", "arduino-cli compile failed") == ["arduino-cli compile failed"]);

    // 6. formatMemoryBar & color thresholds (<75 green, 75-89 yellow, >=90 red, NO_COLOR)
    auto prevNoColor = environment.get("NO_COLOR", "");
    scope(exit) {
        if (prevNoColor.length > 0) environment["NO_COLOR"] = prevNoColor;
        else environment.remove("NO_COLOR");
    }
    environment.remove("NO_COLOR");
    assert(formatMemoryBar(50, 20, true) == "\x1b[32m[##########..........]\x1b[0m");
    assert(formatMemoryBar(75, 20, true) == "\x1b[33m[###############.....]\x1b[0m");
    assert(formatMemoryBar(90, 20, true) == "\x1b[31m[##################..]\x1b[0m");
    assert(formatMemoryBar(120, 10, false) == "[##########]");
    assert(formatMemoryBar(0, 10, false) == "[..........]");

    environment["NO_COLOR"] = "1";
    assert(formatMemoryBar(95, 10, true) == "[##########]");

    // 7. JSON contracts & last_build.json persistence
    auto td = buildPath(tempDir(), "duino_builder_test");
    if (exists(td)) rmdirRecurse(td);
    mkdirRecurse(td);
    scope(exit) { if (exists(td)) rmdirRecurse(td); }

    saveLastBuildMetrics(td, "esp32:esp32:esp32s3:CDCOnBoot=cdc", true, esp);
    ResourceMetrics loadedMetrics;
    assert(loadLastBuildMetrics(td, "esp32:esp32:esp32s3", loadedMetrics));
    assert(loadedMetrics.flashBytes == 301194 && loadedMetrics.ramPercent == 4);
    ResourceMetrics mismatchMetrics;
    assert(!loadLastBuildMetrics(td, "arduino:avr:uno", mismatchMetrics));

    DuinoProject proj;
    proj.loaded = true;
    proj.name = "Demo";
    proj.boardName = "ESP32-S3";
    proj.fqbn = "esp32:esp32:esp32s3";
    proj.hardwareId = "02:00:00:00:00:01";
    proj.port = "/dev/ttyACM0";

    BuildResult br;
    br.ok = true;
    br.fqbn = "esp32:esp32:esp32s3";
    br.port = "/dev/ttyACM0";
    br.stage = "done";
    br.message = "Built";
    br.resources = esp;

    auto bJson = buildResultToJson("build", proj, br);
    assert(bJson["ok"].boolean == true);
    assert(bJson["target"].str == "esp32:esp32:esp32s3");
    assert(bJson["resources"]["flash_bytes"].integer == 301194);
    assert(bJson["resources"]["ram_percent"].integer == 4);
    assert(bJson["errors"].array.length == 0);

    auto fJson = flashResultToJson(proj, br, "02:00:00:00:00:01", "02:00:00:00:00:01");
    assert(fJson["expected_hardware_id"].str == "02:00:00:00:00:01");
    assert(fJson["detected_hardware_id"].str == "02:00:00:00:00:01");
    assert(fJson["resources"]["flash_percent"].integer == 22);

    auto feJson = flashErrorToJson("Demo", "verify", "Mismatch", "aa:bb", "cc:dd");
    assert(feJson["ok"].boolean == false);
    assert(feJson["stage"].str == "verify");
    assert(feJson["expected_hardware_id"].str == "aa:bb");
    assert(feJson["detected_hardware_id"].str == "cc:dd");

    DetectedBoard mb;
    mb.port = "/dev/ttyACM0";
    mb.mac = "02:00:00:00:00:01";
    mb.fqbn = "esp32:esp32:esp32s3";
    mb.runtime = "Dlang";
    auto sJson = statusResultToJson(proj, td, true, mb, "", true, loadedMetrics);
    assert(sJson["ok"].boolean == true);
    assert(sJson["connected"].boolean == true);
    assert(sJson["locked"].boolean == true);
    assert(sJson["target_match"].boolean == true);
    assert(sJson["mac"].str == "02:00:00:00:00:01");
    assert(sJson["port"].str == "/dev/ttyACM0");
    assert(sJson["resources"]["flash_percent"].integer == 22);

    // VID:PID-only board must NOT populate "mac"
    DetectedBoard vidPidBoard;
    vidPidBoard.port = "/dev/ttyUSB0";
    vidPidBoard.vendorId = "1a86";
    vidPidBoard.modelId = "7523";
    vidPidBoard.runtime = "Unknown / Custom";
    DuinoProject unlockedProj = proj;
    unlockedProj.hardwareId = "any";
    auto sVidPid = statusResultToJson(unlockedProj, td, true, vidPidBoard);
    assert(sVidPid["connected"].boolean == true);
    assert(sVidPid["detected_hardware_id"].str == "1a86:7523");
    assert(sVidPid["mac"].str == "");
    assert(sVidPid["board"]["mac"].str == "");

    // 8. backupBoardFiles copies only .py files
    auto prevCwd = getcwd();
    scope(exit) { import std.file : chdir; chdir(prevCwd); }
    import std.file : chdir;
    auto projBackupWork = buildPath(td, "work");
    auto mountMock = buildPath(td, "mount");
    mkdirRecurse(projBackupWork);
    mkdirRecurse(mountMock);
    writeFile(buildPath(mountMock, "code.py"), "print('hi')\n");
    writeFile(buildPath(mountMock, "boot_out.txt"), "CircuitPython\n");
    chdir(projBackupWork);
    DetectedBoard pyBoard;
    pyBoard.mountPoint = mountMock;
    backupBoardFiles(pyBoard, true);
    assert(exists(buildPath(projBackupWork, "backups", "code.py")));
    assert(!exists(buildPath(projBackupWork, "backups", "boot_out.txt")));

    // 9. AVR -mcpu mapping & ESP32 huge_app partition overflow helper
    assert(ldcTargetFlags("arduino:avr:uno") == ["-mtriple=avr", "-mcpu=atmega328p"]);
    assert(ldcTargetFlags("arduino:avr:nano") == ["-mtriple=avr", "-mcpu=atmega328p"]);
    assert(ldcTargetFlags("arduino:avr:mega") == ["-mtriple=avr", "-mcpu=atmega2560"]);
    assert(ldcTargetFlags("arduino:avr:leonardo") == ["-mtriple=avr", "-mcpu=atmega32u4"]);
    assert(ldcTargetFlags("arduino:avr:micro") == ["-mtriple=avr", "-mcpu=atmega32u4"]);
    assert(ldcTargetFlags("attiny:avr:attiny85") == ["-mtriple=avr", "-mcpu=attiny85"]);

    assert(applyEsp32HugeAppPartition("esp32:esp32:esp32") == "esp32:esp32:esp32:PartitionScheme=huge_app");
    assert(applyEsp32HugeAppPartition("esp32:esp32:esp32s3:CDCOnBoot=cdc") == "esp32:esp32:esp32s3:CDCOnBoot=cdc,PartitionScheme=huge_app");
    assert(applyEsp32HugeAppPartition("esp32:esp32:esp32s3:PartitionScheme=default,CDCOnBoot=cdc") == "esp32:esp32:esp32s3:PartitionScheme=huge_app,CDCOnBoot=cdc");
    assert(isEsp32DefaultPartitionOverflow("esp32:esp32:esp32s3:CDCOnBoot=cdc", "Sketch too big", overflow));
    assert(!isEsp32DefaultPartitionOverflow("esp32:esp32:esp32s3:PartitionScheme=huge_app", "Sketch too big", overflow));
    assert(!isEsp32DefaultPartitionOverflow("arduino:avr:uno", "Sketch too big", overflow));
}
