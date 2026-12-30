#!/usr/bin/env python3
"""Empirically probe .local/blood 0.0.26 (--dev and --release) for backend ABI & codegen semantics.

Produces exact ground-truth behavior for:
  1. Integer widths (u8/u16/u32/u64/i8/i16/i32/i64): overflow, MIN/-1, div/rem by 0, shifts, casts
  2. Bitwise ops (&, |, ^, ~) and shift edge cases (signed/unsigned << and >>)
  3. Float ops (f32/f64): arithmetic, /0.0, NaN comparisons, float<->int conversions
  4. Error handling: fails, fail, ?, ??, catch, try, main() fails exit code & stderr
  5. Cleanup: defer and errdefer ordering on normal exit, early return, loop break/continue, error return, trap
  6. Option<T> / T?, multi-word structs/enums/tuples, closures, multi-op service/layer
"""
import json
import os
from pathlib import Path
import re
import subprocess as sp
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
CPU = ROOT / ".local/blood"
BUILD = ROOT / "build"
BUILD.mkdir(exist_ok=True)

for _name, _folder in dict(
    TMPDIR="tmp",
    BLOOD_CACHE_DIR="cache/blood",
    XDG_CACHE_HOME="cache",
    CUDA_CACHE_PATH="cuda",
).items():
    p = ROOT / ".local" / _folder
    p.mkdir(parents=True, exist_ok=True)
    os.environ[_name] = str(p)

TRAP_RE = re.compile(rb"blood trap:\s*([a-z0-9_]+)")

PROBES = {
    # --- 1. Integer widths, overflow, div/rem, shifts, casts ---
    "int_u8_add_ovf": """
pub fn main() -> u8 {
    let a: u8 = 200
    let b: u8 = 100
    a + b
}
""",
    "int_u16_add_ovf": """
pub fn main() -> u8 {
    let a: u16 = 60000
    let b: u16 = 10000
    (a + b).to_u8()
}
""",
    "int_u32_sub_ovf": """
pub fn main() -> u8 {
    let a: u32 = 3
    let b: u32 = 5
    (a - b).to_u8()
}
""",
    "int_i8_min_neg": """
pub fn main() -> u8 {
    let a: i8 = -128
    let b: i8 = -a
    b.to_u8()
}
""",
    "int_i8_min_div_neg1": """
pub fn main() -> u8 {
    let a: i8 = -128
    let b: i8 = -1
    (a / b).to_u8()
}
""",
    "int_i8_min_rem_neg1": """
pub fn main() -> u8 {
    let a: i8 = -128
    let b: i8 = -1
    (a % b).to_u8()
}
""",
    "int_i64_min_rem_neg1": """
pub fn main() -> u8 {
    let a: i64 = -9223372036854775807 - 1
    let b: i64 = -1
    (a % b).to_u8()
}
""",
    "int_div_zero": """
pub fn main() -> u8 {
    let a: u32 = 10
    let b: u32 = 0
    (a / b).to_u8()
}
""",
    "int_rem_zero": """
pub fn main() -> u8 {
    let a: i32 = 10
    let b: i32 = 0
    (a % b).to_u8()
}
""",
    "shift_u8_oob": """
pub fn main() -> u8 {
    let a: u8 = 1
    let s: u8 = 8
    a << s
}
""",
    "shift_u32_oob": """
pub fn main() -> u8 {
    let a: u32 = 1
    let s: u32 = 32
    (a << s).to_u8()
}
""",
    "shift_i32_neg_rhs": """
pub fn main() -> u8 {
    let a: i32 = 1
    let s: i32 = -1
    (a << s).to_u8()
}
""",
    "shift_u8_left_highbit": """
pub fn main() -> u8 {
    let a: u8 = 128
    let s: u8 = 1
    a << s
}
""",
    "shift_i8_left_sign": """
pub fn main() -> u8 {
    let a: i8 = 64
    let s: i8 = 1
    (a << s).to_u8()
}
""",
    "shift_i8_right_arith": """
pub fn main() -> u8 {
    let a: i8 = -16
    let s: i8 = 2
    let r: i8 = a >> s
    if r == -4 { 42 } else { 1 }
}
""",
    "cast_u64_to_u8_trunc": """
pub fn main() -> u8 {
    let a: u64 = 0x1234
    a.to_u8()
}
""",
    "cast_i64_neg_to_u8": """
pub fn main() -> u8 {
    let a: i64 = -1
    a.to_u8()
}
""",
    "cast_i8_neg_to_i64_sext": """
pub fn main() -> u8 {
    let a: i8 = -5
    let b: i64 = a.to_i64()
    if b == -5 { 77 } else { 1 }
}
""",
    "bitwise_ops": """
pub fn main() -> u8 {
    let a: u32 = 0xF0
    let b: u32 = 0x3C
    let r = ((a & b) | (a ^ b)) & 0xFF
    r.to_u8()
}
""",
    # --- 2. Floats ---
    "float_basic_f64": """
pub fn main() -> u8 {
    let a: f64 = 3.5
    let b: f64 = 2.0
    let c: f64 = (a * b) + 1.0
    if c == 8.0 { 8 } else { 1 }
}
""",
    "float_div_zero_inf": """
pub fn main() -> u8 {
    let a: f64 = 1.0
    let b: f64 = 0.0
    let c: f64 = a / b
    if c > 1000000.0 { 11 } else { 1 }
}
""",
    "float_nan_cmp": """
pub fn main() -> u8 {
    let z: f64 = 0.0
    let nan: f64 = z / z
    let eq = if nan == nan { 1u8 } else { 0u8 }
    let ne = if nan != nan { 2u8 } else { 0u8 }
    let lt = if nan < 1.0 { 4u8 } else { 0u8 }
    eq + ne + lt
}
""",
    "float_to_i64": """
pub fn main() -> u8 {
    let x: f64 = -7.9
    let y: i64 = x.to_i64()
    if y == -7 { 17 } else { 1 }
}
""",
    "float_nan_to_i64": """
pub fn main() -> u8 {
    let z: f64 = 0.0
    let nan: f64 = z / z
    let y: i64 = nan.to_i64()
    if y == 0 { 19 } else { 1 }
}
""",
    "float_inf_to_i64": """
pub fn main() -> u8 {
    let z: f64 = 0.0
    let pinf: f64 = 1.0 / z
    let ninf: f64 = -1.0 / z
    let a: i64 = pinf.to_i64()
    let b: i64 = ninf.to_i64()
    let ok1 = if a == 9223372036854775807 { 1u8 } else { 0u8 }
    let ok2 = if b == -9223372036854775807 - 1 { 2u8 } else { 0u8 }
    ok1 + ok2
}
""",
    "float_inf_to_u64": """
pub fn main() -> u8 {
    let z: f64 = 0.0
    let pinf: f64 = 1.0 / z
    let ninf: f64 = -1.0 / z
    let nan: f64 = z / z
    let a: u64 = pinf.to_u64()
    let b: u64 = ninf.to_u64()
    let c: u64 = nan.to_u64()
    let ok1 = if a == 18446744073709551615 { 1u8 } else { 0u8 }
    let ok2 = if b == 0 { 2u8 } else { 0u8 }
    let ok3 = if c == 0 { 4u8 } else { 0u8 }
    ok1 + ok2 + ok3
}
""",
    # --- 3. Errors: fails, fail, ?, ??, catch, try, main() fails ---
    "fail_catch_value": """
struct Bad { code: u64 }
fn risky(x: u64) -> u64 fails { Bad } {
    if x == 0 { fail Bad { code: 7 } }
    x + 10
}
pub fn main() -> u8 {
    let a = risky(5) catch { Bad { code } => code }
    let b = risky(0) catch { Bad { code } => code }
    (a + b).to_u8()
}
""",
    "fail_coalesce": """
struct Bad { code: u64 }
fn risky(x: u64) -> u64 fails { Bad } {
    if x == 0 { fail Bad { code: 9 } }
    x + 1
}
pub fn main() -> u8 {
    let a = risky(0) ?? 33
    a.to_u8()
}
""",
    "fail_propagate_main": """
struct Bad { code: u64 }
fn boom() -> u8 fails { Bad } {
    fail Bad { code: 42 }
}
pub fn main() -> u8 fails { Bad } {
    boom()?
}
""",
    "fail_enum_main": """
enum MyErr { A, B(u64) }
fn boom() -> u8 fails { MyErr } { fail .B(9) }
pub fn main() -> u8 fails { MyErr } { boom()? }
""",
    "option_coalesce_match": """
fn maybe(x: u64) -> Option<u64> {
    if x == 0 { .None } else { .Some(x * 3) }
}
pub fn main() -> u8 {
    let a = maybe(4) ?? 0
    let b = maybe(0) ?? 5
    (a + b).to_u8()
}
""",
    # --- 4. defer / errdefer ordering ---
    "defer_order_normal_and_return": """
fn run(early: bool) -> () needs { std.sys.Stdio } fails { std.sys.IoError } {
    defer { std.sys.Stdio.write_out("1") catch { _ => () } }
    defer { std.sys.Stdio.write_out("2") catch { _ => () } }
    if early {
        defer { std.sys.Stdio.write_out("E") catch { _ => () } }
        return
    }
    std.sys.Stdio.write_out("B")?
}
pub fn main() -> u8 needs { std.sys.Stdio } fails { std.sys.IoError } {
    run(false)?
    std.sys.Stdio.write_out("|")?
    run(true)?
    0
}
""",
    "errdefer_order": """
struct Bad {}
fn f(fail_it: bool) -> u64 needs { std.sys.Stdio } fails { Bad, std.sys.IoError } {
    defer { std.sys.Stdio.write_out("D") catch { _ => () } }
    errdefer { std.sys.Stdio.write_out("E") catch { _ => () } }
    if fail_it { fail Bad {} }
    1
}
pub fn main() -> u8 needs { std.sys.Stdio } fails { std.sys.IoError } {
    let _ = f(false) catch { _ => 0 }
    std.sys.Stdio.write_out("|")?
    let _ = f(true) catch { _ => 0 }
    0
}
""",
    "defer_skipped_on_trap": """
pub fn main() -> u8 needs { std.sys.Stdio } fails { std.sys.IoError } {
    defer { std.sys.Stdio.write_out("RAN") catch { _ => () } }
    let a: u8 = 250
    let b: u8 = 10
    a + b
}
""",
    "defer_loop_break_continue": """
pub fn main() -> u8 needs { std.sys.Stdio } fails { std.sys.IoError } {
    for i in 0..4 {
        defer { std.sys.Stdio.write_out("$i") catch { _ => () } }
        if i == 1 { continue }
        if i == 2 { break }
        std.sys.Stdio.write_out("b")?
    }
    0
}
""",
    # --- 5. Multi-op service & layer ---
    "service_multi_op": """
service Math {
    fn add(a: u64, b: u64) -> u64
    fn mul(a: u64, b: u64) -> u64
}
layer FastMath : Math {
    fn add(a: u64, b: u64) -> u64 { a + b }
    fn mul(a: u64, b: u64) -> u64 { a * b }
}
fn calc(x: u64) -> u64 needs { Math } {
    Math.mul(Math.add(x, 2), 3)
}
pub fn main() -> u8 {
    provide { FastMath } { calc(5) }.to_u8()
}
""",
    # --- 6. Closures ---
    "closure_capture": """
fn apply(x: u64, f: (u64) -> u64) -> u64 { f(x) }
pub fn main() -> u8 {
    let k: u64 = 10
    let r = apply(7) { v => v + k }
    r.to_u8()
}
""",
    # --- 7. Tuples ---
    "tuple_basic": """
fn swap(p: (u64, u64)) -> (u64, u64) { (p.1, p.0) }
pub fn main() -> u8 {
    let t = swap((3, 9))
    (t.0 * 10 + t.1).to_u8()
}
""",
}


def run_probe(name: str, src: str, gpu_bin: Path | None = None):
    out = {}
    modes = ("dev", "release") if gpu_bin is None else ("dev", "gpu")
    for mode in modes:
        with tempfile.TemporaryDirectory(dir=BUILD) as td:
            folder = Path(td)
            sp.run(["git", "init", "-q", folder], check=True)
            (folder / "package.blood").write_text('Package { name: "probe" }\n')
            main_file = folder / "main.blood"
            main_file.write_text(src.lstrip())
            if mode == "gpu":
                build = sp.run(
                    [str(gpu_bin), str(folder / "bin_gpu"), str(main_file)],
                    cwd=folder,
                    capture_output=True,
                    timeout=30,
                )
            else:
                flag = "--dev" if mode == "dev" else "--release"
                build = sp.run(
                    [str(CPU), "--db", f"db_{mode}", "build", flag, "main", "-o", f"bin_{mode}"],
                    cwd=folder,
                    capture_output=True,
                    timeout=120,
                )
            if build.returncode != 0:
                out[mode] = {
                    "build_rc": build.returncode,
                    "build_err": build.stderr.decode(errors="replace").strip()[:300],
                }
                continue
            run = sp.run([str(folder / f"bin_{mode}")], cwd=folder, capture_output=True, timeout=30)
            m = TRAP_RE.search(run.stderr)
            out[mode] = {
                "rc": run.returncode,
                "stdout": run.stdout.decode(errors="replace"),
                "stderr": run.stderr.decode(errors="replace").strip()[:200],
                "trap": m.group(1).decode() if m else "",
            }
    return out


def main():
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument("filter", nargs="?", default=None)
    ap.add_argument("--gpu", type=Path, default=None, help="Compare blood-gpu binary against --dev oracle")
    args = ap.parse_args()
    if args.gpu:
        args.gpu = args.gpu.resolve()
    results = {}
    passed = 0
    total = 0
    for name, src in PROBES.items():
        if args.filter and args.filter not in name:
            continue
        total += 1
        res = run_probe(name, src, gpu_bin=args.gpu)
        results[name] = res
        d = res["dev"]
        other_key = "gpu" if args.gpu else "release"
        r = res[other_key]
        def fmt(x):
            if "build_rc" in x:
                return f"BUILD_ERR({x['build_rc']}): {x['build_err'].splitlines()[0] if x['build_err'] else ''}"
            if x["trap"]:
                return f"rc={x['rc']} trap={x['trap']} out={x['stdout']!r}"
            return f"rc={x['rc']} out={x['stdout']!r} err={x['stderr']!r}"
        match = (
            "build_rc" not in d and "build_rc" not in r
            and d.get("rc") == r.get("rc")
            and d.get("trap") == r.get("trap")
            and d.get("stdout") == r.get("stdout")
        )
        if match:
            passed += 1
        diff = "" if match else f" [DEV!={other_key.upper()}]"
        print(f"{name:30s} | dev: {fmt(d)} | {other_key}: {fmt(r)}{diff}", flush=True)
    print(f"\nMatched {passed}/{total} probes", flush=True)
    out_path = ROOT / "build/semantics_probes.json"
    out_path.write_text(json.dumps(results, indent=2) + "\n")


if __name__ == "__main__":
    main()
