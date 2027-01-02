"""Tests for @deriver VM fail/try/catch, Refuse text, resource limits, and round determinism."""
import argparse, hashlib, os, re, subprocess, sys, tempfile, time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tests"))
import deriver_oracle as DO

# The limit of one derive, as the source has it.
STEPS = re.search(r"DeriveMaxSteps=(\d+)", (Path(__file__).resolve().parent.parent / "src/derive_task.cuh").read_text())[1]


def compile_and_run(gpu, src, expect_ok=True, expect_rc=None, expect_substr=None):
    with tempfile.TemporaryDirectory() as td:
        p = os.path.join(td, "main.blood")
        out = os.path.join(td, "bin")
        open(p, "w").write(src)
        t0 = time.perf_counter()
        # A derive that fails is refused when it is used, or by a check.
        r = subprocess.run([str(gpu), out if expect_ok else "--check", p], capture_output=True, text=True, timeout=60)
        ms = (time.perf_counter() - t0) * 1000.0
        if expect_ok:
            assert r.returncode == 0, f"expected OK, got rc={r.returncode}: {r.stderr}"
            rr = subprocess.run([out], capture_output=True, text=True, timeout=10)
            if expect_rc is not None:
                assert rr.returncode == expect_rc, f"expected run rc={expect_rc}, got {rr.returncode}"
            h = hashlib.sha256(open(out, "rb").read()).hexdigest()
            return ms, rr.returncode, h
        assert r.returncode != 0, "expected REJECT, got OK"
        if expect_substr:
            for sub in (expect_substr if isinstance(expect_substr, list) else [expect_substr]):
                assert sub in r.stderr, f"missing {sub!r} in stderr: {r.stderr!r}"
        return ms, r.returncode, r.stderr.strip()


FAIL_CATCH_OK = DO.STD_META_STUB + """
namespace app;
struct Bad { code: u64 }
fn check_val(n: u64) -> u64 fails { Bad } {
    if n == 0 { fail Bad { code: 42 } }
    n
}
fn derive_try_ok(s: std.meta.Schema) -> std.meta.DerivePlan {
    let b = std.meta.builder(s)
    let v = try { check_val(0)? } catch { Bad { code } => code }
    let e = std.meta.u64_lit(mut b, v)
    std.meta.emit_one(b, "val", std.meta.OverflowMode.Default, e)
}
@deriver(derive_try_ok)
trait TryOk { fn val(x: Self) -> u64; }
@derive(TryOk)
struct S { x: u64 }
pub fn main() -> u8 { TryOk.val(S { x: 1 }).to_u8() }
"""

FAIL_REFUSE_TEXT = DO.STD_META_STUB + """
namespace app;
struct Bad { msg: str }
fn check_bad() -> u64 fails { Bad } {
    fail Bad { msg: "bad field value" }
}
fn derive_try_refuse(s: std.meta.Schema) -> std.meta.DerivePlan {
    try {
        let _v = check_bad()?
        std.meta.DerivePlan.Refuse { field: "never", reason: "never" }
    } catch {
        Bad { msg } => std.meta.DerivePlan.Refuse { field: "alpha", reason: msg },
    }
}
@deriver(derive_try_refuse)
trait TryRefuse { fn val(x: Self) -> u64; }
@derive(TryRefuse)
struct Widget { x: u64 }
pub fn main() -> u8 { 0 }
"""


def make_step_prog(iters, budget=None):
    battr = f"@budget(max_steps: {budget})\n" if budget else ""
    return DO.STD_META_STUB + f"""
namespace app;
{battr}fn derive_steps(s: std.meta.Schema) -> std.meta.DerivePlan {{
    let b = std.meta.builder(s)
    let i: u64 = 0
    while i < {iters} {{ i = i + 1 }}
    let e = std.meta.u64_lit(mut b, 42)
    std.meta.emit_one(b, "val", std.meta.OverflowMode.Default, e)
}}
@deriver(derive_steps)
trait StepTr {{ fn val(x: Self) -> u64; }}
@derive(StepTr)
struct S {{ x: u64 }}
pub fn main() -> u8 {{ StepTr.val(S {{ x: 1 }}).to_u8() }}
"""


def make_depth_prog(rec_n):
    return DO.STD_META_STUB + f"""
namespace app;
fn rec(n: u64) -> u64 {{ if n == 0 {{ 42 }} else {{ rec(n - 1) }} }}
fn derive_depth(s: std.meta.Schema) -> std.meta.DerivePlan {{
    let b = std.meta.builder(s)
    let v = rec({rec_n})
    let e = std.meta.u64_lit(mut b, v)
    std.meta.emit_one(b, "val", std.meta.OverflowMode.Default, e)
}}
@deriver(derive_depth)
trait DepthTr {{ fn val(x: Self) -> u64; }}
@derive(DepthTr)
struct S {{ x: u64 }}
pub fn main() -> u8 {{ DepthTr.val(S {{ x: 1 }}).to_u8() }}
"""


def make_heap_prog(rounds):
    return DO.STD_META_STUB + f"""
namespace app;
fn derive_heap(s: std.meta.Schema) -> std.meta.DerivePlan {{
    let b = std.meta.builder(s)
    let buf: str = "12345678"
    let i: u64 = 0
    while i < {rounds} {{
        buf = "${{buf}}${{buf}}"
        i = i + 1
    }}
    let e = std.meta.u64_lit(mut b, 42)
    std.meta.emit_one(b, "val", std.meta.OverflowMode.Default, e)
}}
@deriver(derive_heap)
trait HeapTr {{ fn val(x: Self) -> u64; }}
@derive(HeapTr)
struct S {{ x: u64 }}
pub fn main() -> u8 {{ HeapTr.val(S {{ x: 1 }}).to_u8() }}
"""


def make_emit_depth_prog(depth_n):
    return DO.STD_META_STUB + f"""
namespace app;
fn derive_emit_depth(s: std.meta.Schema) -> std.meta.DerivePlan {{
    let b = std.meta.builder(s)
    let cur = std.meta.u64_lit(mut b, 42)
    let pat = std.meta.Pat {{ id: std.buf.len(b.pats) }}
    std.buf.push(mut b.pats, move std.meta.PatNode.Wild)
    let scr = std.meta.param(mut b, 0u32)
    let i: u64 = 0
    while i < {depth_n} {{
        let arms = std.buf.new<std.meta.MatchArm>()
        std.buf.push(mut arms, move std.meta.arm(mut b, pat, cur))
        cur = std.meta.match_expr(mut b, scr, arms)
        i = i + 1
    }}
    std.meta.emit_one(b, "val", std.meta.OverflowMode.Default, cur)
}}
@deriver(derive_emit_depth)
trait EmitDepthTr {{ fn val(x: Self) -> u64; }}
@derive(EmitDepthTr)
struct S {{ x: u64 }}
pub fn main() -> u8 {{ EmitDepthTr.val(S {{ x: 1 }}).to_u8() }}
"""


def make_n_derives(n):
    defs = "\n".join(f"@derive(std.EnumTag)\nenum E{i} {{ A{i}, B{i}, C{i} }}" for i in range(n))
    calls = " + ".join(f"std.EnumTag.tag(E{i}.C{i})" for i in range(n))
    return DO.STD_META_STUB + "\nnamespace app;\n" + defs + f"\npub fn main() -> u8 {{ ({calls} % 251).to_u8() }}\n"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", default=str(ROOT / "build" / "blood-gpu"))
    args = ap.parse_args()
    gpu = Path(args.gpu)

    ms, rc, _ = compile_and_run(gpu, FAIL_CATCH_OK, True, 42)
    print(f"PASS fail_try_catch_ok (rc={rc}, {ms:.1f} ms)")
    ms, _, err = compile_and_run(gpu, FAIL_REFUSE_TEXT, False, expect_substr="derive TryRefuse on Widget refused (alpha): bad field value")
    print(f"PASS fail_refuse_text ({ms:.1f} ms): {err}")
    ms, rc, _ = compile_and_run(gpu, make_step_prog(500, 20000), True, 42)
    print(f"PASS steps_below_budget (rc={rc}, {ms:.1f} ms)")
    ms, _, err = compile_and_run(gpu, make_step_prog(5000, 20000), False, expect_substr="derive StepTr on S exceeded step limit (20000)")
    print(f"PASS steps_above_budget ({ms:.1f} ms): {err}")
    ms, _, err = compile_and_run(gpu, make_step_prog(10000000, None), False, expect_substr=f"derive StepTr on S exceeded step limit ({STEPS})")
    print(f"PASS steps_endless_default ({ms:.1f} ms): {err}")
    ms, rc, _ = compile_and_run(gpu, make_depth_prog(30), True, 42)
    print(f"PASS call_depth_30 (rc={rc}, {ms:.1f} ms)")
    ms, _, err = compile_and_run(gpu, make_depth_prog(70), False, expect_substr="derive DepthTr on S exceeded call depth limit (64)")
    print(f"PASS call_depth_70 ({ms:.1f} ms): {err}")
    ms, rc, _ = compile_and_run(gpu, make_heap_prog(17), True, 42)
    print(f"PASS heap_below_4mb (rc={rc}, {ms:.1f} ms)")
    ms, _, err = compile_and_run(gpu, make_heap_prog(19), False, expect_substr="derive HeapTr on S exceeded heap limit (4194304)")
    print(f"PASS heap_above_4mb ({ms:.1f} ms): {err}")
    ms, rc, _ = compile_and_run(gpu, make_emit_depth_prog(31), True, 42)
    print(f"PASS emit_depth_at_bound_32 (rc={rc}, {ms:.1f} ms)")
    ms, _, err = compile_and_run(gpu, make_emit_depth_prog(400), False, expect_substr="derive EmitDepthTr on S wrote code that is too large or nested too deep")
    print(f"PASS emit_depth_400 ({ms:.1f} ms): {err}")

    for n in [1, 16, 100]:
        ms, rc, h = compile_and_run(gpu, make_n_derives(n), True, (2 * n) % 251)
        print(f"PASS derives_n={n:3d}: rc={rc}, compile={ms:.1f} ms, vm_heap={min(n, 16) * 4} MiB, sha256={h[:16]}")

    src100 = make_n_derives(100)
    hashes = set()
    with tempfile.TemporaryDirectory() as td:
        p = os.path.join(td, "s100.blood")
        open(p, "w").write(src100)
        for k in range(20):
            out = os.path.join(td, f"b{k}")
            r = subprocess.run([str(gpu), out, p], capture_output=True, text=True, timeout=60)
            assert r.returncode == 0, r.stderr
            hashes.add(hashlib.sha256(open(out, "rb").read()).hexdigest())
    assert len(hashes) == 1, f"expected 1 hash, got {len(hashes)}"
    print(f"PASS 20_fresh_servers_100_derives: 20/20 byte-identical sha256={next(iter(hashes))[:16]}")

    # 100 endless derives: stops after first round (<= 100 ms per slice launch), deterministic first-error E0
    endless_defs = "\n".join(f"@derive(Spin100)\nstruct E{i} {{ x: u64 }}" for i in range(100))
    endless100 = DO.STD_META_STUB + """
namespace app;
fn derive_spin100(s: std.meta.Schema) -> std.meta.DerivePlan {
    let i: u64 = 0
    while true { i = i + 1 }
    std.meta.DerivePlan.Refuse { field: "", reason: "unreachable" }
}
@deriver(derive_spin100)
trait Spin100 { fn val(x: Self) -> u64; }
""" + endless_defs + "\npub fn main() -> u8 { 0 }\n"
    ms, _, err = compile_and_run(gpu, endless100, False, expect_substr=f"derive Spin100 on E0 exceeded step limit ({STEPS})")
    print(f"PASS 100_endless_derives_stops_round1 ({ms:.1f} ms): {err}")


if __name__ == "__main__":
    main()
