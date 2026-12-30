#!/data/data/com.termux/files/usr/bin/python3
"""
duino_termux_usb.py — Rootless Android Termux USB-Serial Bridge for Duino.

Invoked via `termux-usb -e /path/to/duino_termux_usb.py /dev/bus/usb/XXX/YYY`
with configuration passed via environment variables:
  DUINO_USB_MODE      : probe | rfc2217 | pty
  DUINO_USB_BAUD      : initial baud rate (default: 115200)
  DUINO_RFC_PORT      : TCP port for rfc2217 mode (0 = ephemeral free port)
  DUINO_USB_DTR_PULSE : 1 to pulse DTR/RTS for AVR Optiboot reset on pty start
  DUINO_USB_MONITOR   : 1 for serial monitor mode (safe DTR for native USB-CDC)

Supports CDC-ACM (ESP32-S3/C3/C6, Arduino UNO R3 16U2, RP2040 Pico),
CP210x (ESP32 DevKit V1), CH340/CH341, and FTDI FT232R/FT231X using
Termux's system libusb-1.0.so via ctypes (zero third-party Python deps).
"""
import ctypes
import json
import os
import pty
import select
import signal
import socket
import struct
import sys
import termios
import threading
import time

# ---------------------------------------------------------------------------
# libusb-1.0 ctypes bindings
# ---------------------------------------------------------------------------

LIBUSB_OPTION_NO_DEVICE_DISCOVERY = 2
LIBUSB_ERROR_TIMEOUT = -7
LIBUSB_ERROR_PIPE = -9
LIBUSB_TRANSFER_TYPE_BULK = 0x02

class libusb_device_descriptor(ctypes.Structure):
    _fields_ = [
        ("bLength", ctypes.c_uint8),
        ("bDescriptorType", ctypes.c_uint8),
        ("bcdUSB", ctypes.c_uint16),
        ("bDeviceClass", ctypes.c_uint8),
        ("bDeviceSubClass", ctypes.c_uint8),
        ("bDeviceProtocol", ctypes.c_uint8),
        ("bMaxPacketSize0", ctypes.c_uint8),
        ("idVendor", ctypes.c_uint16),
        ("idProduct", ctypes.c_uint16),
        ("bcdDevice", ctypes.c_uint16),
        ("iManufacturer", ctypes.c_uint8),
        ("iProduct", ctypes.c_uint8),
        ("iSerialNumber", ctypes.c_uint8),
        ("bNumConfigurations", ctypes.c_uint8),
    ]

class libusb_endpoint_descriptor(ctypes.Structure):
    _fields_ = [
        ("bLength", ctypes.c_uint8),
        ("bDescriptorType", ctypes.c_uint8),
        ("bEndpointAddress", ctypes.c_uint8),
        ("bmAttributes", ctypes.c_uint8),
        ("wMaxPacketSize", ctypes.c_uint16),
        ("bInterval", ctypes.c_uint8),
        ("bRefresh", ctypes.c_uint8),
        ("bSynchAddress", ctypes.c_uint8),
        ("extra", ctypes.POINTER(ctypes.c_uint8)),
        ("extra_length", ctypes.c_int),
    ]

class libusb_interface_descriptor(ctypes.Structure):
    _fields_ = [
        ("bLength", ctypes.c_uint8),
        ("bDescriptorType", ctypes.c_uint8),
        ("bInterfaceNumber", ctypes.c_uint8),
        ("bAlternateSetting", ctypes.c_uint8),
        ("bNumEndpoints", ctypes.c_uint8),
        ("bInterfaceClass", ctypes.c_uint8),
        ("bInterfaceSubClass", ctypes.c_uint8),
        ("bInterfaceProtocol", ctypes.c_uint8),
        ("iInterface", ctypes.c_uint8),
        ("endpoint", ctypes.POINTER(libusb_endpoint_descriptor)),
        ("extra", ctypes.POINTER(ctypes.c_uint8)),
        ("extra_length", ctypes.c_int),
    ]

class libusb_interface(ctypes.Structure):
    _fields_ = [
        ("altsetting", ctypes.POINTER(libusb_interface_descriptor)),
        ("num_altsetting", ctypes.c_int),
    ]

class libusb_config_descriptor(ctypes.Structure):
    _fields_ = [
        ("bLength", ctypes.c_uint8),
        ("bDescriptorType", ctypes.c_uint8),
        ("wTotalLength", ctypes.c_uint16),
        ("bNumInterfaces", ctypes.c_uint8),
        ("bConfigurationValue", ctypes.c_uint8),
        ("iConfiguration", ctypes.c_uint8),
        ("bmAttributes", ctypes.c_uint8),
        ("MaxPower", ctypes.c_uint8),
        ("interface", ctypes.POINTER(libusb_interface)),
        ("extra", ctypes.POINTER(ctypes.c_uint8)),
        ("extra_length", ctypes.c_int),
    ]


def load_libusb():
    lib = ctypes.CDLL("libusb-1.0.so")
    lib.libusb_set_option.argtypes = [ctypes.c_void_p, ctypes.c_int]
    lib.libusb_set_option.restype = ctypes.c_int
    lib.libusb_init.argtypes = [ctypes.POINTER(ctypes.c_void_p)]
    lib.libusb_init.restype = ctypes.c_int
    lib.libusb_wrap_sys_device.argtypes = [ctypes.c_void_p, ctypes.c_ssize_t, ctypes.POINTER(ctypes.c_void_p)]
    lib.libusb_wrap_sys_device.restype = ctypes.c_int
    lib.libusb_get_device.argtypes = [ctypes.c_void_p]
    lib.libusb_get_device.restype = ctypes.c_void_p
    lib.libusb_get_device_descriptor.argtypes = [ctypes.c_void_p, ctypes.POINTER(libusb_device_descriptor)]
    lib.libusb_get_device_descriptor.restype = ctypes.c_int
    lib.libusb_get_string_descriptor_ascii.argtypes = [ctypes.c_void_p, ctypes.c_uint8, ctypes.c_char_p, ctypes.c_int]
    lib.libusb_get_string_descriptor_ascii.restype = ctypes.c_int
    lib.libusb_get_active_config_descriptor.argtypes = [
        ctypes.c_void_p, ctypes.POINTER(ctypes.POINTER(libusb_config_descriptor))
    ]
    lib.libusb_get_active_config_descriptor.restype = ctypes.c_int
    lib.libusb_free_config_descriptor.argtypes = [ctypes.POINTER(libusb_config_descriptor)]
    lib.libusb_free_config_descriptor.restype = None
    lib.libusb_detach_kernel_driver.argtypes = [ctypes.c_void_p, ctypes.c_int]
    lib.libusb_detach_kernel_driver.restype = ctypes.c_int
    lib.libusb_claim_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
    lib.libusb_claim_interface.restype = ctypes.c_int
    lib.libusb_release_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
    lib.libusb_release_interface.restype = ctypes.c_int
    lib.libusb_control_transfer.argtypes = [
        ctypes.c_void_p, ctypes.c_uint8, ctypes.c_uint8,
        ctypes.c_uint16, ctypes.c_uint16, ctypes.c_char_p,
        ctypes.c_uint16, ctypes.c_uint,
    ]
    lib.libusb_control_transfer.restype = ctypes.c_int
    lib.libusb_bulk_transfer.argtypes = [
        ctypes.c_void_p, ctypes.c_uint8, ctypes.c_char_p,
        ctypes.c_int, ctypes.POINTER(ctypes.c_int), ctypes.c_uint,
    ]
    lib.libusb_bulk_transfer.restype = ctypes.c_int
    lib.libusb_close.argtypes = [ctypes.c_void_p]
    lib.libusb_exit.argtypes = [ctypes.c_void_p]
    return lib


class TermuxUsbSerial:
    """Unified USB-to-Serial driver over a Termux-USB wrapped libusb handle."""

    def __init__(self, fd: int, claim: bool = True):
        self.lib = load_libusb()
        self.lib.libusb_set_option(None, LIBUSB_OPTION_NO_DEVICE_DISCOVERY)
        self.ctx = ctypes.c_void_p()
        if self.lib.libusb_init(ctypes.byref(self.ctx)) != 0:
            raise RuntimeError("libusb_init failed")
        self.handle = ctypes.c_void_p()
        r = self.lib.libusb_wrap_sys_device(self.ctx, fd, ctypes.byref(self.handle))
        if r != 0:
            self.lib.libusb_exit(self.ctx)
            raise RuntimeError(f"libusb_wrap_sys_device failed ({r})")

        self.dev = self.lib.libusb_get_device(self.handle)
        self.desc = libusb_device_descriptor()
        self.lib.libusb_get_device_descriptor(self.dev, ctypes.byref(self.desc))

        self.vid = self.desc.idVendor
        self.pid = self.desc.idProduct
        self.vendor = self._get_str(self.desc.iManufacturer)
        self.product = self._get_str(self.desc.iProduct)
        self.serial = self._get_str(self.desc.iSerialNumber)

        self.driver = "unknown"
        self.ctrl_if = 0
        self.data_if = 0
        self.ep_out = 0
        self.ep_in = 0
        self.ep_in_max = 64
        self.claimed_ifs = []
        self.lock = threading.Lock()
        self.baud = 115200
        self.dtr = False
        self.rts = False

        self._detect_driver_and_endpoints()
        if claim:
            self._claim_and_init()

    def _get_str(self, idx: int) -> str:
        if not idx:
            return ""
        buf = ctypes.create_string_buffer(256)
        n = self.lib.libusb_get_string_descriptor_ascii(self.handle, idx, buf, 256)
        return buf.value.decode("utf-8", errors="replace").strip() if n > 0 else ""

    def _detect_driver_and_endpoints(self):
        cfg = ctypes.POINTER(libusb_config_descriptor)()
        if self.lib.libusb_get_active_config_descriptor(self.dev, ctypes.byref(cfg)) != 0:
            return
        try:
            c = cfg.contents
            ifaces = []
            for i in range(c.bNumInterfaces):
                iface = c.interface[i]
                if iface.num_altsetting <= 0:
                    continue
                alt = iface.altsetting[0]
                bulk_in = None
                bulk_out = None
                bulk_in_max = 64
                for e in range(alt.bNumEndpoints):
                    ep = alt.endpoint[e]
                    if (ep.bmAttributes & 0x03) == LIBUSB_TRANSFER_TYPE_BULK:
                        if ep.bEndpointAddress & 0x80:
                            if bulk_in is None:
                                bulk_in = ep.bEndpointAddress
                                bulk_in_max = ep.wMaxPacketSize or 64
                        else:
                            if bulk_out is None:
                                bulk_out = ep.bEndpointAddress
                ifaces.append({
                    "num": alt.bInterfaceNumber,
                    "cls": alt.bInterfaceClass,
                    "sub": alt.bInterfaceSubClass,
                    "proto": alt.bInterfaceProtocol,
                    "in": bulk_in,
                    "out": bulk_out,
                    "in_max": bulk_in_max,
                })

            # 1. Known vendor USB-UART bridge chips
            if self.vid == 0x10C4 and self.pid in (0xEA60, 0xEA70, 0xEA71):
                self.driver = "cp210x"
                for inf in ifaces:
                    if inf["in"] and inf["out"]:
                        self.ctrl_if = inf["num"]
                        self.data_if = inf["num"]
                        self.ep_in = inf["in"]
                        self.ep_out = inf["out"]
                        self.ep_in_max = inf["in_max"]
                        return

            if self.vid == 0x1A86 and self.pid in (0x7523, 0x5523, 0x7522):
                self.driver = "ch340"
                for inf in ifaces:
                    if inf["in"] and inf["out"]:
                        self.ctrl_if = inf["num"]
                        self.data_if = inf["num"]
                        self.ep_in = inf["in"]
                        self.ep_out = inf["out"]
                        self.ep_in_max = inf["in_max"]
                        return

            if self.vid == 0x0403 and self.pid in (0x6001, 0x6010, 0x6011, 0x6014, 0x6015):
                self.driver = "ftdi"
                for inf in ifaces:
                    if inf["in"] and inf["out"]:
                        self.ctrl_if = inf["num"]
                        self.data_if = inf["num"]
                        self.ep_in = inf["in"]
                        self.ep_out = inf["out"]
                        self.ep_in_max = inf["in_max"]
                        return

            # 2. Standard USB CDC-ACM (ESP32-S3/C3 303a:1001, UNO R3 2341:0043, Pico 2e8a:000a, CH343 1a86:55d4)
            cdc_ctrl = None
            cdc_data = None
            for inf in ifaces:
                if inf["cls"] == 0x02 and cdc_ctrl is None:
                    cdc_ctrl = inf["num"]
                elif inf["cls"] == 0x0A and inf["in"] and inf["out"] and cdc_data is None:
                    cdc_data = inf
            if cdc_data is not None:
                self.driver = "cdc_acm"
                self.ctrl_if = cdc_ctrl if cdc_ctrl is not None else cdc_data["num"]
                self.data_if = cdc_data["num"]
                self.ep_in = cdc_data["in"]
                self.ep_out = cdc_data["out"]
                self.ep_in_max = cdc_data["in_max"]
                return

            # 3. Fallback: first interface with bulk IN + OUT
            for inf in ifaces:
                if inf["in"] and inf["out"]:
                    self.driver = "cdc_acm"
                    self.ctrl_if = inf["num"]
                    self.data_if = inf["num"]
                    self.ep_in = inf["in"]
                    self.ep_out = inf["out"]
                    self.ep_in_max = inf["in_max"]
                    return
        finally:
            self.lib.libusb_free_config_descriptor(cfg)

    def _ctrl(self, req_type: int, req: int, val: int, idx: int, data: bytes = b"", timeout: int = 1000) -> int:
        buf = data if data else None
        return self.lib.libusb_control_transfer(
            self.handle, req_type, req, val, idx, buf, len(data), timeout
        )

    def _claim_and_init(self):
        if self.driver == "unknown" or not self.ep_in or not self.ep_out:
            raise RuntimeError(f"Unsupported USB serial device {self.vid:04x}:{self.pid:04x}")
        to_claim = [self.ctrl_if]
        if self.data_if != self.ctrl_if:
            to_claim.append(self.data_if)
        for iface in to_claim:
            self.lib.libusb_detach_kernel_driver(self.handle, iface)
            r = self.lib.libusb_claim_interface(self.handle, iface)
            if r != 0:
                raise RuntimeError(f"claim_interface({iface}) failed ({r})")
            self.claimed_ifs.append(iface)

        if self.driver == "cp210x":
            self._ctrl(0x41, 0x00, 0x0001, self.ctrl_if)  # IFC_ENABLE = 1
            self._ctrl(0x41, 0x03, 0x0800, self.ctrl_if)  # 8N1
        elif self.driver == "ch340":
            self._ctrl(0x40, 0xA1, 0x0000, 0x0000)        # SERIAL_INIT
            self._ctrl(0x40, 0x9A, 0x2518, 0x00C3)        # 8N1 LCR
        elif self.driver == "ftdi":
            self._ctrl(0x40, 0x00, 0x0000, self.ctrl_if + 1)  # RESET
            self._ctrl(0x40, 0x04, 0x0008, self.ctrl_if + 1)  # 8N1

    def set_line_coding(self, baud: int = 115200, data_bits: int = 8, stop_bits: int = 0, parity: int = 0):
        self.baud = baud
        with self.lock:
            if self.driver == "cdc_acm":
                payload = struct.pack("<IBBB", baud, stop_bits, parity, data_bits)
                self._ctrl(0x21, 0x20, 0, self.ctrl_if, payload)
            elif self.driver == "cp210x":
                payload = struct.pack("<I", baud)
                self._ctrl(0x41, 0x1E, 0, self.ctrl_if, payload)  # SET_BAUDRATE
            elif self.driver == "ch340":
                # Standard CH340 clock divisor calculation (12 MHz base)
                clk = 12000000
                factor = 0
                divisor = 3
                if baud <= 0:
                    baud = 115200
                for ps, div in ((3, 1), (2, 8), (1, 64), (0, 512)):
                    f = (clk // div) // baud
                    if 2 <= f <= 256:
                        divisor = ps
                        factor = 256 - f
                        break
                val = ((factor & 0xFF) << 8) | (divisor | 0x80)
                self._ctrl(0x40, 0x9A, 0x1312, val)
                self._ctrl(0x40, 0x9A, 0x0F2C, 0x0000)
            elif self.driver == "ftdi":
                # 3 MHz base clock
                div = max(1, int(round(3000000 / baud)))
                self._ctrl(0x40, 0x03, div & 0x3FFF, self.ctrl_if + 1)

    def set_control_line_state(self, dtr: bool, rts: bool):
        self.dtr = dtr
        self.rts = rts
        with self.lock:
            if self.driver == "cdc_acm":
                val = (1 if dtr else 0) | (2 if rts else 0)
                self._ctrl(0x21, 0x22, val, self.ctrl_if)
            elif self.driver == "cp210x":
                # Bits 0=DTR, 1=RTS; Bits 8=write DTR mask, 9=write RTS mask
                val = 0x0300 | (0x0001 if dtr else 0) | (0x0002 if rts else 0)
                self._ctrl(0x41, 0x07, val, self.ctrl_if)
            elif self.driver == "ch340":
                # CH340 modem control bits are active-low: bit 5 = DTR, bit 6 = RTS
                val = 0
                if not dtr:
                    val |= 0x20
                if not rts:
                    val |= 0x40
                self._ctrl(0x40, 0xA4, (~((0x20 if dtr else 0) | (0x40 if rts else 0))) & 0xFF, 0)
            elif self.driver == "ftdi":
                val = 0x0300 | (0x0001 if dtr else 0) | (0x0002 if rts else 0)
                self._ctrl(0x40, 0x01, val, self.ctrl_if + 1)

    def write(self, data: bytes, timeout_ms: int = 1000) -> int:
        if not data:
            return 0
        total = 0
        while total < len(data):
            chunk = data[total : total + 512]
            transferred = ctypes.c_int(0)
            with self.lock:
                r = self.lib.libusb_bulk_transfer(
                    self.handle, self.ep_out, chunk, len(chunk), ctypes.byref(transferred), timeout_ms
                )
            if r not in (0, LIBUSB_ERROR_TIMEOUT):
                raise RuntimeError(f"bulk write error {r}")
            if transferred.value == 0 and r == LIBUSB_ERROR_TIMEOUT:
                break
            total += transferred.value
        return total

    def read(self, size: int = 512, timeout_ms: int = 40) -> bytes:
        buf = ctypes.create_string_buffer(size)
        transferred = ctypes.c_int(0)
        r = self.lib.libusb_bulk_transfer(
            self.handle, self.ep_in, buf, size, ctypes.byref(transferred), timeout_ms
        )
        if r in (0, LIBUSB_ERROR_TIMEOUT):
            raw = buf.raw[:transferred.value]
            if self.driver == "ftdi" and raw:
                # FTDI prepends 2 modem status bytes to every packet of size ep_in_max
                pkt = self.ep_in_max or 64
                out = bytearray()
                for off in range(0, len(raw), pkt):
                    seg = raw[off : off + pkt]
                    if len(seg) > 2:
                        out.extend(seg[2:])
                return bytes(out)
            return raw
        raise RuntimeError(f"bulk read error {r}")

    def close(self):
        if self.driver == "cp210x" and self.claimed_ifs:
            try:
                self._ctrl(0x41, 0x00, 0x0000, self.ctrl_if)  # IFC_ENABLE = 0
            except Exception:
                pass
        for iface in reversed(self.claimed_ifs):
            try:
                self.lib.libusb_release_interface(self.handle, iface)
            except Exception:
                pass
        self.claimed_ifs.clear()
        try:
            self.lib.libusb_close(self.handle)
        except Exception:
            pass
        try:
            self.lib.libusb_exit(self.ctx)
        except Exception:
            pass


# ---------------------------------------------------------------------------
# Mode 1: probe (non-destructive USB descriptor JSON)
# ---------------------------------------------------------------------------

def run_probe(fd: int):
    usb = TermuxUsbSerial(fd, claim=False)
    try:
        info = {
            "vid": f"{usb.vid:04x}",
            "pid": f"{usb.pid:04x}",
            "vendor": usb.vendor,
            "product": usb.product,
            "serial": usb.serial,
            "driver": usb.driver,
        }
        print(json.dumps(info), flush=True)
    finally:
        usb.close()


# ---------------------------------------------------------------------------
# Mode 2: rfc2217 (TCP RFC2217 bridge for esptool chip-id / write-flash)
# ---------------------------------------------------------------------------

IAC = 255
DONT = 254
DO = 253
WONT = 252
WILL = 251
SB = 250
SE = 240
COM_PORT_OPTION = 44
BINARY = 0
SGA = 3

SET_BAUDRATE = 1
SET_DATASIZE = 2
SET_PARITY = 3
SET_STOPSIZE = 4
SET_CONTROL = 5
SET_LINESTATE_MASK = 10
SET_MODEMSTATE_MASK = 11
PURGE_DATA = 12


def escape_telnet(data: bytes) -> bytes:
    return data.replace(b"\xff", b"\xff\xff")


def write_ready_file(endpoint: str):
    ready_path = os.environ.get("DUINO_USB_READY_FILE", "").strip()
    if not ready_path:
        return
    tmp_path = f"{ready_path}.tmp.{os.getpid()}"
    payload = json.dumps({"pid": os.getpid(), "endpoint": endpoint})
    with open(tmp_path, "w", encoding="utf-8") as f:
        f.write(payload)
    os.replace(tmp_path, ready_path)


def run_rfc2217(fd: int):
    req_port = int(os.environ.get("DUINO_RFC_PORT", "0"))
    baud = int(os.environ.get("DUINO_USB_BAUD", "115200"))
    oneshot = os.environ.get("DUINO_RFC_ONESHOT", "1") != "0"

    usb = TermuxUsbSerial(fd, claim=True)
    usb.set_line_coding(baud)

    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", req_port))
    actual_port = srv.getsockname()[1]
    srv.listen(1)
    srv.settimeout(60.0)

    stop_all = threading.Event()

    def on_sig(signum, frame):
        stop_all.set()
        try:
            srv.close()
        except Exception:
            pass

    signal.signal(signal.SIGTERM, on_sig)
    signal.signal(signal.SIGINT, on_sig)

    endpoint = f"rfc2217://127.0.0.1:{actual_port}"
    write_ready_file(endpoint)
    print(f"READY {endpoint}", flush=True)

    try:
        while not stop_all.is_set():
            try:
                conn, _ = srv.accept()
            except socket.timeout:
                break
            except OSError:
                break

            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            conn_stop = threading.Event()

            def usb_reader():
                while not conn_stop.is_set() and not stop_all.is_set():
                    try:
                        chunk = usb.read(512, 30)
                        if chunk:
                            conn.sendall(escape_telnet(chunk))
                    except Exception:
                        conn_stop.set()
                        break

            t = threading.Thread(target=usb_reader, daemon=True)
            t.start()

            state = "DATA"
            iac_cmd = 0
            sb_buf = bytearray()
            out_buf = bytearray()

            def send_sub(subcmd: int, payload: bytes):
                resp = bytes([IAC, SB, COM_PORT_OPTION, subcmd + 100]) + escape_telnet(payload) + bytes([IAC, SE])
                conn.sendall(resp)

            def handle_sb(buf: bytes):
                if not buf or buf[0] != COM_PORT_OPTION or len(buf) < 2:
                    return
                cmd = buf[1]
                arg = buf[2:]
                if cmd == SET_BAUDRATE and len(arg) == 4:
                    new_baud = struct.unpack(">I", arg)[0]
                    if new_baud > 0:
                        usb.set_line_coding(baud=new_baud)
                    send_sub(SET_BAUDRATE, struct.pack(">I", usb.baud))
                elif cmd == SET_DATASIZE and len(arg) == 1:
                    send_sub(SET_DATASIZE, bytes([8]))
                elif cmd == SET_PARITY and len(arg) == 1:
                    send_sub(SET_PARITY, bytes([1]))
                elif cmd == SET_STOPSIZE and len(arg) == 1:
                    send_sub(SET_STOPSIZE, bytes([1]))
                elif cmd == SET_CONTROL and len(arg) == 1:
                    val = arg[0]
                    if val == 8:    # DTR ON
                        usb.set_control_line_state(True, usb.rts)
                    elif val == 9:  # DTR OFF
                        usb.set_control_line_state(False, usb.rts)
                    elif val == 11: # RTS ON
                        usb.set_control_line_state(usb.dtr, True)
                    elif val == 12: # RTS OFF
                        usb.set_control_line_state(usb.dtr, False)
                    send_sub(SET_CONTROL, bytes([val]))
                elif cmd == PURGE_DATA and len(arg) == 1:
                    for _ in range(5):
                        if not usb.read(512, 5):
                            break
                    send_sub(PURGE_DATA, arg)
                elif cmd in (SET_LINESTATE_MASK, SET_MODEMSTATE_MASK) and len(arg) == 1:
                    send_sub(cmd, arg)

            try:
                while not conn_stop.is_set() and not stop_all.is_set():
                    data = conn.recv(4096)
                    if not data:
                        break
                    out_buf.clear()
                    for b in data:
                        if state == "DATA":
                            if b == IAC:
                                state = "IAC"
                            else:
                                out_buf.append(b)
                        elif state == "IAC":
                            if b == IAC:
                                out_buf.append(IAC)
                                state = "DATA"
                            elif b in (DO, DONT, WILL, WONT):
                                iac_cmd = b
                                state = "OPT"
                            elif b == SB:
                                sb_buf.clear()
                                state = "SB"
                            else:
                                state = "DATA"
                        elif state == "OPT":
                            opt = b
                            if iac_cmd == DO:
                                if opt in (COM_PORT_OPTION, BINARY, SGA):
                                    conn.sendall(bytes([IAC, WILL, opt]))
                                else:
                                    conn.sendall(bytes([IAC, WONT, opt]))
                            elif iac_cmd == WILL:
                                if opt in (COM_PORT_OPTION, BINARY, SGA):
                                    conn.sendall(bytes([IAC, DO, opt]))
                                else:
                                    conn.sendall(bytes([IAC, DONT, opt]))
                            state = "DATA"
                        elif state == "SB":
                            if b == IAC:
                                state = "SB_IAC"
                            else:
                                sb_buf.append(b)
                        elif state == "SB_IAC":
                            if b == IAC:
                                sb_buf.append(IAC)
                                state = "SB"
                            elif b == SE:
                                handle_sb(bytes(sb_buf))
                                state = "DATA"
                            else:
                                state = "DATA"
                    if out_buf:
                        usb.write(bytes(out_buf))
            except Exception:
                pass
            finally:
                conn_stop.set()
                try:
                    conn.close()
                except Exception:
                    pass
                t.join(timeout=1.0)

            if oneshot:
                break
    finally:
        try:
            srv.close()
        except Exception:
            pass
        usb.close()


# ---------------------------------------------------------------------------
# Mode 3: pty (POSIX PTY bridge for duino monitor & avrdude)
# ---------------------------------------------------------------------------

def run_pty(fd: int):
    baud = int(os.environ.get("DUINO_USB_BAUD", "115200"))
    dtr_pulse = os.environ.get("DUINO_USB_DTR_PULSE", "0") == "1"
    monitor_mode = os.environ.get("DUINO_USB_MONITOR", "0") == "1"

    usb = TermuxUsbSerial(fd, claim=True)
    usb.set_line_coding(baud)

    if dtr_pulse:
        # AVR Optiboot auto-reset pulse (DTR low -> high)
        usb.set_control_line_state(False, False)
        time.sleep(0.05)
        usb.set_control_line_state(True, True)
        time.sleep(0.05)
    elif monitor_mode:
        # Native USB-CDC (ESP32-S3/C3, Pico) requires DTR=1, RTS=0 to stream Serial.println
        # without triggering reset; external UART bridges stay DTR=0, RTS=0 to avoid reset.
        if usb.driver == "cdc_acm" and usb.vid in (0x303A, 0x2E8A):
            usb.set_control_line_state(True, False)
        else:
            usb.set_control_line_state(False, False)

    master_fd, slave_fd = pty.openpty()
    slave_name = os.ttyname(slave_fd)

    # Set slave to raw mode so bytes pass unmodified
    attrs = termios.tcgetattr(slave_fd)
    attrs[0] = 0  # iflag
    attrs[1] = 0  # oflag
    attrs[2] = (attrs[2] & ~(termios.PARENB | termios.CSTOPB)) | termios.CS8 | termios.CLOCAL | termios.CREAD
    attrs[3] = 0  # lflag
    termios.tcsetattr(slave_fd, termios.TCSANOW, attrs)

    stop = threading.Event()

    def on_sig(signum, frame):
        stop.set()

    signal.signal(signal.SIGTERM, on_sig)
    signal.signal(signal.SIGINT, on_sig)

    write_ready_file(slave_name)
    print(f"READY {slave_name}", flush=True)

    def usb_to_pty():
        while not stop.is_set():
            try:
                chunk = usb.read(512, 40)
                if chunk:
                    os.write(master_fd, chunk)
            except Exception:
                stop.set()
                break

    t = threading.Thread(target=usb_to_pty, daemon=True)
    t.start()

    try:
        while not stop.is_set():
            r, _, _ = select.select([master_fd], [], [], 0.1)
            if r:
                try:
                    data = os.read(master_fd, 4096)
                    if not data:
                        break
                    usb.write(data)
                except OSError:
                    break
    finally:
        stop.set()
        try:
            os.close(master_fd)
        except Exception:
            pass
        try:
            os.close(slave_fd)
        except Exception:
            pass
        t.join(timeout=1.0)
        usb.close()


def main():
    if len(sys.argv) < 2:
        print("Usage: DUINO_USB_MODE=probe|rfc2217|pty termux-usb -e duino_termux_usb.py <usb_dev>", file=sys.stderr)
        sys.exit(2)
    fd = int(sys.argv[1])
    mode = os.environ.get("DUINO_USB_MODE", "probe").strip().lower()
    if mode == "probe":
        run_probe(fd)
    elif mode == "rfc2217":
        run_rfc2217(fd)
    elif mode == "pty":
        run_pty(fd)
    else:
        print(f"Unknown DUINO_USB_MODE: {mode}", file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main()
