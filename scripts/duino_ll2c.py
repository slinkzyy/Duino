#!/usr/bin/env python3
"""
duino_ll2c.py — Lower optimized 32-bit LLVM IR (after opt -passes='internalize,inline,sroa,globaldce,reg2mem')
into portable C99 for Xtensa targets (ESP32 / ESP32-S2 / ESP32-S3 / ESP8266).
"""
import re
import struct
import sys

def c_ident(name: str) -> str:
    name = name.lstrip('@%')
    if name.startswith('"') and name.endswith('"'):
        name = name[1:-1]
    out = re.sub(r'[^a-zA-Z0-9_]', '_', name)
    if not out or out[0].isdigit():
        out = 'v_' + out
    return out

def c_type(ll_type: str) -> str:
    t = ll_type.strip()
    if t == 'void': return 'void'
    if t == 'i1': return 'uint8_t'
    if t == 'i8': return 'uint8_t'
    if t == 'i16': return 'uint16_t'
    if t == 'i32': return 'uint32_t'
    if t == 'i64': return 'uint64_t'
    if t == 'float': return 'float'
    if t == 'double': return 'double'
    if t == 'ptr' or t.endswith('*'): return 'void*'
    m_arr = re.match(r'^\[(\d+)\s+x\s+([^\]]+)\]$', t)
    if m_arr:
        n = m_arr.group(1)
        ety = c_ident(m_arr.group(2).strip())
        return f'arr_{n}_{ety}'
    if t.startswith('%'): return c_ident(t)
    return 'uint32_t'

def is_aggregate_type(ll_type: str) -> bool:
    t = ll_type.strip()
    return t.startswith('%') or t.startswith('[')

def signed_c_type(ll_type: str) -> str:
    t = ll_type.strip()
    if t == 'i8': return 'int8_t'
    if t == 'i16': return 'int16_t'
    if t == 'i32': return 'int32_t'
    if t == 'i64': return 'int64_t'
    return 'int32_t'

def parse_c_string(raw: str) -> str:
    def repl(m):
        return f'\\x{m.group(1)}'
    return re.sub(r'\\([0-9A-Fa-f]{2})', repl, raw)

def format_val(val: str, ty: str = 'i32') -> str:
    val = val.strip()
    if val == 'true': return '1'
    if val == 'false': return '0'
    if val in ('null', 'zeroinitializer', 'poison', 'undef'):
        if is_aggregate_type(ty):
            return f'({c_type(ty)}){{0}}'
        return '0'
    m_gep_in = re.match(r'^getelementptr(?:\s+inbounds|\s+nuw)*\s*\(\s*([^,]+),\s*ptr\s+(@[^\s,]+),\s*(.+)\)$', val)
    if m_gep_in:
        base_raw = m_gep_in.group(1).strip()
        sym = c_ident(m_gep_in.group(2))
        idxs = [x.strip() for x in m_gep_in.group(3).split(',') if x.strip()]
        m_arr = re.match(r'^\[(\d+)\s+x\s+([^\]]+)\]$', base_raw)
        if m_arr:
            ety = c_type(m_arr.group(2))
            off = idxs[-1].split()[-1] if idxs else '0'
            return f'((void*)((({ety}*)(&{sym})) + ({off})))'
        ety = c_type(base_raw)
        off = idxs[-1].split()[-1] if idxs else '0'
        return f'((void*)((({ety}*)(&{sym})) + ({off})))'
    if re.match(r'^f0x[0-9A-Fa-f]+$', val):
        bits = int(val[1:], 16)
        flt = struct.unpack('>f', struct.pack('>I', bits))[0]
        return f'{flt:.9e}f'
    if ty in ('float', 'double') and re.match(r'^0x[0-9A-Fa-f]{16}$', val):
        bits = int(val, 16)
        dbl = struct.unpack('>d', struct.pack('>Q', bits))[0]
        return f'{dbl:.9e}f' if ty == 'float' else f'{dbl:.17e}'
    if val.startswith('@') or val.startswith('%'):
        name = c_ident(val)
        if val.startswith('@'):
            return f'((void*)&{name})' if ty == 'ptr' else name
        return name
    return val

def split_type_and_val(part: str):
    s = part.strip()
    if s.startswith('['):
        depth = 0
        for idx, ch in enumerate(s):
            if ch == '[':
                depth += 1
            elif ch == ']':
                depth -= 1
                if depth == 0:
                    return s[:idx + 1].strip(), s[idx + 1:].strip()
    toks = s.split(None, 1)
    if len(toks) == 2:
        return toks[0].strip(), toks[1].strip()
    return '', s

def format_const_init(val: str, ty: str) -> str:
    v = val.strip()
    t = ty.strip()
    if v in ('zeroinitializer', 'undef', 'poison'):
        if t.startswith('['):
            return '{ { 0 } }'
        if t.startswith('%'):
            return '{ 0 }'
        return '0'
    if t.startswith('[') and v.startswith('[') and v.endswith(']'):
        inner_vals = []
        for elem in split_top_level_comma(v[1:-1]):
            ety, eval_s = split_type_and_val(elem)
            if ety:
                inner_vals.append(format_const_init(eval_s, ety))
        return '{ { ' + ', '.join(inner_vals) + ' } }'
    if t.startswith('%') and v.startswith('{') and v.endswith('}'):
        inner_vals = []
        for elem in split_top_level_comma(v[1:-1]):
            ety, eval_s = split_type_and_val(elem)
            if ety:
                inner_vals.append(format_const_init(eval_s, ety))
        return '{ ' + ', '.join(inner_vals) + ' }'
    return format_val(v, t)

def strip_metadata(line: str) -> str:
    # Remove trailing comment outside quotes
    in_quotes = False
    escaped = False
    for idx, ch in enumerate(line):
        if escaped:
            escaped = False
            continue
        if ch == '\\' and in_quotes:
            escaped = True
            continue
        if ch == '"':
            in_quotes = not in_quotes
        elif ch == ';' and not in_quotes:
            line = line[:idx]
            break
    line = line.strip()
    # Remove trailing !metadata tags outside quotes
    line = re.sub(r'(,\s*![a-zA-Z0-9_.]+(\s*![0-9]+)?)+$', '', line).strip()
    return line

def split_top_level_comma(s: str) -> list:
    parts = []
    depth = 0
    in_quotes = False
    escaped = False
    start = 0
    for idx, ch in enumerate(s):
        if escaped:
            escaped = False
            continue
        if ch == '\\' and in_quotes:
            escaped = True
            continue
        if ch == '"':
            in_quotes = not in_quotes
        elif not in_quotes:
            if ch in '([{<':
                depth += 1
            elif ch in ')]}>' and depth > 0:
                depth -= 1
            elif ch == ',' and depth == 0:
                parts.append(s[start:idx].strip())
                start = idx + 1
    tail = s[start:].strip()
    if tail:
        parts.append(tail)
    return parts

def strip_arg_attrs(toks: list) -> list:
    out = []
    skip_next = False
    for t in toks:
        if skip_next:
            skip_next = False
            continue
        if t in ('align', 'byval', 'sret', 'inalloca', 'preallocated', 'dereferenceable', 'dereferenceable_or_null', 'captures'):
            skip_next = True
            continue
        if t.startswith(('inreg', 'zeroext', 'signext', 'nonnull', 'noalias', 'returned',
                         'nocapture', 'readonly', 'writeonly', 'noundef', 'writable',
                         'dead_on_unwind', 'align', 'dereferenceable', 'captures(', 'range(',
                         'sret(', 'byval(', 'inalloca(', 'preallocated(')):
            continue
        out.append(t)
    return out

def convert_ll_to_c(ll_text: str) -> str:
    lines = ll_text.splitlines()
    out = [
        '/* Auto-generated by Duino LLVM-IR-to-C backend for Xtensa */',
        '#include <stdint.h>',
        '#include <stdbool.h>',
        '#include <stddef.h>',
        '#include <string.h>',
        '#include <math.h>',
        ''
    ]

    structs = {}
    emitted_arrays = set()
    global_ptr_syms = set()

    def ensure_array_typedef(ll_type: str):
        m_arr = re.match(r'^\[(\d+)\s+x\s+([^\]]+)\]$', ll_type.strip())
        if not m_arr:
            return
        n = m_arr.group(1)
        inner = m_arr.group(2).strip()
        ensure_array_typedef(inner)
        cname = c_type(ll_type)
        if cname not in emitted_arrays:
            emitted_arrays.add(cname)
            out.append(f'typedef struct {{ {c_type(inner)} elem[{n}]; }} {cname};')

    # Pre-scan array types `[N x T]` used in structs/functions/allocas
    for raw in lines:
        line = strip_metadata(raw)
        for m_arr in re.finditer(r'\[(\d+)\s+x\s+([a-zA-Z0-9_%.*]+)\]', line):
            ensure_array_typedef(m_arr.group(0))
    if emitted_arrays:
        out.append('')

    # 1. Struct types: %duino.Pin = type { i8 }
    for raw in lines:
        line = strip_metadata(raw)
        m = re.match(r'^(%[^\s=]+)\s*=\s*type\s*\{\s*([^}]*)\s*\}$', line)
        if m:
            sname = c_ident(m.group(1))
            fields = [f.strip() for f in split_top_level_comma(m.group(2)) if f.strip()]
            structs[m.group(1)] = fields
            out.append('typedef struct {')
            if not fields:
                out.append('    uint8_t _empty;')
            else:
                for idx, fty in enumerate(fields):
                    out.append(f'    {c_type(fty)} f{idx};')
            out.append(f'}} {sname};')
            out.append('')

    # 2. External declarations
    out.append('extern void duino_pin_mode(uint8_t, uint8_t);')
    out.append('extern void duino_digital_write(uint8_t, uint8_t);')
    out.append('extern int32_t duino_digital_read(uint8_t);')
    out.append('extern int32_t duino_analog_read(uint8_t);')
    out.append('extern int32_t duino_analog_read_mv(uint8_t);')
    out.append('extern void duino_analog_resolution(uint8_t);')
    out.append('extern void duino_pwm_config(uint8_t, uint32_t, uint8_t);')
    out.append('extern void duino_analog_write(uint8_t, int32_t);')
    out.append('extern void duino_tone(uint8_t, uint32_t, uint32_t);')
    out.append('extern void duino_no_tone(uint8_t);')
    out.append('extern int32_t duino_touch_read(uint8_t);')
    out.append('extern void duino_shift_out(uint8_t, uint8_t, uint8_t, uint8_t);')
    out.append('extern void duino_attach_interrupt(uint8_t, void*, uint8_t);')
    out.append('extern void duino_detach_interrupt(uint8_t);')
    out.append('extern void duino_delay(uint32_t);')
    out.append('extern void duino_delay_us(uint32_t);')
    out.append('extern uint32_t duino_millis(void);')
    out.append('extern uint32_t duino_micros(void);')
    out.append('extern void duino_serial_begin(uint32_t);')
    out.append('extern void duino_serial_wait_host(uint32_t);')
    out.append('extern int32_t duino_serial_available(void);')
    out.append('extern int32_t duino_serial_read(void);')
    out.append('extern void duino_serial_print_str(const void*);')
    out.append('extern void duino_serial_println_str(const void*);')
    out.append('extern void duino_serial_print_int(int32_t);')
    out.append('extern void duino_serial_println_int(int32_t);')
    out.append('extern void duino_serial_print_float(float, int32_t);')
    out.append('extern void duino_serial_println_float(float, int32_t);')
    out.append('extern void duino_rgb_write(uint8_t, uint8_t, uint8_t, uint8_t);')
    out.append('extern uint32_t duino_pulse_in(uint8_t, uint8_t, uint32_t);')
    out.append('extern void duino_i2c_begin(int32_t, int32_t, uint32_t);')
    out.append('extern int32_t duino_i2c_ping(uint8_t);')
    out.append('extern int32_t duino_i2c_write_reg(uint8_t, uint8_t, uint8_t);')
    out.append('extern int32_t duino_i2c_read_reg(uint8_t, uint8_t);')
    out.append('extern int32_t duino_i2c_read_bytes(uint8_t, uint8_t, void*, uint32_t);')
    out.append('extern void duino_spi_begin(int32_t, int32_t, int32_t);')
    out.append('extern void duino_spi_begin_tx(uint32_t);')
    out.append('extern void duino_spi_end_tx(void);')
    out.append('extern uint8_t duino_spi_transfer(uint8_t);')
    out.append('extern void duino_wifi_connect(const void*, const void*, uint8_t);')
    out.append('extern int32_t duino_wifi_connected(void);')
    out.append('extern int32_t duino_wifi_rssi(void);')
    out.append('extern void duino_wifi_show_info(void);')
    out.append('extern int32_t duino_espnow_init(void);')
    out.append('extern int32_t duino_espnow_send(const void*, const void*, uint32_t);')
    out.append('extern int32_t duino_espnow_available(void);')
    out.append('extern int32_t duino_espnow_recv(void*, uint32_t, void*);')
    out.append('extern int32_t duino_nvs_put_int(const void*, int32_t);')
    out.append('extern int32_t duino_nvs_get_int(const void*, int32_t);')
    out.append('extern int32_t duino_nvs_put_float(const void*, float);')
    out.append('extern float duino_nvs_get_float(const void*, float);')
    out.append('extern int32_t duino_nvs_write_bytes(const void*, const void*, uint32_t);')
    out.append('extern int32_t duino_nvs_read_bytes(const void*, void*, uint32_t);')
    out.append('extern void duino_wdt_enable(uint32_t);')
    out.append('extern void duino_wdt_feed(void);')
    out.append('extern void duino_wdt_disable(void);')
    out.append('extern void duino_deep_sleep_ms(uint32_t);')
    out.append('extern uint32_t duino_free_heap(void);')
    out.append('extern void duino_yield(void);')

    TYPE_PAT = r'(?:void|i\d+|float|double|ptr|%[^\s,()]+|\[\d+\s+x\s+[^\]]+\])'
    emitted_externs = {
        'duino_pin_mode', 'duino_digital_write', 'duino_digital_read',
        'duino_analog_read', 'duino_analog_read_mv', 'duino_analog_resolution',
        'duino_pwm_config', 'duino_analog_write', 'duino_tone', 'duino_no_tone',
        'duino_touch_read', 'duino_shift_out', 'duino_attach_interrupt',
        'duino_detach_interrupt', 'duino_delay', 'duino_delay_us', 'duino_millis',
        'duino_micros', 'duino_serial_begin', 'duino_serial_wait_host',
        'duino_serial_available', 'duino_serial_read', 'duino_serial_print_str',
        'duino_serial_println_str', 'duino_serial_print_int', 'duino_serial_println_int',
        'duino_serial_print_float', 'duino_serial_println_float', 'duino_rgb_write',
        'duino_pulse_in', 'duino_i2c_begin', 'duino_i2c_ping', 'duino_i2c_write_reg',
        'duino_i2c_read_reg', 'duino_i2c_read_bytes', 'duino_spi_begin',
        'duino_spi_begin_tx', 'duino_spi_end_tx', 'duino_spi_transfer',
        'duino_wifi_connect', 'duino_wifi_connected', 'duino_wifi_rssi',
        'duino_wifi_show_info', 'duino_espnow_init', 'duino_espnow_send',
        'duino_espnow_available', 'duino_espnow_recv',
        'duino_nvs_put_int', 'duino_nvs_get_int', 'duino_nvs_put_float',
        'duino_nvs_get_float', 'duino_nvs_write_bytes', 'duino_nvs_read_bytes',
        'duino_wdt_enable', 'duino_wdt_feed', 'duino_wdt_disable',
        'duino_deep_sleep_ms', 'duino_free_heap',
        'duino_yield', 'memcpy', 'memmove', 'memset',
        'sqrtf', 'sqrt', 'atan2f', 'atan2', 'sinf', 'sin', 'cosf', 'cos',
        'tanf', 'tan', 'asinf', 'asin', 'acosf', 'acos', 'fabsf', 'fabs',
        'floorf', 'floor', 'ceilf', 'ceil', 'roundf', 'round', 'truncf', 'trunc',
        'fmodf', 'fmod', 'powf', 'pow'
    }

    for raw in lines:
        line = strip_metadata(raw)
        if not line.startswith('declare '):
            continue
        m_decl = re.search(rf'declare\s+(?:[^\s@]+\s+)*({TYPE_PAT})\s+(@[^\s(]+)\((.*)\)(?:\s+#\d+|\s+[a-z_]+)*\s*$', line)
        if not m_decl:
            continue
        raw_sym = m_decl.group(2)
        if raw_sym.startswith('@llvm.'):
            continue
        fname = c_ident(raw_sym)
        if fname in emitted_externs:
            continue
        emitted_externs.add(fname)
        ret_ty = c_type(m_decl.group(1))
        raw_args = m_decl.group(3).strip()
        c_args = []
        is_vararg = False
        if raw_args:
            for arg in split_top_level_comma(raw_args):
                a_str = arg.strip()
                if a_str == '...':
                    is_vararg = True
                    continue
                toks = strip_arg_attrs(a_str.split())
                if not toks:
                    continue
                if len(toks) >= 2 and toks[-1].startswith('%'):
                    c_args.append(c_type(' '.join(toks[:-1])))
                else:
                    c_args.append(c_type(' '.join(toks)))
        if is_vararg and c_args:
            c_args.append('...')
        arg_str = ', '.join(c_args) if c_args else 'void'
        out.append(f'extern {ret_ty} {fname}({arg_str});')

    out.append('')

    # 3. Globals & string constants (emit string constants first so struct initializers referencing them compile cleanly)
    str_globals = []
    other_globals = []
    for raw in lines:
        line = strip_metadata(raw)
        if not line.startswith('@') or line.startswith('@llvm.'):
            continue
        m_str = re.match(r'^(@[^\s=]+)\s*=.*(?:global|constant)\s+\[\d+\s+x\s+i8\]\s+c"(.*)"', line)
        if m_str:
            gname = c_ident(m_str.group(1))
            global_ptr_syms.add(gname)
            cstr = parse_c_string(m_str.group(2))
            str_globals.append(f'static const char {gname}[] = "{cstr}";')
            continue

        m_agg_zero = re.match(r'^(@[^\s=]+)\s*=.*(?:global|constant)\s+(%[^\s]+|\[\d+\s+x\s+[^\]]+\])\s+zeroinitializer', line)
        if m_agg_zero:
            gname = c_ident(m_agg_zero.group(1))
            global_ptr_syms.add(gname)
            st_type = c_type(m_agg_zero.group(2))
            other_globals.append(f'static {st_type} {gname} = {{ 0 }};')
            continue

        m_arr_lit = re.match(r'^(@[^\s=]+)\s*=.*(?:global|constant)\s+(\[\d+\s+x\s+[^\]]+\])\s+\[(.*)\]', line)
        if m_arr_lit:
            gname = c_ident(m_arr_lit.group(1))
            global_ptr_syms.add(gname)
            arr_type = c_type(m_arr_lit.group(2))
            vals = []
            for part in split_top_level_comma(m_arr_lit.group(3)):
                ety, eval_s = split_type_and_val(part)
                if ety:
                    vals.append(format_const_init(eval_s, ety))
            other_globals.append(f'static {arr_type} {gname} = {{ {{ {", ".join(vals)} }} }};')
            continue

        m_struct = re.match(r'^(@[^\s=]+)\s*=.*(?:global|constant)\s+(%[^\s]+)\s+\{\s*(.*)\s*\}', line)
        if m_struct:
            gname = c_ident(m_struct.group(1))
            global_ptr_syms.add(gname)
            st_type = c_ident(m_struct.group(2))
            vals = []
            for part in split_top_level_comma(m_struct.group(3)):
                ety, eval_s = split_type_and_val(part)
                if ety:
                    vals.append(format_const_init(eval_s, ety))
            other_globals.append(f'static {st_type} {gname} = {{ {", ".join(vals)} }};')
            continue

        m_scalar = re.match(r'^(@[^\s=]+)\s*=.*(?:global|constant)\s+(i\d+|float|double|ptr)\s+([^\s,]+)', line)
        if m_scalar:
            gname = c_ident(m_scalar.group(1))
            global_ptr_syms.add(gname)
            ty = c_type(m_scalar.group(2))
            val = format_val(m_scalar.group(3), m_scalar.group(2))
            other_globals.append(f'static {ty} {gname} = {val};')
            continue

        raise ValueError(f'Unhandled LLVM global declaration: {line}')

    out.extend(str_globals)
    out.extend(other_globals)

    out.append('')

    # 4. Functions
    in_func = False
    func_lines = []
    func_header = ''

    def emit_function(header: str, body_lines: list):
        m = re.search(rf'define\s+(?:[^\s@]+\s+)*({TYPE_PAT})\s+(@[^\s(]+)\((.*)\)\s*(?:unnamed_addr|local_unnamed_addr|#\d+|[a-z_]+|\s)*\{{\s*$', header)
        if not m:
            raise ValueError(f'Unhandled LLVM function header: {header}')
        ret_ty = c_type(m.group(1))
        fname = c_ident(m.group(2))
        raw_args = m.group(3).strip()

        c_args = []
        if raw_args:
            for arg in split_top_level_comma(raw_args):
                toks = strip_arg_attrs(arg.strip().split())
                if len(toks) >= 2:
                    c_args.append(f'{c_type(toks[0])} {c_ident(toks[-1])}')
        arg_str = ', '.join(c_args) if c_args else 'void'
        out.append(f'{ret_ty} {fname}({arg_str}) {{')

        c_body = []

        for bline in body_lines:
            s = strip_metadata(bline)
            if not s or 'reg2mem alloca point' in s:
                continue

            # LLVM memory & trap intrinsics (use split_top_level_comma so inline getelementptr(...) args work)
            m_mem_call = re.match(r'^(?:tail\s+|musttail\s+)?call\s+void\s+@llvm\.(memcpy|memmove|memset)\.[a-z0-9.]+\((.+)\)$', s)
            if m_mem_call:
                fn = m_mem_call.group(1)
                margs = split_top_level_comma(m_mem_call.group(2))
                if fn in ('memcpy', 'memmove') and len(margs) >= 3:
                    dst_toks = strip_arg_attrs(margs[0].strip().split())
                    src_toks = strip_arg_attrs(margs[1].strip().split())
                    sz_toks  = strip_arg_attrs(margs[2].strip().split())
                    dst_p = format_val(' '.join(dst_toks[1:]), 'ptr')
                    src_p = format_val(' '.join(src_toks[1:]), 'ptr')
                    sz    = format_val(sz_toks[-1], 'i32')
                    c_body.append(f'    {fn}({dst_p}, {src_p}, (size_t)({sz}));')
                    continue
                elif fn == 'memset' and len(margs) >= 3:
                    dst_toks = strip_arg_attrs(margs[0].strip().split())
                    val_toks = strip_arg_attrs(margs[1].strip().split())
                    sz_toks  = strip_arg_attrs(margs[2].strip().split())
                    dst_p = format_val(' '.join(dst_toks[1:]), 'ptr')
                    val_b = format_val(val_toks[-1], 'i8')
                    sz    = format_val(sz_toks[-1], 'i32')
                    c_body.append(f'    memset({dst_p}, (int)({val_b}), (size_t)({sz}));')
                    continue

            # LLVM math intrinsics emitted by -Oz (e.g. clamp() -> @llvm.smin/@llvm.smax)
            m_math_bin = re.match(
                r'^(%[^\s=]+)\s*=\s*(?:tail\s+)?call\s+(?:[a-z]+\s+)*(i\d+|float|double)\s+@llvm\.(smin|smax|umin|umax|minnum|maxnum|minimum|maximum)\.[a-z0-9.]+\((.+)\)$',
                s
            )
            if m_math_bin:
                dst = c_ident(m_math_bin.group(1))
                raw_ty, op = m_math_bin.group(2), m_math_bin.group(3)
                ty = c_type(raw_ty)
                sty = signed_c_type(raw_ty)
                margs = split_top_level_comma(m_math_bin.group(4))
                if len(margs) >= 2:
                    a_toks = strip_arg_attrs(margs[0].strip().split())
                    b_toks = strip_arg_attrs(margs[1].strip().split())
                    lhs = format_val(a_toks[-1], raw_ty)
                    rhs = format_val(b_toks[-1], raw_ty)
                    if op == 'smin':
                        c_body.append(f'    {ty} {dst} = ({ty})((({sty}){lhs}) < (({sty}){rhs}) ? (({sty}){lhs}) : (({sty}){rhs}));')
                    elif op == 'smax':
                        c_body.append(f'    {ty} {dst} = ({ty})((({sty}){lhs}) > (({sty}){rhs}) ? (({sty}){lhs}) : (({sty}){rhs}));')
                    elif op == 'umin':
                        c_body.append(f'    {ty} {dst} = ({ty})((({ty}){lhs}) < (({ty}){rhs}) ? (({ty}){lhs}) : (({ty}){rhs}));')
                    elif op == 'umax':
                        c_body.append(f'    {ty} {dst} = ({ty})((({ty}){lhs}) > (({ty}){rhs}) ? (({ty}){lhs}) : (({ty}){rhs}));')
                    elif op in ('minnum', 'minimum'):
                        c_body.append(f'    {ty} {dst} = ({ty})fmin({lhs}, {rhs});')
                    else:
                        c_body.append(f'    {ty} {dst} = ({ty})fmax({lhs}, {rhs});')
                    continue

            m_math_un = re.match(
                r'^(%[^\s=]+)\s*=\s*(?:tail\s+)?call\s+(?:[a-z]+\s+)*(i\d+|float|double)\s+@llvm\.(abs|fabs|sqrt|sin|cos|floor|ceil|round|trunc)\.[a-z0-9.]+\((.+)\)$',
                s
            )
            if m_math_un:
                dst = c_ident(m_math_un.group(1))
                raw_ty, op = m_math_un.group(2), m_math_un.group(3)
                ty = c_type(raw_ty)
                sty = signed_c_type(raw_ty)
                margs = split_top_level_comma(m_math_un.group(4))
                if len(margs) >= 1:
                    a_toks = strip_arg_attrs(margs[0].strip().split())
                    val = format_val(a_toks[-1], raw_ty)
                    if op == 'abs':
                        c_body.append(f'    {ty} {dst} = ({ty})((({sty}){val}) < 0 ? -(({sty}){val}) : (({sty}){val}));')
                    else:
                        fn_suffix = 'f' if raw_ty == 'float' else ''
                        c_body.append(f'    {ty} {dst} = ({ty}){op}{fn_suffix}({val});')
                    continue

            m_fma = re.match(
                r'^(%[^\s=]+)\s*=\s*(?:tail\s+)?call\s+(?:[a-z]+\s+)*(float|double)\s+@llvm\.(?:fma|fmuladd)\.[a-z0-9.]+\((.+)\)$',
                s
            )
            if m_fma:
                dst = c_ident(m_fma.group(1))
                raw_ty = m_fma.group(2)
                ty = c_type(raw_ty)
                margs = split_top_level_comma(m_fma.group(3))
                if len(margs) >= 3:
                    a = format_val(strip_arg_attrs(margs[0].strip().split())[-1], raw_ty)
                    b = format_val(strip_arg_attrs(margs[1].strip().split())[-1], raw_ty)
                    c = format_val(strip_arg_attrs(margs[2].strip().split())[-1], raw_ty)
                    c_body.append(f'    {ty} {dst} = ({ty})(({a}) * ({b}) + ({c}));')
                    continue

            if re.match(r'^(?:tail\s+)?call\s+void\s+@llvm\.(?:trap|ubsantrap)\b', s):
                c_body.append('    __builtin_trap();')
                continue

            if re.match(r'^(?:tail\s+)?call\s+void\s+@llvm\.(?:dbg|lifetime|invariant|experimental|assume|var\.annotation|annotation)', s):
                continue

            if '@llvm.' in s:
                raise ValueError(f'Unhandled LLVM intrinsic in @{fname}: {s}')

            # Label
            m_lbl = re.match(r'^([a-zA-Z0-9_.$]+):', s)
            if m_lbl:
                lbl = c_ident(m_lbl.group(1))
                c_body.append(f'{lbl}: ;')
                continue

            # alloca
            m_alloca = re.match(r'^(%[^\s=]+)\s*=\s*alloca\s+([^,]+)', s)
            if m_alloca:
                vname = c_ident(m_alloca.group(1))
                raw_ty = m_alloca.group(2).strip()
                ty = c_type(raw_ty)
                init_expr = '{0}' if is_aggregate_type(raw_ty) else '0'
                c_body.append(f'    {ty} {vname}_val = {init_expr};')
                c_body.append(f'    void* {vname} = (void*)&{vname}_val;')
                continue

            # store
            m_store = re.match(rf'^store\s+(?:volatile\s+)?({TYPE_PAT})\s+([^,]+),\s*ptr\s+(.+?)(?:,\s*align\s+\d+)?$', s)
            if m_store:
                ty = c_type(m_store.group(1))
                val = format_val(m_store.group(2), m_store.group(1))
                raw_ptr = m_store.group(3).strip()
                if raw_ptr.startswith('getelementptr'):
                    ptr_expr = format_val(raw_ptr, 'ptr')
                    c_body.append(f'    *(({ty}*){ptr_expr}) = {val};')
                else:
                    ptr = c_ident(raw_ptr)
                    if ptr in global_ptr_syms:
                        c_body.append(f'    *(({ty}*)&{ptr}) = {val};')
                    else:
                        c_body.append(f'    *(({ty}*){ptr}) = {val};')
                continue

            # load
            m_load = re.match(rf'^(%[^\s=]+)\s*=\s*load\s+(?:volatile\s+)?({TYPE_PAT}),\s*ptr\s+(.+?)(?:,\s*align\s+\d+)?$', s)
            if m_load:
                dst = c_ident(m_load.group(1))
                ty = c_type(m_load.group(2))
                raw_ptr = m_load.group(3).strip()
                if raw_ptr.startswith('getelementptr'):
                    ptr_expr = format_val(raw_ptr, 'ptr')
                    c_body.append(f'    {ty} {dst} = *(({ty}*){ptr_expr});')
                else:
                    ptr = c_ident(raw_ptr)
                    if ptr in global_ptr_syms:
                        c_body.append(f'    {ty} {dst} = *(({ty}*)&{ptr});')
                    else:
                        c_body.append(f'    {ty} {dst} = *(({ty}*){ptr});')
                continue

            # freeze
            m_freeze = re.match(rf'^(%[^\s=]+)\s*=\s*freeze\s+({TYPE_PAT})\s+(.+)$', s)
            if m_freeze:
                dst = c_ident(m_freeze.group(1))
                raw_ty = m_freeze.group(2)
                ty = c_type(raw_ty)
                val = format_val(m_freeze.group(3), raw_ty)
                c_body.append(f'    {ty} {dst} = {val};')
                continue

            # binary ops
            m_bin = re.match(r'^(%[^\s=]+)\s*=\s*(add|sub|mul|udiv|sdiv|urem|srem|and|or|xor|shl|lshr|ashr)\s+(?:nuw\s+|nsw\s+|exact\s+|disjoint\s+)*(i\d+)\s+([^,]+),\s*(.+)$', s)
            if m_bin:
                dst = c_ident(m_bin.group(1))
                op, raw_ty = m_bin.group(2), m_bin.group(3)
                ty = c_type(raw_ty)
                sty = signed_c_type(raw_ty)
                lhs = format_val(m_bin.group(4), raw_ty)
                rhs = format_val(m_bin.group(5), raw_ty)
                op_map = {
                    'add': f'({ty})({lhs} + {rhs})',
                    'sub': f'({ty})({lhs} - {rhs})',
                    'mul': f'({ty})({lhs} * {rhs})',
                    'udiv': f'({ty})({lhs} / {rhs})',
                    'sdiv': f'({ty})((({sty}){lhs}) / (({sty}){rhs}))',
                    'urem': f'({ty})({lhs} % {rhs})',
                    'srem': f'({ty})((({sty}){lhs}) % (({sty}){rhs}))',
                    'and': f'({ty})({lhs} & {rhs})',
                    'or': f'({ty})({lhs} | {rhs})',
                    'xor': f'({ty})({lhs} ^ {rhs})',
                    'shl': f'({ty})({lhs} << {rhs})',
                    'lshr': f'({ty})({lhs} >> {rhs})',
                    'ashr': f'({ty})((({sty}){lhs}) >> {rhs})',
                }
                c_body.append(f'    {ty} {dst} = {op_map[op]};')
                continue

            # floating-point binary ops & fneg
            m_fbin = re.match(r'^(%[^\s=]+)\s*=\s*(fadd|fsub|fmul|fdiv|frem)\s+(?:[a-z]+\s+)*(float|double)\s+([^,]+),\s*(.+)$', s)
            if m_fbin:
                dst = c_ident(m_fbin.group(1))
                op, raw_ty = m_fbin.group(2), m_fbin.group(3)
                ty = c_type(raw_ty)
                lhs = format_val(m_fbin.group(4), raw_ty)
                rhs = format_val(m_fbin.group(5), raw_ty)
                fop_map = {
                    'fadd': f'({ty})({lhs} + {rhs})',
                    'fsub': f'({ty})({lhs} - {rhs})',
                    'fmul': f'({ty})({lhs} * {rhs})',
                    'fdiv': f'({ty})({lhs} / {rhs})',
                    'frem': f'({ty})fmod({lhs}, {rhs})',
                }
                c_body.append(f'    {ty} {dst} = {fop_map[op]};')
                continue

            m_fneg = re.match(r'^(%[^\s=]+)\s*=\s*fneg\s+(?:[a-z]+\s+)*(float|double)\s+(.+)$', s)
            if m_fneg:
                dst = c_ident(m_fneg.group(1))
                raw_ty = m_fneg.group(2)
                ty = c_type(raw_ty)
                val = format_val(m_fneg.group(3), raw_ty)
                c_body.append(f'    {ty} {dst} = -({val});')
                continue

            # fcmp
            m_fcmp = re.match(r'^(%[^\s=]+)\s*=\s*fcmp\s+(?:[a-z]+\s+)*(oeq|ueq|one|une|ogt|ugt|oge|uge|olt|ult|ole|ule|ord|uno|true|false)\s+(float|double)\s+([^,]+),\s*(.+)$', s)
            if m_fcmp:
                dst = c_ident(m_fcmp.group(1))
                cond, raw_ty = m_fcmp.group(2), m_fcmp.group(3)
                lhs = format_val(m_fcmp.group(4), raw_ty)
                rhs = format_val(m_fcmp.group(5), raw_ty)
                fcmp_map = {
                    'oeq': f'({lhs} == {rhs})', 'ueq': f'({lhs} == {rhs})',
                    'one': f'({lhs} != {rhs})', 'une': f'({lhs} != {rhs})',
                    'ogt': f'({lhs} > {rhs})',  'ugt': f'({lhs} > {rhs})',
                    'oge': f'({lhs} >= {rhs})', 'uge': f'({lhs} >= {rhs})',
                    'olt': f'({lhs} < {rhs})',  'ult': f'({lhs} < {rhs})',
                    'ole': f'({lhs} <= {rhs})', 'ule': f'({lhs} <= {rhs})',
                    'ord': f'(!isnan({lhs}) && !isnan({rhs}))',
                    'uno': f'(isnan({lhs}) || isnan({rhs}))',
                    'true': '1', 'false': '0',
                }
                c_body.append(f'    uint8_t {dst} = {fcmp_map[cond]} ? 1 : 0;')
                continue

            # icmp
            m_icmp = re.match(r'^(%[^\s=]+)\s*=\s*icmp\s+(?:samesign\s+)?(eq|ne|ugt|uge|ult|ule|sgt|sge|slt|sle)\s+(i\d+|ptr)\s+([^,]+),\s*(.+)$', s)
            if m_icmp:
                dst = c_ident(m_icmp.group(1))
                cond, raw_ty = m_icmp.group(2), m_icmp.group(3)
                ty = c_type(raw_ty)
                sty = signed_c_type(raw_ty)
                lhs = format_val(m_icmp.group(4), raw_ty)
                rhs = format_val(m_icmp.group(5), raw_ty)
                cmp_map = {
                    'eq': f'({lhs} == {rhs})',
                    'ne': f'({lhs} != {rhs})',
                    'ugt': f'(({ty}){lhs} > ({ty}){rhs})',
                    'uge': f'(({ty}){lhs} >= ({ty}){rhs})',
                    'ult': f'(({ty}){lhs} < ({ty}){rhs})',
                    'ule': f'(({ty}){lhs} <= ({ty}){rhs})',
                    'sgt': f'(({sty}){lhs} > ({sty}){rhs})',
                    'sge': f'(({sty}){lhs} >= ({sty}){rhs})',
                    'slt': f'(({sty}){lhs} < ({sty}){rhs})',
                    'sle': f'(({sty}){lhs} <= ({sty}){rhs})',
                }
                c_body.append(f'    uint8_t {dst} = {cmp_map[cond]} ? 1 : 0;')
                continue

            # casts: trunc, zext, sext, bitcast, ptrtoint, inttoptr, sitofp, uitofp, fptosi, fptoui, fpext, fptrunc
            m_cast = re.match(r'^(%[^\s=]+)\s*=\s*(trunc|zext|sext|bitcast|ptrtoint|inttoptr|sitofp|uitofp|fptosi|fptoui|fpext|fptrunc)(?:\s+nuw|\s+nsw|\s+nneg)*\s+(i\d+|float|double|ptr)\s+([^\s]+)\s+to\s+(i\d+|float|double|ptr)', s)
            if m_cast:
                dst = c_ident(m_cast.group(1))
                kind, src_ty, src_val, dst_raw_ty = m_cast.group(2), m_cast.group(3), m_cast.group(4), m_cast.group(5)
                dst_ty = c_type(dst_raw_ty)
                val = format_val(src_val, src_ty)
                if kind in ('sext', 'sitofp'):
                    s_src = signed_c_type(src_ty)
                    s_dst = signed_c_type(dst_raw_ty) if kind == 'sext' else dst_ty
                    c_body.append(f'    {dst_ty} {dst} = ({dst_ty})({s_dst})({s_src}){val};')
                elif kind == 'fptosi':
                    s_dst = signed_c_type(dst_raw_ty)
                    c_body.append(f'    {dst_ty} {dst} = ({dst_ty})({s_dst})({val});')
                elif dst_raw_ty == 'i1':
                    c_body.append(f'    uint8_t {dst} = ({val}) & 1;')
                else:
                    c_body.append(f'    {dst_ty} {dst} = ({dst_ty})({val});')
                continue

            # getelementptr (walks arbitrary struct/array nesting depth)
            m_gep = re.match(r'^(%[^\s=]+)\s*=\s*getelementptr(?:\s+inbounds|\s+nuw|\s+nusw)*\s+([^,]+),\s*ptr\s+([^\s,]+),\s*(.+)$', s)
            if m_gep:
                dst = c_ident(m_gep.group(1))
                base_ty_raw = m_gep.group(2).strip()
                base_ptr = format_val(m_gep.group(3), 'ptr')
                idxs_raw = [x.strip() for x in m_gep.group(4).split(',') if x.strip()]
                if len(idxs_raw) == 1:
                    elem_ty = c_type(base_ty_raw)
                    idx0 = format_val(idxs_raw[0].split()[-1], 'i32')
                    c_body.append(f'    void* {dst} = (void*)((({elem_ty}*){base_ptr}) + ({idx0}));')
                else:
                    idx0 = format_val(idxs_raw[0].split()[-1], 'i32')
                    expr = f'((({c_type(base_ty_raw)}*){base_ptr})[{idx0}])'
                    cur_ty = base_ty_raw
                    for raw_idx in idxs_raw[1:]:
                        idx_tok = raw_idx.split()[-1]
                        if cur_ty in structs:
                            fidx = int(idx_tok)
                            expr = f'{expr}.f{fidx}'
                            cur_ty = structs[cur_ty][fidx] if fidx < len(structs[cur_ty]) else 'i32'
                        else:
                            m_arr_ty = re.match(r'^\[(\d+)\s+x\s+(.+)\]$', cur_ty)
                            if m_arr_ty:
                                idx_val = format_val(idx_tok, 'i32')
                                expr = f'{expr}.elem[{idx_val}]'
                                cur_ty = m_arr_ty.group(2).strip()
                            else:
                                idx_val = format_val(idx_tok, 'i32')
                                expr = f'(*((({c_type(cur_ty)}*)&({expr})) + ({idx_val})))'
                    c_body.append(f'    void* {dst} = (void*)(&({expr}));')
                continue

            # extractvalue
            m_ext = re.match(r'^(%[^\s=]+)\s*=\s*extractvalue\s+(%[^\s]+|\[\d+\s+x\s+[^\]]+\])\s+([^,]+),\s*(\d+)$', s)
            if m_ext:
                dst = c_ident(m_ext.group(1))
                raw_st = m_ext.group(2).strip()
                agg = format_val(m_ext.group(3), raw_st)
                fidx = int(m_ext.group(4))
                m_arr_ty = re.match(r'^\[(\d+)\s+x\s+([^\]]+)\]$', raw_st)
                if m_arr_ty:
                    fty = c_type(m_arr_ty.group(2))
                    c_body.append(f'    {fty} {dst} = ({agg}).elem[{fidx}];')
                else:
                    fty = c_type(structs[raw_st][fidx]) if (raw_st in structs and fidx < len(structs[raw_st])) else 'uint32_t'
                    c_body.append(f'    {fty} {dst} = ({agg}).f{fidx};')
                continue

            # insertvalue
            m_ins = re.match(r'^(%[^\s=]+)\s*=\s*insertvalue\s+(%[^\s]+|\[\d+\s+x\s+[^\]]+\])\s+([^,]+),\s*([^\s]+)\s+([^,]+),\s*(\d+)$', s)
            if m_ins:
                dst = c_ident(m_ins.group(1))
                raw_st = m_ins.group(2).strip()
                st_ty = c_type(raw_st)
                agg = format_val(m_ins.group(3), raw_st)
                val_ty = m_ins.group(4)
                val = format_val(m_ins.group(5), val_ty)
                fidx = int(m_ins.group(6))
                if m_ins.group(3).strip() in ('undef', 'poison', 'zeroinitializer'):
                    c_body.append(f'    {st_ty} {dst} = {{0}};')
                else:
                    c_body.append(f'    {st_ty} {dst} = {agg};')
                if raw_st.startswith('['):
                    c_body.append(f'    {dst}.elem[{fidx}] = {val};')
                else:
                    c_body.append(f'    {dst}.f{fidx} = {val};')
                continue

            # select
            m_sel = re.match(r'^(%[^\s=]+)\s*=\s*select\s+(?:[a-z]+\s+)*i1\s+([^,]+),\s*(i\d+|float|double|ptr)\s+([^,]+),\s*(i\d+|float|double|ptr)\s+(.+)$', s)
            if m_sel:
                dst = c_ident(m_sel.group(1))
                cond = format_val(m_sel.group(2), 'i1')
                ty = c_type(m_sel.group(3))
                tv = format_val(m_sel.group(4), m_sel.group(3))
                fv = format_val(m_sel.group(6), m_sel.group(5))
                c_body.append(f'    {ty} {dst} = ({cond}) ? ({tv}) : ({fv});')
                continue

            # call (with or without return value; allow nested parens in args like `sret(%Type)`)
            m_call = re.match(rf'^(?:(%[^\s=]+)\s*=\s*)?(?:tail\s+|musttail\s+|notail\s+)?call\s+(?:[^\s@%(]+\s+)*({TYPE_PAT})\s+(@[^\s(]+)\((.*)\)(?:\s+#\d+|\s+[a-z_]+)*\s*$', s)
            if m_call:
                dst_raw, ret_raw, callee_raw, args_raw = m_call.group(1), m_call.group(2), m_call.group(3), m_call.group(4).strip()
                callee = c_ident(callee_raw)
                call_args = []
                if args_raw:
                    for a in split_top_level_comma(args_raw):
                        atoks = strip_arg_attrs(a.strip().split())
                        if len(atoks) >= 2:
                            aty = atoks[0]
                            aval = " ".join(atoks[1:]) if atoks[1].startswith('getelementptr') else atoks[-1]
                            call_args.append(format_val(aval, aty))
                call_expr = f'{callee}({", ".join(call_args)})'
                if dst_raw and ret_raw != 'void':
                    dst = c_ident(dst_raw)
                    ty = c_type(ret_raw)
                    if is_aggregate_type(ret_raw):
                        c_body.append(f'    {ty} {dst} = {call_expr};')
                    else:
                        c_body.append(f'    {ty} {dst} = ({ty}){call_expr};')
                else:
                    c_body.append(f'    {call_expr};')
                continue

            # unconditional branch
            m_br_uncond = re.match(r'^br\s+label\s+(%[^\s]+)$', s)
            if m_br_uncond:
                lbl = c_ident(m_br_uncond.group(1))
                c_body.append(f'    goto {lbl};')
                continue

            # conditional branch
            m_br_cond = re.match(r'^br\s+i1\s+([^,]+),\s*label\s+(%[^\s,]+),\s*label\s+(%[^\s]+)$', s)
            if m_br_cond:
                cond = format_val(m_br_cond.group(1), 'i1')
                tlbl = c_ident(m_br_cond.group(2))
                flbl = c_ident(m_br_cond.group(3))
                c_body.append(f'    if ({cond}) goto {tlbl}; else goto {flbl};')
                continue

            # return & unreachable
            if s == 'ret void':
                c_body.append('    return;')
                continue
            if s == 'unreachable':
                c_body.append('    __builtin_unreachable();')
                continue
            m_ret = re.match(rf'^ret\s+({TYPE_PAT})\s+(.+)$', s)
            if m_ret:
                c_body.append(f'    return {format_val(m_ret.group(2), m_ret.group(1))};')
                continue

            raise ValueError(f'Unhandled LLVM IR instruction in @{fname}: {s}')

        out.extend(c_body)
        out.append('}')
        out.append('')

    for raw in lines:
        s = raw.strip()
        if s.startswith('define ') and s.endswith('{'):
            in_func = True
            func_header = s
            func_lines = []
        elif in_func:
            if s == '}':
                emit_function(func_header, func_lines)
                in_func = False
            else:
                func_lines.append(raw)

    return '\n'.join(out)

if __name__ == '__main__':
    ll_in = sys.stdin.read() if len(sys.argv) < 2 else open(sys.argv[1]).read()
    try:
        c_out = convert_ll_to_c(ll_in)
    except ValueError as exc:
        print(f'duino_ll2c error: {exc}', file=sys.stderr)
        sys.exit(1)
    if len(sys.argv) >= 3:
        open(sys.argv[2], 'w').write(c_out)
    else:
        print(c_out)
