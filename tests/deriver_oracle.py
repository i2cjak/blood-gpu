#!/usr/bin/env python3
"""Oracle + GPU tests for Stage B (@deriver GPU execution):
1. Hard step/budget/recursion safety limits (tested FIRST so endless derivers cannot hang GPU).
2. Real std.EnumTag (std.meta.derive_enum_tag) end-to-end vs Blood 0.0.26 --dev and --release:
   - unit enum, payload enum, struct refusal, linear enum refusal, and >4 MiB exact-mode file.
"""
import argparse
import subprocess as sp
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CPU = (ROOT / ".local" / "blood").resolve()
BUILD = ROOT / "build"

# Standalone std.meta subset matching ref/blood/std/meta.blood + derive_enum_tag verbatim.
STD_META_STUB = """\
namespace std;
pub fn std.buf.new<T>() -> buf<T> = @intrinsic("buf_new")
pub fn std.buf.len<T>(b: buf<T>) -> u64 = @intrinsic("buf_len")
pub fn std.buf.get<T>(b: buf<T>, i: u64) -> T = @intrinsic("buf_get")
pub fn std.buf.push<T>(mut b: buf<T>, move v: T) = @intrinsic("buf_push")

@derive(Copy) pub struct std.meta.Def { id: u64 }
@derive(Copy) pub struct std.meta.Ty { id: u64 }
@derive(Copy) pub struct std.meta.Pat { id: u64 }
@derive(Copy) pub struct std.meta.Expr { id: u64 }
pub enum std.meta.Literal { Unit, Bool { value: bool }, U8 { value: u8 }, U64 { value: u64 } }
pub struct std.meta.Field { name: str }
pub struct std.meta.Variant { name: str, fields: buf<std.meta.Field> }
pub enum std.meta.DefShape {
    Struct { linear: bool, fields: buf<std.meta.Field> },
    Enum { linear: bool, variants: buf<std.meta.Variant> },
    Other,
}
pub struct std.meta.DefInfo { name: str, shape: std.meta.DefShape }
pub struct std.meta.Schema { target: std.meta.Def, trait_def: std.meta.Def, defs: buf<std.meta.DefInfo> }
pub enum std.meta.PatNode { Wild, Variant { def: std.meta.Def, variant: str, fields: buf<std.meta.Field>, rest: bool } }
pub struct std.meta.MatchArm { pat: std.meta.Pat, body: std.meta.Expr }
pub enum std.meta.ExprNode {
    Lit { lit: std.meta.Literal },
    Param { index: u32 },
    Match { scrutinee: std.meta.Expr, arms: buf<std.meta.MatchArm> },
}
@derive(Copy) pub enum std.meta.OverflowMode { Default }
pub struct std.meta.ImplFn { name: str, overflow: std.meta.OverflowMode, body: std.meta.Expr }
pub struct std.meta.Builder { pats: buf<std.meta.PatNode>, exprs: buf<std.meta.ExprNode> }
pub enum std.meta.DerivePlan {
    Emit { pats: buf<std.meta.PatNode>, exprs: buf<std.meta.ExprNode>, fns: buf<std.meta.ImplFn> },
    Refuse { field: str, reason: str },
}
pub fn std.meta.def_info(s: std.meta.Schema, d: std.meta.Def) -> std.meta.DefInfo { std.buf.get(s.defs, d.id) }
pub fn std.meta.builder(s: std.meta.Schema) -> std.meta.Builder {
    std.meta.Builder { pats: std.buf.new<std.meta.PatNode>(), exprs: std.buf.new<std.meta.ExprNode>() }
}
pub fn std.meta.u64_lit(mut b: std.meta.Builder, v: u64) -> std.meta.Expr {
    let id = std.buf.len(b.exprs)
    std.buf.push(mut b.exprs, move std.meta.ExprNode.Lit { lit: std.meta.Literal.U64 { value: v } })
    std.meta.Expr { id }
}
pub fn std.meta.param(mut b: std.meta.Builder, index: u32) -> std.meta.Expr {
    let id = std.buf.len(b.exprs)
    std.buf.push(mut b.exprs, move std.meta.ExprNode.Param { index })
    std.meta.Expr { id }
}
pub fn std.meta.variant_bind_pat(mut b: std.meta.Builder, def: std.meta.Def, variant: str, prefix: str, fields: buf<std.meta.Field>) -> std.meta.Pat {
    let id = std.buf.len(b.pats)
    std.buf.push(mut b.pats, move std.meta.PatNode.Variant { def, variant: variant.clone(), fields: fields.clone(), rest: true })
    std.meta.Pat { id }
}
pub fn std.meta.arm(mut b: std.meta.Builder, pat: std.meta.Pat, body: std.meta.Expr) -> std.meta.MatchArm {
    std.meta.MatchArm { pat, body }
}
pub fn std.meta.match_expr(mut b: std.meta.Builder, scrutinee: std.meta.Expr, arms: buf<std.meta.MatchArm>) -> std.meta.Expr {
    let id = std.buf.len(b.exprs)
    std.buf.push(mut b.exprs, move std.meta.ExprNode.Match { scrutinee, arms: arms.clone() })
    std.meta.Expr { id }
}
pub fn std.meta.emit_one(b: std.meta.Builder, name: str, overflow: std.meta.OverflowMode, body: std.meta.Expr) -> std.meta.DerivePlan {
    let fns = std.buf.new<std.meta.ImplFn>()
    std.buf.push(mut fns, move std.meta.ImplFn { name: name.clone(), overflow, body })
    std.meta.DerivePlan.Emit { pats: b.pats.clone(), exprs: b.exprs.clone(), fns }
}

@deriver(std.meta.derive_enum_tag)
pub trait std.EnumTag {
    fn tag(x: Self) -> u64;
}

@budget(max_steps: 4000000)
pub fn std.meta.derive_enum_tag(s: std.meta.Schema) -> std.meta.DerivePlan {
    match std.meta.def_info(s, s.target).shape {
        std.meta.DefShape.Enum { linear: true, .. } => std.meta.DerivePlan.Refuse {
            field: "",
            reason: "EnumTag expects a non-linear enum",
        },
        std.meta.DefShape.Enum { linear: false, variants } => {
            let b: std.meta.Builder = std.meta.builder(s)
            let n: u64 = std.buf.len(variants)
            let body: std.meta.Expr = if n == 0u64 {
                std.meta.u64_lit(mut b, 0u64)
            } else {
                let target: std.meta.Def = s.target
                let no_fields = std.buf.new<std.meta.Field>()
                let arms = std.buf.new<std.meta.MatchArm>()
                for i: u64 in 0..n {
                    let pat: std.meta.Pat = std.meta.variant_bind_pat(mut b, target, std.buf.get(variants, i).name, "", no_fields)
                    let idx_lit: std.meta.Expr = std.meta.u64_lit(mut b, i)
                    std.buf.push(mut arms, move std.meta.arm(mut b, pat, idx_lit))
                }
                let x: std.meta.Expr = std.meta.param(mut b, 0u32)
                quote { match $x { ..$arms } }
            }
            std.meta.emit_one(b, "tag", std.meta.OverflowMode.Default, body)
        },
        _ => std.meta.DerivePlan.Refuse {
            field: "",
            reason: "EnumTag expects an enum",
        },
    }
}
"""

SAFETY_REJECT_CASES = {
    "endless_no_budget": STD_META_STUB + """
pub fn spin(s: std.meta.Schema) -> std.meta.DerivePlan {
    let i: u64 = 0
    while true { i = i + 1 }
    std.meta.DerivePlan.Refuse { field: "", reason: "unreachable" }
}
@deriver(spin) pub trait Spin { fn f(x: Self) -> u64; }
@derive(Spin) enum E { A, B }
pub fn main() -> u8 { Spin.f(E.A).to_u8() }
""",
    "budget_exceeded": STD_META_STUB + """
@budget(max_steps: 200)
pub fn slow(s: std.meta.Schema) -> std.meta.DerivePlan {
    let acc: u64 = 0
    for i: u64 in 0..1000 { acc = acc + i }
    std.meta.DerivePlan.Refuse { field: "", reason: "done" }
}
@deriver(slow) pub trait Slow { fn f(x: Self) -> u64; }
@derive(Slow) enum E { A, B }
pub fn main() -> u8 { Slow.f(E.A).to_u8() }
""",
    "infinite_recursion": STD_META_STUB + """
pub fn rec(s: std.meta.Schema) -> std.meta.DerivePlan { rec(s) }
@deriver(rec) pub trait Rec { fn f(x: Self) -> u64; }
@derive(Rec) enum E { A, B }
pub fn main() -> u8 { Rec.f(E.A).to_u8() }
""",
}

ENUM_TAG_POS = {
    "unit_enum": (
        """\
@derive(std.EnumTag)
enum Color { Red, Green, Blue }
pub fn main() -> u8 {
    let a = std.EnumTag.tag(Color.Red)
    let b = std.EnumTag.tag(Color.Green)
    let c = std.EnumTag.tag(Color.Blue)
    (a + b * 10 + c * 100).to_u8()
}
""",
        210,
    ),
    "payload_enum": (
        """\
@derive(std.EnumTag)
enum Shape { Empty, Circle { r: u64 }, Rect { w: u64, h: u64 } }
pub fn main() -> u8 {
    let a = std.EnumTag.tag(Shape.Empty)
    let b = std.EnumTag.tag(Shape.Circle { r: 9 })
    let c = std.EnumTag.tag(Shape.Rect { w: 3, h: 4 })
    (a + b * 10 + c * 100).to_u8()
}
""",
        210,
    ),
}

ENUM_TAG_REJECT = {
    "refuse_struct": """\
@derive(std.EnumTag)
struct Point { x: u64, y: u64 }
pub fn main() -> u8 { std.EnumTag.tag(Point { x: 1, y: 2 }).to_u8() }
""",
    "refuse_linear_enum": """\
@derive(std.EnumTag)
linear enum Token { A, B }
pub fn main() -> u8 {
    let t = Token.A
    let r = std.EnumTag.tag(t)
    match move t { Token.A => r.to_u8(), Token.B => 1 }
}
""",
}


def run_cmd(args, cwd, timeout=30):
    return sp.run(args, cwd=cwd, capture_output=True, text=True, timeout=timeout)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", type=Path, default=BUILD / "blood-gpu")
    args = ap.parse_args()
    gpu = args.gpu.resolve()
    ok = 0
    total = 0

    with tempfile.TemporaryDirectory(dir=BUILD) as wd:
        root = Path(wd)

        # 1. Safety limits FIRST (endless loop, budget exhaustion, infinite recursion).
        for name, src in SAFETY_REJECT_CASES.items():
            total += 1
            d = root / f"safe_{name}"
            d.mkdir()
            f = d / f"{name}.blood"
            f.write_text(src)
            t0 = time.monotonic()
            r = run_cmd([str(gpu), str(d / "out"), str(f)], d, timeout=15)
            dt = (time.monotonic() - t0) * 1000.0
            assert r.returncode != 0, f"{name}: GPU unexpectedly accepted"
            assert "arena or nesting limit" in r.stderr, f"{name}: expected budget/limit error, got: {r.stderr.strip()}"
            assert dt < 5000.0, f"{name}: took too long ({dt:.1f} ms)"
            print(f"PASS safety/{name} (rejected in {dt:.1f} ms: {r.stderr.strip()})")
            ok += 1

        # 2. Positive EnumTag cases: compare GPU against Blood 0.0.26 --dev and --release.
        for name, (user_src, expect_rc) in ENUM_TAG_POS.items():
            total += 1
            d = root / f"pos_{name}"
            d.mkdir()
            sp.run(["git", "init", "-q", d], check=True)
            (d / "package.blood").write_text('Package { name: "et" }\n')
            (d / "main.blood").write_text(user_src)
            c_dev = run_cmd([str(CPU), "--db", "sd", "build", "--dev", "main", "-o", "c_dev"], d)
            c_rel = run_cmd([str(CPU), "--db", "sr", "build", "--release", "main", "-o", "c_rel"], d)
            assert c_dev.returncode == 0 and c_rel.returncode == 0, f"{name}: oracle failed {c_dev.stderr}"
            rc_dev = run_cmd([str(d / "c_dev")], d).returncode
            rc_rel = run_cmd([str(d / "c_rel")], d).returncode
            assert rc_dev == rc_rel == expect_rc, f"{name}: oracle {rc_dev}/{rc_rel} != {expect_rc}"

            gf = d / "gpu_main.blood"
            gf.write_text(STD_META_STUB + "\nnamespace app;\n" + user_src)
            gr = run_cmd([str(gpu), str(d / "g_bin"), str(gf)], d)
            assert gr.returncode == 0, f"{name}: GPU failed: {gr.stderr}"
            rc_gpu = run_cmd([str(d / "g_bin")], d).returncode
            assert rc_gpu == expect_rc, f"{name}: GPU rc={rc_gpu} != {expect_rc}"
            print(f"PASS enum_tag/{name} (oracle dev=release=GPU rc={rc_gpu})")
            ok += 1

        # 3. Refusal EnumTag cases: both Blood and GPU must reject.
        for name, user_src in ENUM_TAG_REJECT.items():
            total += 1
            d = root / f"rej_{name}"
            d.mkdir()
            sp.run(["git", "init", "-q", d], check=True)
            (d / "package.blood").write_text('Package { name: "et" }\n')
            (d / "main.blood").write_text(user_src)
            c_dev = run_cmd([str(CPU), "--db", "sd", "build", "--dev", "main", "-o", "c_dev"], d)
            assert c_dev.returncode != 0, f"{name}: oracle unexpectedly accepted"
            gf = d / "gpu_main.blood"
            gf.write_text(STD_META_STUB + "\nnamespace app;\n" + user_src)
            gr = run_cmd([str(gpu), str(d / "g_bin"), str(gf)], d)
            assert gr.returncode != 0, f"{name}: GPU unexpectedly accepted"
            print(f"PASS enum_tag/{name} (both rejected: {gr.stderr.strip()})")
            ok += 1

        # 4. >4 MiB exact-mode test with @derive(std.EnumTag).
        total += 1
        d = root / "exact_4mb"
        d.mkdir()
        pad = ("// " + "x" * 96 + "\n") * 45000  # ~4.5 MiB triggers exact mode (> 4 MiB)
        gf = d / "exact_4mb.blood"
        gf.write_text(STD_META_STUB + "\nnamespace app;\n" + pad + ENUM_TAG_POS["unit_enum"][0])
        assert gf.stat().st_size > (4 << 20)
        gr = run_cmd([str(gpu), str(d / "g_bin"), str(gf)], d)
        assert gr.returncode == 0, f"exact_4mb: GPU failed: {gr.stderr}"
        rc_gpu = run_cmd([str(d / "g_bin")], d).returncode
        assert rc_gpu == 210, f"exact_4mb: GPU rc={rc_gpu} != 210"
        print(f"PASS exact_4mb ({gf.stat().st_size / (1<<20):.2f} MiB, GPU rc={rc_gpu})")
        ok += 1

        # 5. 1,000 derive targets (verifies batched 32 MiB VM heap cap, no OOM).
        total += 1
        d = root / "scale_1000"
        d.mkdir()
        enums = "\n".join(f"@derive(std.EnumTag) enum E{k} {{ A, B, C }}" for k in range(1000))
        gf = d / "scale_1000.blood"
        gf.write_text(
            STD_META_STUB
            + "\nnamespace app;\n"
            + enums
            + "\npub fn main() -> u8 {\n"
            + "    let a = std.EnumTag.tag(E0.B)\n"
            + "    let b = std.EnumTag.tag(E500.C)\n"
            + "    let c = std.EnumTag.tag(E999.C)\n"
            + "    (a + b * 10 + c * 100).to_u8()\n"
            + "}\n"
        )
        t0 = time.monotonic()
        gr = run_cmd([str(gpu), str(d / "g_bin"), str(gf)], d, timeout=60)
        dt = (time.monotonic() - t0) * 1000.0
        assert gr.returncode == 0, f"scale_1000: GPU failed: {gr.stderr}"
        rc_gpu = run_cmd([str(d / "g_bin")], d).returncode
        assert rc_gpu == 221, f"scale_1000: GPU rc={rc_gpu} != 221"
        print(f"PASS scale_1000 (1000 derive targets compiled in {dt:.1f} ms, GPU rc={rc_gpu})")
        ok += 1

    print(f"\nderiver_oracle: {ok}/{total} passed")


if __name__ == "__main__":
    main()
