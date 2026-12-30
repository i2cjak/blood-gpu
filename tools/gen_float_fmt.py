#!/usr/bin/env python3
"""Reproducible generator for src/x86_float_fmt.cuh.

Produces a self-contained position-independent x86-64 integer-only routine
(blood_fmt_float) + 125-bit POW5 tables, published entirely by the GPU in
layout<<<1,256>>>.

Attribution:
- Shortest decimal significand/exponent algorithm: Ulf Adams, "Ryu: Fast
  Float-to-String Conversion" (PLDI 2018), unified 125-bit d2d/f2d.
- Decimal/scientific layout rules: upstream Blood ref/blood/std/text/f64.blood
  (dbx_layout_style with .PointZero, plain_max=16, zeros_max=3).

Regenerate from repo root:
  python3 tools/gen_float_fmt.py
Offline maintenance only. Blood compilation uses the checked-in header
and never invokes this script or a host assembler or linker.
Requires: gcc (x86-64), ld, objcopy.
"""
import os
import subprocess as sp
import tempfile
from pathlib import Path

DOUBLE_POW5_INV_BITCOUNT = 125
DOUBLE_POW5_BITCOUNT = 125

def gen_tables():
    inv = []
    for q in range(342):
        p5 = 5 ** q
        b = p5.bit_length()
        val = ((1 << (b - 1 + DOUBLE_POW5_INV_BITCOUNT)) // p5) + 1
        inv.append((val & ((1 << 64) - 1), val >> 64))
    fwd = []
    for i in range(326):
        p5 = 5 ** i
        b = p5.bit_length()
        sh = b - DOUBLE_POW5_BITCOUNT
        val = (p5 >> sh) if sh >= 0 else (p5 << (-sh))
        fwd.append((val & ((1 << 64) - 1), val >> 64))
    return inv, fwd

inv, fwd = gen_tables()

def fmt_table(name, rows):
    lines = [f"static const uint64_t {name}[{len(rows)}][2] = {{"]
    for lo, hi in rows:
        lines.append(f"  {{0x{lo:016x}ULL, 0x{hi:016x}ULL}},")
    lines.append("};")
    return "\n".join(lines)

C_SRC = r"""
#include <stdint.h>

typedef unsigned __int128 u128;

""" + fmt_table("POW5_INV", inv) + "\n" + fmt_table("POW5_FWD", fwd) + r"""

static inline uint32_t pow5bits(int32_t e) {
    return e > 0 ? (uint32_t)((((uint32_t)e * 1217359u) >> 19) + 1u) : 1u;
}
static inline uint32_t log10Pow2(int32_t e) {
    return ((uint32_t)e * 78913u) >> 18;
}
static inline uint32_t log10Pow5(int32_t e) {
    return ((uint32_t)e * 732923u) >> 20;
}
static inline uint64_t mulShift(uint64_t m, const uint64_t mul[2], int32_t j) {
    u128 b0 = (u128)m * mul[0];
    u128 b2 = (u128)m * mul[1];
    u128 sum = (b0 >> 64) + b2;
    return (uint64_t)(sum >> (j - 64));
}
static inline int multipleOfPowerOf5(uint64_t v, uint32_t p) {
    uint32_t c = 0;
    while (v % 5 == 0) { v /= 5; c++; }
    return c >= p;
}
static inline int multipleOfPowerOf2(uint64_t v, uint32_t p) {
    return p == 0 ? 1 : ((v & ((1ULL << p) - 1ULL)) == 0);
}

static inline uint8_t* write_str(uint8_t* out, const char* s, uint64_t len) {
    *(uint64_t*)out = len;
    for (uint64_t i = 0; i < len; i++) out[8 + i] = (uint8_t)s[i];
    return out;
}

__attribute__((section(".text.entry"), used))
uint8_t* blood_fmt_float(uint64_t bits, uint64_t is_f32, uint8_t* out) {
    int sign;
    uint32_t ieeeExp;
    uint64_t ieeeMant;
    int32_t e2;
    uint64_t m2;

    if (is_f32) {
        sign = (int)((bits >> 31) & 1u);
        ieeeExp = (uint32_t)((bits >> 23) & 0xffu);
        ieeeMant = bits & 0x7fffffULL;
        if (ieeeExp == 0xffu) {
            if (ieeeMant != 0) return write_str(out, "NaN", 3);
            return sign ? write_str(out, "-inf", 4) : write_str(out, "inf", 3);
        }
        if (ieeeExp == 0 && ieeeMant == 0) {
            return sign ? write_str(out, "-0.0", 4) : write_str(out, "0.0", 3);
        }
        if (ieeeExp == 0) { e2 = 1 - 127 - 23 - 2; m2 = ieeeMant; }
        else { e2 = (int32_t)ieeeExp - 127 - 23 - 2; m2 = (1ULL << 23) | ieeeMant; }
    } else {
        sign = (int)((bits >> 63) & 1u);
        ieeeExp = (uint32_t)((bits >> 52) & 0x7ffu);
        ieeeMant = bits & 0x000fffffffffffffULL;
        if (ieeeExp == 0x7ffu) {
            if (ieeeMant != 0) return write_str(out, "NaN", 3);
            return sign ? write_str(out, "-inf", 4) : write_str(out, "inf", 3);
        }
        if (ieeeExp == 0 && ieeeMant == 0) {
            return sign ? write_str(out, "-0.0", 4) : write_str(out, "0.0", 3);
        }
        if (ieeeExp == 0) { e2 = 1 - 1023 - 52 - 2; m2 = ieeeMant; }
        else { e2 = (int32_t)ieeeExp - 1023 - 52 - 2; m2 = (1ULL << 52) | ieeeMant; }
    }

    int even = (m2 & 1ULL) == 0;
    int acceptBounds = even;
    uint64_t mv = 4ULL * m2;
    uint32_t mmShift = (ieeeMant != 0 || ieeeExp <= 1) ? 1u : 0u;
    uint64_t mp = mv + 2ULL;
    uint64_t mm = mv - 1ULL - mmShift;

    uint64_t vr, vp, vm;
    int32_t e10;
    int vrIsTrailingZeros = 0;
    int vmIsTrailingZeros = 0;

    if (e2 >= 0) {
        uint32_t q = log10Pow2(e2) - (e2 > 3 ? 1u : 0u);
        e10 = (int32_t)q;
        int32_t k = 125 + (int32_t)pow5bits((int32_t)q) - 1;
        int32_t i = -e2 + (int32_t)q + k;
        vr = mulShift(mv, POW5_INV[q], i);
        vp = mulShift(mp, POW5_INV[q], i);
        vm = mulShift(mm, POW5_INV[q], i);
        if (q <= 21) {
            if (mv % 5 == 0) vrIsTrailingZeros = multipleOfPowerOf5(mv, q);
            else if (acceptBounds) vmIsTrailingZeros = multipleOfPowerOf5(mm, q);
            else vp -= (uint64_t)multipleOfPowerOf5(mp, q);
        }
    } else {
        uint32_t q = log10Pow5(-e2) - (-e2 > 1 ? 1u : 0u);
        e10 = (int32_t)q + e2;
        int32_t i = -e2 - (int32_t)q;
        int32_t k = (int32_t)pow5bits(i) - 125;
        int32_t j = (int32_t)q - k;
        vr = mulShift(mv, POW5_FWD[i], j);
        vp = mulShift(mp, POW5_FWD[i], j);
        vm = mulShift(mm, POW5_FWD[i], j);
        if (q <= 1) {
            vrIsTrailingZeros = 1;
            if (acceptBounds) vmIsTrailingZeros = (mmShift == 1);
            else vp -= 1;
        } else if (q < 63) {
            vrIsTrailingZeros = multipleOfPowerOf2(mv, q);
        }
    }

    int32_t removed = 0;
    uint8_t lastRemovedDigit = 0;
    uint64_t output;
    if (vmIsTrailingZeros || vrIsTrailingZeros) {
        for (;;) {
            uint64_t vpDiv10 = vp / 10;
            uint64_t vmDiv10 = vm / 10;
            if (vpDiv10 <= vmDiv10) break;
            uint64_t vmMod10 = vm % 10;
            uint64_t vrDiv10 = vr / 10;
            uint64_t vrMod10 = vr % 10;
            vmIsTrailingZeros &= (vmMod10 == 0);
            vrIsTrailingZeros &= (lastRemovedDigit == 0);
            lastRemovedDigit = (uint8_t)vrMod10;
            vr = vrDiv10; vp = vpDiv10; vm = vmDiv10;
            removed++;
        }
        if (vmIsTrailingZeros) {
            for (;;) {
                uint64_t vmDiv10 = vm / 10;
                uint64_t vmMod10 = vm % 10;
                if (vmMod10 != 0) break;
                uint64_t vpDiv10 = vp / 10;
                uint64_t vrDiv10 = vr / 10;
                uint64_t vrMod10 = vr % 10;
                vrIsTrailingZeros &= (lastRemovedDigit == 0);
                lastRemovedDigit = (uint8_t)vrMod10;
                vr = vrDiv10; vp = vpDiv10; vm = vmDiv10;
                removed++;
            }
        }
        if (vrIsTrailingZeros && lastRemovedDigit == 5 && (vr % 2 == 0)) {
            lastRemovedDigit = 4;
        }
        output = vr + (((vr == vm && (!acceptBounds || !vmIsTrailingZeros)) || lastRemovedDigit >= 5) ? 1ULL : 0ULL);
    } else {
        int roundUp = 0;
        for (;;) {
            uint64_t vpDiv10 = vp / 10;
            uint64_t vmDiv10 = vm / 10;
            if (vpDiv10 <= vmDiv10) break;
            uint64_t vrDiv10 = vr / 10;
            uint64_t vrMod10 = vr % 10;
            roundUp = (vrMod10 >= 5);
            vr = vrDiv10; vp = vpDiv10; vm = vmDiv10;
            removed++;
        }
        output = vr + ((vr == vm || roundUp) ? 1ULL : 0ULL);
    }

    e10 += removed;
    while (output >= 10 && (output % 10) == 0) {
        output /= 10;
        e10++;
    }

    // Extract digits in reverse, then reverse into d[0..klen-1]
    uint8_t rev[24], d[24];
    uint32_t klen = 0;
    uint64_t tmp = output;
    do {
        rev[klen++] = (uint8_t)('0' + (tmp % 10));
        tmp /= 10;
    } while (tmp != 0);
    for (uint32_t i = 0; i < klen; i++) d[i] = rev[klen - 1 - i];

    // Layout matching upstream Blood dbx_layout_style(.PointZero, plain_max=16, zeros_max=3)
    uint8_t* dst = out + 8;
    uint64_t n = 0;
    if (sign) dst[n++] = '-';

    int32_t point = e10 + (int32_t)klen;
    if (point >= 1 && point <= 16) {
        uint32_t at = (uint32_t)point;
        if (klen <= at) {
            for (uint32_t i = 0; i < klen; i++) dst[n++] = d[i];
            for (uint32_t i = klen; i < at; i++) dst[n++] = '0';
            dst[n++] = '.';
            dst[n++] = '0';
        } else {
            for (uint32_t i = 0; i < at; i++) dst[n++] = d[i];
            dst[n++] = '.';
            for (uint32_t i = at; i < klen; i++) dst[n++] = d[i];
        }
    } else if (point >= -3 && point <= 0) {
        dst[n++] = '0';
        dst[n++] = '.';
        for (int32_t i = 0; i < -point; i++) dst[n++] = '0';
        for (uint32_t i = 0; i < klen; i++) dst[n++] = d[i];
    } else {
        dst[n++] = d[0];
        if (klen > 1) {
            dst[n++] = '.';
            for (uint32_t i = 1; i < klen; i++) dst[n++] = d[i];
        }
        dst[n++] = 'e';
        int32_t exp = point - 1;
        if (exp < 0) { dst[n++] = '-'; exp = -exp; }
        uint32_t ue = (uint32_t)exp;
        if (ue >= 100) {
            dst[n++] = (uint8_t)('0' + (ue / 100));
            ue %= 100;
            dst[n++] = (uint8_t)('0' + (ue / 10));
            dst[n++] = (uint8_t)('0' + (ue % 10));
        } else if (ue >= 10) {
            dst[n++] = (uint8_t)('0' + (ue / 10));
            dst[n++] = (uint8_t)('0' + (ue % 10));
        } else {
            dst[n++] = (uint8_t)('0' + ue);
        }
    }

    *(uint64_t*)out = n;
    return out;
}
"""

LD_SCRIPT = """
SECTIONS {
  . = 0;
  .blob : {
    *(.text.entry)
    *(.text*)
    . = ALIGN(8);
    *(.rodata*)
  }
  /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) }
}
"""

build = Path(__file__).resolve().parents[1] / "build"
build.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=build) as td:
    os.environ["TMPDIR"] = td
    td = Path(td)
    (td / "ffmt.c").write_text(C_SRC)
    (td / "link.ld").write_text(LD_SCRIPT)
    sp.run([
        "gcc", "-O2", "-fPIC", "-ffreestanding", "-nostdlib",
        "-mgeneral-regs-only", "-fno-stack-protector",
        "-fno-asynchronous-unwind-tables", "-fno-ident",
        "-fno-jump-tables", "-fno-builtin",
        "-c", str(td / "ffmt.c"), "-o", str(td / "ffmt.o"),
    ], check=True)
    sp.run([
        "ld", "-nostdlib", "-static", "-T", str(td / "link.ld"),
        str(td / "ffmt.o"), "-o", str(td / "ffmt.elf"),
    ], check=True)
    sp.run([
        "objcopy", "-O", "binary", "-j", ".blob",
        str(td / "ffmt.elf"), str(td / "ffmt.bin"),
    ], check=True)
    blob = (td / "ffmt.bin").read_bytes()
    # Pad to 8-byte alignment
    while len(blob) % 8 != 0:
        blob += b"\x00"
    print(f"Generated PIC x86-64 blob: {len(blob)} bytes (code + 10,688B POW5 tables)")

    out_path = Path(__file__).resolve().parent.parent / "src/x86_float_fmt.cuh"
    lines = [
        "#pragma once",
        "// Shared per-program x86-64 shortest round-trip f32/f64 -> Blood str formatter.",
        "// Matches upstream Blood Show / std.text.push_f{32,64}_shortest byte-for-byte",
        "// (Ryu 125-bit d2d/f2d + Blood dbx_layout_style(.PointZero, plain_max=16, zeros_max=3)).",
        "//",
        "// Calling convention (SysV integer-only, safe at any 8-byte rsp alignment):",
        "//   rdi = raw IEEE-754 bits (u32 zero-extended for f32, u64 for f64)",
        "//   rsi = is_f32 (0 = f64, 1 = f32)",
        "//   rdx = 40-byte output buffer on bump heap ([u64 len, bytes...])",
        "//   returns rax = rdx; preserves rbx, rbp, r12, r13, r14, r15.",
        "//",
        "// Emit once per program in layout<<<1,256>>> via copyFloatFmt(g.out + offset);",
        "// callsite in Writer::render (Show on Num::F32 / Num::F64) is fixed 35 bytes.",
        f"constexpr int FloatFmtBytes = {len(blob)};",
        "__device__ const unsigned char FloatFmtBlob[FloatFmtBytes] = {",
    ]
    for i in range(0, len(blob), 16):
        chunk = blob[i:i+16]
        lines.append(" " + ",".join(f"0x{b:02x}" for b in chunk) + ",")
    lines += [
        "};",
        "",
        "// Cooperative 256-thread copy into ELF RX segment (called from layout<<<1,256>>>).",
        "D __forceinline__ void copyFloatFmt(unsigned char* dst){",
        " for(int k=threadIdx.x;k<FloatFmtBytes;k+=blockDim.x)dst[k]=FloatFmtBlob[k];",
        "}",
        "",
        "// Fixed-length callsite emitter (pass Writer by value -> 0 GPU stack frames/spills).",
        "// Stack: [rsp]=float_bits -> [rsp]=Blood str ptr. targetOff = floatFmtOff - h.start.",
        "template<class W> D int emitFloatShow(W w,bool isF32,int targetOff){",
        " w.byte(0x5f);                           // pop rdi (raw float bits)",
        " if(isF32){w.byte(0xbe);w.word(1);}      // mov esi, 1 (5B)",
        " else{w.byte(0xbe);w.word(0);}           // mov esi, 0 (5B, uniform length!)",
        " w.ins(0x4c89fa);                        // mov rdx, r15 (output str ptr)",
        " w.ins(0x4983c728);                      // add r15, 40 (8B len + <=24B text, aligned)",
        " w.bump();                               // HeapTrap if r15 exceeds the active heap limit",
        " w.byte(0xe8);w.word(w.buf ? targetOff - w.n - 4 : 0); // call blood_fmt_float",
        " w.byte(0x50);                           // push rax (str ptr)",
        " return w.n;",
        "}",
    ]
    out_path.write_text("\n".join(lines) + "\n")
    print(f"Wrote {out_path}")
