#!/usr/bin/env python3
"""Generate src/x86_sha256.cuh: standalone PIC x86-64 FIPS 180-4 SHA-256 block compressor.

Calling convention (SysV AMD64, -mno-sse -mno-sse2, 0 relocations):
  void sha256_blocks(uint64_t *state, const uint64_t *blocks, uint64_t nblocks);
    rdi = pointer to word-strided [u32] state data (8 words, low 32 bits used)
    rsi = pointer to word-strided [u8] blocks data (64 * nblocks words, low 8 bits used)
    rdx = number of complete 64-byte blocks to compress
Preserves rbx, rbp, r12-r15.
"""
import argparse, hashlib, os, subprocess, sys, tempfile
from pathlib import Path

C_SRC = r"""
#include <stdint.h>

static inline uint32_t rotr32(uint32_t x, uint32_t n) {
    return (x >> n) | (x << (32u - n));
}

__attribute__((section(".text.entry")))
void sha256_blocks(uint64_t *state, const uint64_t *blocks, uint64_t nblocks) {
    static const uint32_t K[64] = {
        0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u,
        0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
        0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u,
        0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
        0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu,
        0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
        0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u,
        0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
        0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u,
        0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
        0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u,
        0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
        0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u,
        0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
        0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u,
        0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u
    };

    uint32_t s0 = (uint32_t)state[0];
    uint32_t s1 = (uint32_t)state[1];
    uint32_t s2 = (uint32_t)state[2];
    uint32_t s3 = (uint32_t)state[3];
    uint32_t s4 = (uint32_t)state[4];
    uint32_t s5 = (uint32_t)state[5];
    uint32_t s6 = (uint32_t)state[6];
    uint32_t s7 = (uint32_t)state[7];

    uint32_t w[64];
    for (uint64_t b = 0; b < nblocks; b++) {
        const uint64_t *p = blocks + (b << 6);
        for (int i = 0; i < 16; i++) {
            uint32_t b0 = (uint32_t)(p[i * 4 + 0] & 0xffu);
            uint32_t b1 = (uint32_t)(p[i * 4 + 1] & 0xffu);
            uint32_t b2 = (uint32_t)(p[i * 4 + 2] & 0xffu);
            uint32_t b3 = (uint32_t)(p[i * 4 + 3] & 0xffu);
            w[i] = (b0 << 24) | (b1 << 16) | (b2 << 8) | b3;
        }
        for (int i = 16; i < 64; i++) {
            uint32_t x = w[i - 15];
            uint32_t y = w[i - 2];
            uint32_t sig0 = rotr32(x, 7u) ^ rotr32(x, 18u) ^ (x >> 3);
            uint32_t sig1 = rotr32(y, 17u) ^ rotr32(y, 19u) ^ (y >> 10);
            w[i] = w[i - 16] + sig0 + w[i - 7] + sig1;
        }
        uint32_t a = s0, bv = s1, c = s2, d = s3;
        uint32_t e = s4, f = s5, g = s6, h = s7;
        for (int r = 0; r < 64; r++) {
            uint32_t S1 = rotr32(e, 6u) ^ rotr32(e, 11u) ^ rotr32(e, 25u);
            uint32_t ch = (e & f) ^ ((~e) & g);
            uint32_t t1 = h + S1 + ch + K[r] + w[r];
            uint32_t S0 = rotr32(a, 2u) ^ rotr32(a, 13u) ^ rotr32(a, 22u);
            uint32_t maj = (a & bv) ^ (a & c) ^ (bv & c);
            uint32_t t2 = S0 + maj;
            h = g; g = f; f = e; e = d + t1;
            d = c; c = bv; bv = a; a = t1 + t2;
        }
        s0 += a; s1 += bv; s2 += c; s3 += d;
        s4 += e; s5 += f; s6 += g; s7 += h;
    }

    state[0] = (uint64_t)s0;
    state[1] = (uint64_t)s1;
    state[2] = (uint64_t)s2;
    state[3] = (uint64_t)s3;
    state[4] = (uint64_t)s4;
    state[5] = (uint64_t)s5;
    state[6] = (uint64_t)s6;
    state[7] = (uint64_t)s7;
}
"""

LD_SCRIPT = r"""
SECTIONS {
  . = 0;
  .blob : {
    *(.text.entry)
    *(.text .text.*)
    *(.rodata .rodata.*)
  }
  /DISCARD/ : { *(.comment) *(.note.*) *(.eh_frame*) }
}
"""

def build_blob():
    with tempfile.TemporaryDirectory() as td:
        td = Path(td)
        cfile = td / "sha256.c"
        ofile = td / "sha256.o"
        ldfile = td / "blob.ld"
        elf = td / "blob.elf"
        binf = td / "blob.bin"
        cfile.write_text(C_SRC)
        ldfile.write_text(LD_SCRIPT)
        subprocess.check_call([
            "gcc", "-Os", "-fPIC", "-fno-asynchronous-unwind-tables",
            "-fno-stack-protector", "-fno-plt", "-mno-sse", "-mno-sse2",
            "-ffreestanding", "-c", str(cfile), "-o", str(ofile)
        ])
        subprocess.check_call([
            "ld", "-T", str(ldfile), "--oformat=elf64-x86-64",
            "-o", str(elf), str(ofile)
        ])
        relocs = subprocess.check_output(["readelf", "-r", str(elf)], text=True)
        if "There are no relocations" not in relocs:
            raise RuntimeError(f"Unexpected relocations:\n{relocs}")
        syms = subprocess.check_output(["nm", str(elf)], text=True)
        for line in syms.splitlines():
            parts = line.split()
            if len(parts) == 3 and parts[2] == "sha256_blocks":
                assert int(parts[0], 16) == 0, f"entry not at offset 0: {line}"
        subprocess.check_call(["objcopy", "-O", "binary", str(elf), str(binf)])
        return binf.read_bytes()

def render_header(blob: bytes) -> str:
    lines = [
        "#pragma once",
        "// Generated by tools/gen_sha256.py — do not edit by hand.",
        "// Standalone PIC x86-64 FIPS 180-4 SHA-256 block compressor (-mno-sse -mno-sse2, 0 relocations).",
        "// void sha256_blocks(uint64_t *state, const uint64_t *blocks, uint64_t nblocks);",
        f"static constexpr int Sha256BlobLen = {len(blob)};",
        "__device__ __constant__ static const unsigned char Sha256Blob[Sha256BlobLen] = {",
    ]
    for i in range(0, len(blob), 16):
        chunk = ", ".join(f"0x{b:02x}" for b in blob[i:i+16])
        lines.append(f" {chunk},")
    lines.append("};")
    return "\n".join(lines) + "\n"

def host_test(blob: bytes):
    import ctypes, mmap, random
    buf = mmap.mmap(-1, (len(blob) + 4095) & ~4095,
                    prot=mmap.PROT_READ | mmap.PROT_WRITE | mmap.PROT_EXEC)
    buf.write(blob)
    addr = ctypes.addressof(ctypes.c_char.from_buffer(buf))
    fn = ctypes.CFUNCTYPE(None, ctypes.POINTER(ctypes.c_uint64),
                          ctypes.POINTER(ctypes.c_uint64), ctypes.c_uint64)(addr)
    iv = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
          0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
    rng = random.Random(2026)
    msgs = [b"", b"abc", b"a" * 55, b"a" * 56, b"a" * 64, bytes(range(256))]
    for _ in range(20):
        msgs.append(rng.randbytes(rng.randint(0, 400)))
    for msg in msgs:
        # Pad per FIPS 180-4
        bitlen = len(msg) * 8
        padded = msg + b"\x80"
        padded += b"\x00" * ((56 - (len(padded) % 64)) % 64)
        padded += bitlen.to_bytes(8, "big")
        assert len(padded) % 64 == 0
        st = (ctypes.c_uint64 * 8)(*iv)
        blk = (ctypes.c_uint64 * len(padded))(*padded)
        fn(st, blk, len(padded) // 64)
        got = b"".join(int(st[i]).to_bytes(4, "big") for i in range(8))
        want = hashlib.sha256(msg).digest()
        assert got == want, f"mismatch for len {len(msg)}: {got.hex()} != {want.hex()}"
    print(f"host_test: {len(msgs)}/{len(msgs)} SHA-256 digests match hashlib ({len(blob)} bytes)")

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--test", action="store_true")
    args = ap.parse_args()
    blob = build_blob()
    if args.test:
        host_test(blob)
    hdr = render_header(blob)
    out = Path(__file__).resolve().parent.parent / "src" / "x86_sha256.cuh"
    if args.check:
        if not out.exists() or out.read_text() != hdr:
            sys.exit("src/x86_sha256.cuh is out of date; run tools/gen_sha256.py")
        print(f"ok: {out} matches ({len(blob)} bytes)")
    else:
        out.write_text(hdr)
        print(f"wrote {out} ({len(blob)} bytes)")

if __name__ == "__main__":
    main()
