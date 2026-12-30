"""bench/gpu.sh time python3 tests/byte_intrinsics.py --gpu build/blood-gpu

Compile applications against the oracle's std and, on the GPU, against
the corresponding unmodified upstream declarations. Add --std to also
exercise all seven programs through one resident server with the full std.
"""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

CASES = {
    "unaligned": """
    let a: [u8; 11] = [9, 9, 1, 2, 3, 4, 5, 6, 7, 255, 9]
    let s = a[1..10]
    if std.bytes.load_u32_le(s, 1) != 0x04030201u32 { return 1 }
    if std.bytes.load_u64_le(s, 1) != 0xff07060504030201u64 { return 2 }
    42
""",
    "slice": """
    let a: [u8; 17] = [170u8; 17]
    std.bytes.store_u64_le_slice(mut a[1..16], 1, 0x80ff060504030201u64)
    std.bytes.store_u32_le_slice(mut a[1..16], 9, 0x81ff02feu32)
    std.bytes.store_u16_le_slice(mut a[1..16], 13, 0xff01u16)
    let s = a[1..16]
    if s[0] != 170 || s[1] != 1 || s[8] != 128 { return 1 }
    if std.bytes.load_u32_le(s, 9) != 0x81ff02feu32 { return 2 }
    if s[13] != 1 || s[14] != 255 || a[16] != 170 { return 3 }
    42
""",
    "buffer": """
    let b: buf<u8> = std.buf.filled(15, 170u8)
    std.bytes.store_u16_le(mut b, 1, 0xff80u16)
    std.bytes.store_u32_le(mut b, 3, 0x44332211u32)
    std.bytes.store_u64_le(mut b, 7, 0x8077665544332211u64)
    if std.buf.get(b, 0) != 170 || std.buf.get(b, 1) != 128 || std.buf.get(b, 2) != 255 { return 1 }
    if std.buf.get(b, 3) != 17 || std.buf.get(b, 6) != 68 { return 2 }
    if std.buf.get(b, 7) != 17 || std.buf.get(b, 14) != 128 { return 3 }
    42
""",
    "zero": """
    let b: buf<u8> = std.buf.filled(16, 204u8)
    let mid: [u8] = std.buf.slice_u8_mut(mut b, 4, 12)
    std.mem.volatile_zero(mut mid)
    let empty: [u8] = std.buf.slice_u8_mut(mut b, 2, 2)
    std.mem.volatile_zero(mut empty)
    for i in 0..16u64 {
        let want: u8 = if i >= 4 && i < 12 { 0 } else { 204 }
        if std.buf.get(b, i) != want { return 1 }
    }
    42
""",
    "bounds_read": """
    let a: [u8; 8] = [1u8; 8]
    std.bytes.load_u64_le(a[0..8], 1).to_u8()
""",
    "bounds_write": """
    let b: buf<u8> = std.buf.filled(3, 0u8)
    std.bytes.store_u32_le(mut b, 0, 7u32)
    0
""",
    "bounds_wrap": """
    let a: [u8; 4] = [0u8; 4]
    std.bytes.store_u16_le_slice(mut a[0..4], 18446744073709551615u64, 7u16)
    0
""",
}


def execute(exe):
    p = subprocess.run([exe], cwd=exe.parent, capture_output=True, timeout=5)
    trap = V.TRAP_RE.search(p.stderr)
    return p.returncode, p.stdout, trap.group(1) if trap else p.stderr


def resident(gpu, std):
    failed = 0
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as work:
        folder = Path(work)
        with subprocess.Popen([gpu, "--std", std, "--server"], cwd=folder, text=True,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE) as server:
            for label, body in CASES.items():
                exe = folder / label
                app = exe.with_suffix(".blood")
                app.write_text("pub fn main() -> u8 {\n" + body + "}\n")
                server.stdin.write(f"{exe}\t{app}\n")
                server.stdin.flush()
                reply = server.stdout.readline().strip()
                if not reply:
                    raise RuntimeError("server stopped during " + label)
                result = execute(exe) if reply == "0" else "compile error " + reply
                print(label, "resident", result, flush=True)
                failed += result != expected(label)
            server.stdin.close()
            failed += server.wait(timeout=10) != 0
    return failed


def expected(label):
    return (101, b"", b"bounds_check") if label.startswith("bounds") else (42, b"", b"")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--gpu", type=Path)
    parser.add_argument("--std", action="store_true")
    args = parser.parse_args()
    if args.std and not args.gpu:
        parser.error("--std requires --gpu")
    std = ROOT / "ref/blood/std"
    decls = [line for file in ("vec.blood", "bytes.blood", "bytes/ops.blood", "mem.blood")
             for line in (std / file).read_text().splitlines()
             if line.startswith(("pub fn std.bytes.load_u", "pub fn std.bytes.store_u",
                                 "pub fn std.mem.volatile_zero(", "pub fn std.buf.get<",
                                 "pub fn std.buf.filled<", "pub fn std.buf.slice_u8_mut("))
             and '@intrinsic("' in line and "_be" not in line]
    if len(decls) != 12:
        raise RuntimeError(decls)
    failed = 0
    for label, body in CASES.items():
        with tempfile.TemporaryDirectory(dir=ROOT / "build") as work:
            folder = Path(work)
            app = "pub fn main() -> u8 {\n" + body + "}\n"
            files = V.package(folder, {"main.blood": app.encode()})
            want = expected(label)
            for mode in ("dev", "release", "gpu"):
                if mode == "gpu":
                    if not args.gpu:
                        continue
                    lib = folder / "intrinsics.blood"
                    lib.write_text("\n".join(decls) + "\n")
                    cmd = [args.gpu.resolve(), "gpu", *files, lib]
                else:
                    cmd = V.oracle(mode=mode)
                p = V.run(cmd, folder, check=False)
                result = (p.stderr + p.stdout)[:400] if p.returncode else execute(
                    folder / ("gpu" if mode == "gpu" else "cpu_" + mode))
                print(label, mode, result, flush=True)
                failed += result != want
    if args.std:
        failed += resident(args.gpu.resolve(), std)
    return int(bool(failed))


if __name__ == "__main__":
    raise SystemExit(main())
