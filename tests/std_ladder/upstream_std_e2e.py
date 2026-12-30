#!/usr/bin/env python3
"""End-to-end backend differential suite combining unmodified ref/blood/std/
definitions with multi-feature upstream-shaped Blood programs.

Verifies GPU ELF64 execution against BOTH .local/blood 0.0.26 --dev and --release
(serial execution to respect shared memory limits).

Usage:
  bench/gpu.sh check timeout -s KILL 120 python3 tests/std_ladder/upstream_std_e2e.py --gpu build/blood-gpu
"""
from __future__ import annotations

import argparse
import os
import re
import subprocess as sp
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
import verify as V


def extract_std_vec() -> str:
    """Extract unmodified std.Vec + std.buf declarations from ref/blood/std/vec.blood."""
    lines = (ROOT / "ref/blood/std/vec.blood").read_text().splitlines()
    parts = ["namespace std;"]
    prefixes = [
        "pub struct std.Vec<",
        "pub fn std.buf.push<",
        "pub fn std.buf.len<",
        "pub fn std.buf.truncate<",
        "pub fn std.buf.swap<",
        "pub fn std.Vec.push<",
        "pub fn std.Vec.len<",
        "pub fn std.Vec.truncate<",
        "pub fn std.Vec.swap<",
    ]
    for prefix in prefixes:
        start = next(i for i, line in enumerate(lines) if line.startswith(prefix))
        end = lines.index("}", start) if lines[start].endswith("{") else start
        parts.append("\n".join(lines[start : end + 1]))
    return "\n".join(parts) + "\n"


CASES: dict[str, tuple[bool, str]] = {
    "vec_closures_open_lit": (
        True,
        """
fn fold_vec(v: std.Vec<u64>, init: u64, f: fn(u64, u64) -> u64) -> u64 {
    let acc = init
    for x in v {
        acc = f(acc, x)
    }
    acc
}

fn opt_val(o: Option<u64>, fallback: u64) -> u64 {
    o ?? fallback
}

pub fn main() -> u8 {
    let v: std.Vec<u64> = [5, 2, 8, 1, 4]
    v.push(10)
    v.push(99)
    v.truncate(6)
    v.swap(0, 5)
    let sum = fold_vec(v, 0, { a, b => a + b })
    let bonus = opt_val(.Some(v[0]), 0) + opt_val(.None, v.len())
    ((sum + bonus) % 251).to_u8()
}
""",
    ),
    "str_float_stdio_e2e": (
        False,
        """
pub fn main() -> u8 needs { std.sys.Stdio } fails { std.sys.IoError } {
    let s = "blood-gpu"
    let a: f64 = 0.1
    let b: f64 = 7.5 % 2.0
    let c: f32 = 0.1f32
    let ordered = "alpha" < "beta" && "beta" > "alpha" && s.starts_with("blood") && s.ends_with("gpu")
    let byte0 = s.byte(0)
    std.sys.Stdio.write_out("$a $b $c $ordered $byte0\\n")?
    std.sys.Stdio.eprintln("e2e-ok")
    0
}
""",
    ),
    "top3_env_fs_fails_defer": (
        True,
        """
struct Entry { name: str, score: i64 }
struct BadScore { v: i64 }

fn checked_entry(name: str, score: i64) -> Entry fails { BadScore } {
    if score < 0 { fail BadScore { v: score } }
    Entry { name: name.clone(), score }
}

fn run_log(fail_it: bool) needs { std.sys.Stdio } fails { BadScore, std.sys.IoError } {
    defer std.sys.Stdio.write_out("D1")?
    errdefer std.sys.Stdio.eprintln("ED")
    if fail_it { fail BadScore { v: -7 } }
}

pub fn main() -> u8 needs { std.sys.Env, std.sys.Fs, std.sys.Stdio } fails { std.sys.IoError } {
    let path = std.sys.Env.var("BLOOD_GPU_E2E_SCORES_PATH") ?? "scores.txt"
    std.sys.write_text(path, "ann=9,bob=5")?
    let has = std.sys.Fs.exists(path)?
    let txt = std.sys.Fs.read_text(path) ?? "fallback"
    let entries: std.Vec<Entry> = []
    let e1 = try { checked_entry("ann", 9)? } catch { BadScore { v } => Entry { name: "bad", score: v } }
    let e2 = try { checked_entry("neg", -3)? } catch { BadScore { v } => Entry { name: "caught", score: -v } }
    entries.push(e1)
    entries.push(e2)
    try { run_log(false)? } catch { BadScore { .. } => (), _ => ? }
    std.sys.Stdio.write_out("|")?
    try { run_log(true)? } catch { BadScore { .. } => (), _ => ? }
    let total = entries[0].score + entries[1].score
    std.sys.Stdio.write_out("|$has|$txt|$total\\n")?
    0
}
""",
    ),
    "service_generics_tuples": (
        False,
        """
service Calc {
    fn combine(a: i64, b: i64) -> i64;
    fn bias() -> i64;
}

layer Linear: Calc {
    fn combine(a: i64, b: i64) -> i64 { a * 2 + b }
    fn bias() -> i64 { 7 }
}

fn swap_pair<A, B>(move p: (A, B)) -> (B, A) { (p.1, p.0) }

fn compute(x: i64, y: i64) -> i64 needs { Calc } {
    let t = (x, y)
    let p = swap_pair(move t)
    Calc.combine(p.0, p.1) + Calc.bias()
}

pub fn main() -> u8 {
    provide { Linear } {
        let r = compute(10, 15)
        (r % 251).to_u8()
    }
}
""",
    ),
}


def execute(binary: Path, folder: Path) -> tuple[int, bytes, bytes]:
    run = sp.run([str(binary)], cwd=folder, capture_output=True, timeout=10)
    trap = V.TRAP_RE.search(run.stderr)
    return run.returncode, run.stdout, trap.group(1) if trap else run.stderr


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", type=Path, required=True)
    ap.add_argument("--dev-only", action="store_true")
    args = ap.parse_args()

    std_vec_src = extract_std_vec()
    backends = ("dev",) if args.dev_only else ("dev", "release")
    passed = 0
    failed = 0

    with V.server_process(args.gpu) as server:
        for label, (needs_vec, app_src) in CASES.items():
            with tempfile.TemporaryDirectory(dir=ROOT / "build") as work:
                folder = Path(work)
                files = V.package(folder, {"main.blood": app_src.encode()})
                expected = None
                oracle_ok = True
                for backend in backends:
                    p = V.run(V.oracle(mode=backend), folder, check=False)
                    if p.returncode != 0:
                        print(f"ORACLE_FAIL {label} ({backend}): {(p.stdout + p.stderr).decode(errors='replace')[:400]}", flush=True)
                        oracle_ok = False
                        break
                    res = execute(folder / f"cpu_{backend}", folder)
                    if expected is not None and expected != res:
                        print(f"ORACLE_MISMATCH {label}: dev={expected} release={res}", flush=True)
                        oracle_ok = False
                        break
                    expected = res
                if not oracle_ok:
                    failed += 1
                    continue

                gpu_inputs = list(files)
                if needs_vec:
                    vec_file = folder / "std_vec_extract.blood"
                    vec_file.write_text(std_vec_src)
                    gpu_inputs.insert(0, vec_file)

                # Clean any side-effect file created by oracle run before GPU run
                scores = folder / "scores.txt"
                if scores.exists():
                    scores.unlink()

                rc = V.resident(server, gpu_inputs)
                if rc != 0:
                    print(f"GPU_COMPILE_FAIL {label}: rc={rc}", flush=True)
                    failed += 1
                    continue

                got = execute(folder / "gpu", folder)
                if got != expected:
                    print(f"DIFF_FAIL {label}: gpu={got} vs oracle={expected}", flush=True)
                    failed += 1
                    continue

                passed += 1
                print(f"PASS {label:26s} | rc={got[0]} out={got[1]!r} err={got[2]!r}", flush=True)

    print(f"\nUpstream stdlib E2E summary: {passed}/{passed + failed} PASS (backends={','.join(backends)})", flush=True)
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
