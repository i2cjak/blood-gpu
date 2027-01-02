"""@deriver plans in the shapes of upstream std.meta: Let chains, names, text, arms, and VM arithmetic."""
import argparse
from pathlib import Path

import deriver_oracle as DO
from deriver_s2 import ROOT, compile_and_run


def swap(text, old, new):
    assert text.count(old) == 1, old
    return text.replace(old, new)


# The node kinds and the four fields of an arm as std/meta/nodes.blood has them.
STUB = swap(DO.STD_META_STUB, "    Match { scrutinee: std.meta.Expr, arms: buf<std.meta.MatchArm> },\n", """\
    Match { scrutinee: std.meta.Expr, arms: buf<std.meta.MatchArm> },
    Local { name: str },
    Let { ty: std.meta.Ty, value: std.meta.Expr, name: str, body: std.meta.Expr },
    Block { stmts: buf<std.meta.Expr>, has_tail: bool, tail: std.meta.Expr },
    If { cond: std.meta.Expr, then_branch: std.meta.Expr, else_branch: std.meta.Expr },
    Field { field: str, base: std.meta.Expr },
    Quoted { expr: std.meta.Expr, site: str },
    Bool { value: bool },
    Str { value: str },
""")
STUB = swap(STUB, "struct std.meta.MatchArm { pat: std.meta.Pat, body: std.meta.Expr }",
            "struct std.meta.MatchArm { pat: std.meta.Pat, has_guard: bool, guard: std.meta.Expr, body: std.meta.Expr }")
STUB = swap(STUB, "    std.meta.MatchArm { pat, body }\n",
            "    let guard = std.meta.u64_lit(mut b, 7)\n    std.meta.MatchArm { pat, has_guard: false, guard, body }\n")
STUB += """
pub fn std.meta.node(mut b: std.meta.Builder, move e: std.meta.ExprNode) -> std.meta.Expr {
    let id = std.buf.len(b.exprs)
    std.buf.push(mut b.exprs, move e)
    std.meta.Expr { id }
}
"""


def prog(body, ret="u64", check="T.val(S { x: 42 }).to_u8()", helpers=""):
    return STUB + f"""
namespace app;
{helpers}
fn derive_t(s: std.meta.Schema) -> std.meta.DerivePlan {{
    let b = std.meta.builder(s)
{body}
    std.meta.emit_one(b, "val", std.meta.OverflowMode.Default, e)
}}
@deriver(derive_t)
trait T {{ fn val(x: Self) -> {ret}; }}
@derive(T)
struct S {{ x: u64 }}
pub fn main() -> u8 {{ {check} }}
"""


def text(literal):
    return prog(f"    let e = std.meta.node(mut b, move std.meta.ExprNode.Str {{ value: {literal} }})",
                ret="str", check=f"if T.val(S {{ x: 1 }}) == {literal} {{ 42 }} else {{ 1 }}")


def picks(cond):
    return prog(f"    let e = std.meta.u64_lit(mut b, if {cond} {{ 42 }} else {{ 1 }})")


def arm(guard, fields):
    push = 'std.buf.push(mut fields, move std.meta.Field { name: "x" })' if fields else ""
    return prog(f"""
    let fields = std.buf.new<std.meta.Field>()
    {push}
    let pat = std.meta.variant_bind_pat(mut b, s.target, "A", "", fields)
    let body = std.meta.u64_lit(mut b, 42)
    let guard = std.meta.u64_lit(mut b, 7)
    let arms = std.buf.new<std.meta.MatchArm>()
    std.buf.push(mut arms, move std.meta.MatchArm {{ pat, has_guard: {guard}, guard, body }})
    let x = std.meta.param(mut b, 0u32)
    let e = std.meta.match_expr(mut b, x, arms)""", check="T.val(S.A { x: 1 }).to_u8()").replace(
        "struct S { x: u64 }", "enum S { A { x: u64 } }")


OK = {
    "if_else": (prog("""
    let c = std.meta.node(mut b, move std.meta.ExprNode.Bool { value: false })
    let t = std.meta.u64_lit(mut b, 1)
    let o = std.meta.u64_lit(mut b, 42)
    let e = std.meta.node(mut b, move std.meta.ExprNode.If { cond: c, then_branch: t, else_branch: o })"""), 42),
    "block_tail": (prog("""
    let stmts = std.buf.new<std.meta.Expr>()
    std.buf.push(mut stmts, move std.meta.u64_lit(mut b, 1))
    let tail = std.meta.u64_lit(mut b, 42)
    let e = std.meta.node(mut b, move std.meta.ExprNode.Block { stmts, has_tail: true, tail })"""), 42),
    "arm_body_not_guard": (arm("false", False), 42),
    "text_plain": (text('"abc"'), 42),
    "text_empty": (text('""'), 42),
    "text_starts_b": (text('"bytes"'), 42),
    "text_starts_c": (text('"cat"'), 42),
    "text_escapes": (text(r'"a\n\"b\\n$$c\u{e9}\x41"'), 42),
    "vm_text_decoded": (picks(r'"\x41$$" == "A\u{24}"'), 42),
    "vm_text_of_numbers": (picks('"${18446744073709551615u64}/${0u64}/${0i64 - 9223372036854775807i64}" == '
                                 '"18446744073709551615/0/-9223372036854775807"'), 42),
    "vm_text_differs": (picks(r'"\\n" != "\n"'), 42),
}
REFUSED = {
    "arm_guard": (arm("true", False), "type mismatch"),  # a guard that is a number
    "slice_inside_character": (picks('"a\\u{e9}"[0..2] == "a"'), "stopped in derive_t"),
    "index_past_end": (prog("    let v = std.buf.new<u64>()\n    let e = std.meta.u64_lit(mut b, std.buf.get(v, 0))"),
                       "stopped in"),
    "variant_fields": (arm("false", True), "emitted a malformed plan"),  # the stub names fields where std has patterns
}


def edges():
    """Each operation once at the last value that fits and once one past it, for every width."""
    for bits in (8, 16, 32, 64):
        for signed in (False, True):
            t = f"{'i' if signed else 'u'}{bits}"
            top = 2 ** (bits - signed) - 1
            low = -2 ** (bits - 1) if signed else 0
            lit = lambda v: f"0{t} - {-v - 1}{t} - 1{t}" if v < 0 else f"{v}{t}"
            ops = [("+", top - 1, 1, top), ("+", top, 1, None), ("-", low + 1, 1, low), ("-", low, 1, None),
                   ("*", top // 2, 2, top // 2 * 2), ("*", top // 2 + 1, 2, None), ("/", top, 1, top), ("/", 1, 0, None),
                   ("%", top, 2, 1), ("%", 1, 0, None), ("<<", 1, bits - 1 - signed, 2 ** (bits - 1 - signed)),
                   ("<<", 1, bits, None), (">>", top, bits - 1 - signed, 1), (">>", 1, bits, None)]
            if signed:
                ops += [("/", low, -1, None), ("/", low, 1, low), ("+", low, -1, None), ("*", low, -1, None)]
            for k, (op, a, c, want) in enumerate(ops):
                yield f"{t}_{k}_{'fits' if want is not None else 'traps'}", t, op, lit(a), lit(c), want is not None and lit(want)


def edge_prog(t, op, a, c, want):
    return prog(f"    let e = std.meta.u64_lit(mut b, if f({a}, {c}) == {want or '0' + t} {{ 42 }} else {{ 1 }})",
                helpers=f"fn f(a: {t}, c: {t}) -> {t} {{ a {op} c }}")


for name, t, op, a, c, want in edges():
    if want:
        OK[name] = (edge_prog(t, op, a, c, want), 42)
    else:
        REFUSED[name] = (edge_prog(t, op, a, c, want), "shifted out of bounds" if op in ("<<", ">>") else
                         "divided by zero" if c == f"0{t}" else "overflowed an integer")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", default=str(ROOT / "build" / "blood-gpu"))
    gpu = Path(ap.parse_args().gpu)

    def one(name):
        src, want = {**OK, **REFUSED}[name]
        try:
            if name in OK:
                compile_and_run(gpu, src, True, want)
            else:
                _, _, err = compile_and_run(gpu, src, False)
                assert want in err, f"missing {want!r}: {err!r}"
            return f"PASS {name}"
        except Exception as e:
            return f"FAIL {name}: {e}"

    lines = []
    for name in [*OK, *REFUSED]:
        lines.append(one(name))
        print(lines[-1], flush=True)
    passed = sum(line.startswith("PASS") for line in lines)
    print(f"\nderiver_emit: {passed}/{len(lines)} passed")
    raise SystemExit(passed < len(lines))


if __name__ == "__main__":
    main()
