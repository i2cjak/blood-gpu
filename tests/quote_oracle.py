"""Differential oracle test suite for Stage A quote { ... } against Blood 0.0.26."""
import argparse
import os
from pathlib import Path
import subprocess as sp
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
CPU = ROOT / ".local/blood"

for _k, _v in dict(TMPDIR="tmp", BLOOD_CACHE_DIR="cache/blood", XDG_CACHE_HOME="cache", CUDA_CACHE_PATH="cuda").items():
    os.environ[_k] = str(ROOT / ".local" / _v)

# Reject cases that must be rejected by BOTH Blood 0.0.26 and blood-gpu (without needing --std).
REJECT_CASES = {
    "dollar_outside_quote": "pub fn main() -> u8 { let x: u64 = 1; let y = $x; y.to_u8() }\n",
    "nested_quote": """
fn q(mut b: std.meta.Builder, x: std.meta.Expr) -> std.meta.Expr { quote { quote { $x } } }
pub fn main() -> u8 { 0 }
""",
    "splice_unknown": """
fn q(mut b: std.meta.Builder) -> std.meta.Expr { quote { $nope } }
pub fn main() -> u8 { 0 }
""",
    "no_builder_in_scope": """
fn q(x: std.meta.Expr) -> std.meta.Expr { quote { $x } }
pub fn main() -> u8 { 0 }
""",
    "builder_wrong_name": """
fn q(mut bb: std.meta.Builder, x: std.meta.Expr) -> std.meta.Expr { quote { $x } }
pub fn main() -> u8 { 0 }
""",
}

# Positive cases using standalone std.meta stub (GPU execution) and real std.meta (Blood 0.0.26).
STUB_META = """namespace std.meta
@derive(Copy) pub struct Def { pub id: u64 }
@derive(Copy) pub struct Expr { pub id: u64 }
@derive(Copy) pub enum BinOp { Add, Eq, Lt, And }
pub struct Builder { pub acc: u64 }
pub fn quote_site(mut b: Builder, e: Expr, s: str) -> Expr { b.acc += 1; Expr { id: e.id + 100 } }
pub fn uint_lit(mut b: Builder, v: u64) -> Expr { b.acc += v; Expr { id: v } }
pub fn u64_lit(mut b: Builder, v: u64) -> Expr { b.acc += v + 1; Expr { id: v } }
pub fn bool_lit(mut b: Builder, v: bool) -> Expr { b.acc += if v { 3 } else { 4 }; Expr { id: 2 } }
pub fn field_expr(mut b: Builder, base: Expr, field: str) -> Expr { b.acc += base.id + field.len; Expr { id: base.id + field.len } }
pub fn bin(mut b: Builder, op: BinOp, l: Expr, r: Expr) -> Expr {
    let k: u64 = match op { .Add => 1, .Eq => 2, .Lt => 3, .And => 4 }
    b.acc += k + l.id + r.id
    Expr { id: l.id + r.id }
}
namespace app
"""

GPU_POS_CASES = {
    "quote_bin_and_field": (
        STUB_META + """
fn q_bin(mut b: std.meta.Builder, x: std.meta.Expr) -> std.meta.Expr { quote { $x == 7 && $x < 9 } }
fn q_field(mut b: std.meta.Builder, x: std.meta.Expr, name: str) -> std.meta.Expr { quote { $x.count + $x.$name } }
pub fn main() -> u8 {
    let b = std.meta.Builder { acc: 0 }
    let x = std.meta.Expr { id: 5 }
    let e1 = q_bin(mut b, x)
    let e2 = q_field(mut b, x, "val")
    ((b.acc + e1.id + e2.id) % 251).to_u8()
}
""",
        109,
    ),
    "quote_lift_u64": (
        STUB_META + """
fn q_num(mut b: std.meta.Builder, n: u64) -> std.meta.Expr { quote { $n + 3 } }
pub fn main() -> u8 {
    let b = std.meta.Builder { acc: 0 }
    let e = q_num(mut b, 5)
    ((b.acc + e.id) % 251).to_u8()
}
""",
        127,
    ),
    "quote_u64_max": (
        """namespace std.meta
@derive(Copy) pub struct Def { pub id: u64 }
@derive(Copy) pub struct Expr { pub id: u64 }
pub struct Builder { pub acc: u64 }
pub fn quote_site(mut b: Builder, e: Expr, s: str) -> Expr { e }
pub fn uint_lit(mut b: Builder, v: u64) -> Expr { Expr { id: v } }
pub fn u64_lit(mut b: Builder, v: u64) -> Expr { Expr { id: v } }
namespace app
fn q_bare(mut b: std.meta.Builder) -> std.meta.Expr { quote { 18446744073709551615 } }
fn q_typed(mut b: std.meta.Builder) -> std.meta.Expr { quote { 18446744073709551615u64 } }
pub fn main() -> u8 {
    let b = std.meta.Builder { acc: 0 }
    let e1 = q_bare(mut b)
    let e2 = q_typed(mut b)
    if e1.id == 18446744073709551615u64 && e2.id == 18446744073709551615u64 { 42 } else { 1 }
}
""",
        42,
    ),
}

GPU_REJECT_CASES = {
    "lit_overflow_bare_1": (
        "fn q(mut b: std.meta.Builder) -> std.meta.Expr { quote { 18446744073709551616 } }\npub fn main() -> u8 { 0 }\n",
        STUB_META + "fn q(mut b: std.meta.Builder) -> std.meta.Expr { quote { 18446744073709551616 } }\npub fn main() -> u8 { 0 }\n",
    ),
    "lit_overflow_bare_2": (
        "fn q(mut b: std.meta.Builder) -> std.meta.Expr { quote { 99999999999999999999 } }\npub fn main() -> u8 { 0 }\n",
        STUB_META + "fn q(mut b: std.meta.Builder) -> std.meta.Expr { quote { 99999999999999999999 } }\npub fn main() -> u8 { 0 }\n",
    ),
    "lit_overflow_u64_1": (
        "fn q(mut b: std.meta.Builder) -> std.meta.Expr { quote { 18446744073709551616u64 } }\npub fn main() -> u8 { 0 }\n",
        STUB_META + "fn q(mut b: std.meta.Builder) -> std.meta.Expr { quote { 18446744073709551616u64 } }\npub fn main() -> u8 { 0 }\n",
    ),
    "lit_overflow_u64_2": (
        "fn q(mut b: std.meta.Builder) -> std.meta.Expr { quote { 99999999999999999999u64 } }\npub fn main() -> u8 { 0 }\n",
        STUB_META + "fn q(mut b: std.meta.Builder) -> std.meta.Expr { quote { 99999999999999999999u64 } }\npub fn main() -> u8 { 0 }\n",
    ),
}

ORACLE_POS_CASES = {
    "oracle_app_bin_field": """
fn q_bin(mut b: std.meta.Builder, x: std.meta.Expr) -> std.meta.Expr { quote { $x == 7 && $x < 9 } }
fn q_field(mut b: std.meta.Builder, x: std.meta.Expr, name: str) -> std.meta.Expr { quote { $x.count + $x.$name } }
pub fn main() -> u8 {
    let b = std.meta.Builder { types: [], pats: [], exprs: [] }
    let x = std.meta.param(mut b, 0)
    let e1 = q_bin(mut b, x)
    let e2 = q_field(mut b, x, "val")
    ((e1.id + e2.id + b.exprs.len()) % 251).to_u8()
}
""",
    "oracle_lift_u64": """
fn q_num(mut b: std.meta.Builder, n: u64) -> std.meta.Expr { quote { $n + 3 } }
pub fn main() -> u8 {
    let b = std.meta.Builder { types: [], pats: [], exprs: [] }
    let e = q_num(mut b, 5)
    (e.id + b.exprs.len()).to_u8()
}
""",
    "oracle_u64_max_bare": """
fn q_max(mut b: std.meta.Builder) -> std.meta.Expr { quote { 18446744073709551615 } }
pub fn main() -> u8 {
    let b = std.meta.Builder { types: [], pats: [], exprs: [] }
    let e = q_max(mut b)
    (e.id + b.exprs.len()).to_u8()
}
""",
    "oracle_u64_max_u64": """
fn q_max(mut b: std.meta.Builder) -> std.meta.Expr { quote { 18446744073709551615u64 } }
pub fn main() -> u8 {
    let b = std.meta.Builder { types: [], pats: [], exprs: [] }
    let e = q_max(mut b)
    (e.id + b.exprs.len()).to_u8()
}
""",
}


def run_cmd(args, cwd):
    return sp.run(args, cwd=cwd, capture_output=True, text=True, timeout=60)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", type=Path, default=BUILD / "blood-gpu")
    args = ap.parse_args()
    gpu = args.gpu.resolve()
    ok = 0
    total = 0

    with tempfile.TemporaryDirectory(dir=BUILD) as wd:
        root = Path(wd)

        def make_case_dir(name, src):
            d = root / name
            d.mkdir(parents=True, exist_ok=True)
            sp.run(["git", "init", "-q", d], check=True)
            (d / "package.blood").write_text('Package { name: "qtest" }\n')
            f = d / f"{name}.blood"
            f.write_text(src)
            return d, f

        for name, src in REJECT_CASES.items():
            total += 1
            d, f = make_case_dir(f"rej_{name}", src)
            cpu_dev = run_cmd([str(CPU), "--db", "s_dev", "build", "--dev", "main", "-o", "c_dev"], d)
            cpu_rel = run_cmd([str(CPU), "--db", "s_rel", "build", "--release", "main", "-o", "c_rel"], d)
            gpu_r = run_cmd([str(gpu), str(d / "g_bin"), str(f)], d)
            assert cpu_dev.returncode != 0 and cpu_rel.returncode != 0, f"{name}: oracle unexpectedly accepted"
            assert gpu_r.returncode != 0, f"{name}: GPU unexpectedly accepted"
            print(f"PASS reject/{name}")
            ok += 1

        for name, (ora_src, gpu_src) in GPU_REJECT_CASES.items():
            total += 1
            d, _ = make_case_dir(f"grej_{name}", ora_src)
            cpu_dev = run_cmd([str(CPU), "--db", "s_dev", "build", "--dev", "main", "-o", "c_dev"], d)
            cpu_rel = run_cmd([str(CPU), "--db", "s_rel", "build", "--release", "main", "-o", "c_rel"], d)
            gf = d / f"gpu_{name}.blood"
            gf.write_text(gpu_src)
            gpu_r = run_cmd([str(gpu), str(d / "g_bin"), str(gf)], d)
            assert cpu_dev.returncode != 0 and cpu_rel.returncode != 0, f"{name}: oracle unexpectedly accepted"
            assert gpu_r.returncode != 0 and "type mismatch" in gpu_r.stderr, f"{name}: GPU expected type mismatch, got rc={gpu_r.returncode} {gpu_r.stderr}"
            print(f"PASS reject/{name} (both rejected: {gpu_r.stderr.strip()})")
            ok += 1

        for name, src in ORACLE_POS_CASES.items():
            total += 1
            d, f = make_case_dir(f"ora_{name}", src)
            cpu_dev = run_cmd([str(CPU), "--db", "s_dev", "build", "--dev", "main", "-o", "c_dev"], d)
            cpu_rel = run_cmd([str(CPU), "--db", "s_rel", "build", "--release", "main", "-o", "c_rel"], d)
            assert cpu_dev.returncode == 0 and cpu_rel.returncode == 0, f"{name}: oracle failed {cpu_dev.stderr}"
            r1 = run_cmd([str(d / "c_dev")], d).returncode
            r2 = run_cmd([str(d / "c_rel")], d).returncode
            assert r1 == r2, f"{name}: dev={r1} != release={r2}"
            print(f"PASS {name} (oracle dev=release rc={r1})")
            ok += 1

        for name, (src, expect_rc) in GPU_POS_CASES.items():
            total += 1
            d, f = make_case_dir(f"gpu_{name}", src)
            gpu_r = run_cmd([str(gpu), str(d / "g_bin"), str(f)], d)
            assert gpu_r.returncode == 0, f"{name}: GPU compile failed {gpu_r.stderr}"
            rc = run_cmd([str(d / "g_bin")], d).returncode
            assert rc == expect_rc, f"{name}: GPU rc={rc} != expected {expect_rc}"
            print(f"PASS {name} (GPU rc={rc})")
            ok += 1

    print(f"\nquote_oracle: {ok}/{total} passed")


if __name__ == "__main__":
    main()
