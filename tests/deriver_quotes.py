"""bench/gpu.sh check python3 tests/deriver_quotes.py [--gpu build/blood-gpu] [--blood-only]
Every form of quote { .. } that a deriver may write, with upstream's own std.meta.
Built by Blood --dev and --release and by the GPU with --std; the results must be equal.
"""
import deriver_real as real


def value(body, extra="", fields="x: u64, y: u64", init="x: 40, y: 2", ret="u64", check="T.val(S { INIT }).to_u8()"):
    """A trait with one function, whose body is the quote e."""
    return f"""{extra}
fn derive_t(s: std.meta.Schema) -> std.meta.DerivePlan {{
    let b = std.meta.builder(s)
    let p = std.meta.param(mut b, 0u32)
    let u = std.meta.u64_ty(mut b)
{body}
    std.meta.emit_one(b, "val", std.meta.OverflowMode.Default, e)
}}
@deriver(derive_t)
trait T {{ fn val(x: Self) -> {ret}; }}
@derive(T)
struct S {{ {fields} }}
pub fn main() -> u8 {{ {check.replace("INIT", init)} }}
"""


HELPERS = """
fn twice(n: u64) -> u64 { n * 2 }
fn bump(mut n: u64) { n = n + 1 }
struct Pair { left: u64, right: u64 }
enum Shape { Dot, Box { side: u64 }, Two(u64, u64) }
struct Bad { at: u64 }
fn must(n: u64) -> u64 fails { Bad } {
    if n > 100 { fail Bad { at: n } }
    n
}
"""


def quoted(text, before=""):
    return value(f"{before}\n    let e = quote {{ {text} }}", HELPERS)


PROGRAMS = {
    "let_typed": quoted("let sum: $(u) = $p.x + $p.y; sum"),
    "let_untyped": quoted("let sum = $p.x + $p.y\n        sum"),
    "let_written_type": quoted("let sum: u64 = $p.x + $p.y; sum"),
    "precedence": quoted("$a * $c", "    let a = quote { $p.x + $p.y }\n    let c = quote { 1 }"),
    "operand_of_method": quoted("$a.to_u8().to_u64()", "    let a = quote { $p.x + $p.y }"),
    "loop_state": quoted("loop (i: u64 = 0, sum: u64 = 0) { if i < $p.x { continue(i + 1, sum + 1) } else { break sum + $p.y } }"),
    "while_loop": quoted("let n: u64 = 0; while n < $p.x { n = n + 1 }; n + $p.y"),
    "for_range": quoted("let n: u64 = $p.y; for i: u64 in 0..$p.x { n = n + 1 }; n"),
    "own_function": quoted("twice($p.x) - $p.x + $p.y"),
    "own_function_mut": quoted("let n: u64 = $p.x; bump(mut n); bump(mut n); n"),
    "own_struct": quoted("let w: Pair = Pair { left: $p.x, right: $p.y }; w.left + w.right"),
    "own_enum_match": quoted("let it: Shape = Shape.Box { side: $p.x }; match it { Shape.Dot => 0, Shape.Box { side } => side + $p.y, Shape.Two(a, c) => a + c }"),
    "own_enum_tuple": quoted("match Shape.Two($p.x, $p.y) { Shape.Dot => 0, Shape.Box { side: n } => n, Shape.Two(a, c) => a + c }"),
    "option_match": quoted("let got: std.Option<u64> = std.Option.Some { value: $p.x }; match got { std.Option.Some { value: v } => v + $p.y, std.Option.None => 0 }"),
    "option_is_plain": quoted("let got: std.Option<u64> = std.Option.None; if got is std.Option.None { $p.x + $p.y } else { 0 }"),
    "option_is": quoted("let got: std.Option<u64> = std.Option.Some { value: $p.x }; if got is std.Option.Some { value: v } { v + $p.y } else { 0 }"),
    "try_catch": quoted("try { must($p.x)? + $p.y } catch { bad => bad.at }"),
    "try_catch_hit": quoted("try { must($p.x + 100)? } catch { Bad { at } => at - 98 }"),
    "method_on_local": quoted("let t: str = \"ab\"; t.len() + $p.x"),
    "negation": quoted("if !($p.x == 0) && -3i64 < 0i64 { $p.x + $p.y } else { 1 }"),
    "text": quoted('let t: str = "a \\"b\\" $$ c\\n"; if t == "a \\"b\\" $$ c\\n" { 42 } else { 1 }'),
    "text_with_hole": quoted('let t: str = "a \\"b\\" $$ ${$p.x}"; if t == "a \\"b\\" $$ 40" { 42 } else { t.len() }'),
    "for_list": quoted("let all: std.Vec<u64> = [$p.x, $p.y]; let n: u64 = 0; for v: u64 in all { n = n + v }; n"),
    "for_untyped": quoted("let all: std.Vec<u64> = [$p.x, $p.y]; let n: u64 = 0; for v in all { n = n + v }; n"),
    "list_splice": quoted("let all: std.Vec<u64> = [..$items]; all[0] + all[1]", "    let items: std.Vec<std.meta.Expr> = [quote { $p.x }, quote { $p.y }]"),
    "empty_list_splice": quoted("let all: std.Vec<u64> = [..$items]; if all == [] { 42 } else { 1 }", "    let items: std.Vec<std.meta.Expr> = []"),
    "statements_splice": quoted("let n: u64 = $p.x; ..$more; n", "    let more: std.Vec<std.meta.Expr> = []"),
    "arguments_splice": quoted("$d(..$args)", "    let args: std.Vec<std.meta.CallArg> = [std.meta.read_arg(quote { 21 })]\n    let d = s.uses[0]")
        .replace("@deriver(derive_t)", "@deriver(derive_t, uses: [twice])"),
    "record_splice": value("""    let inits: std.Vec<std.meta.FieldInit> = [std.meta.FieldInit { name: "y", value: quote { $p.x } }, std.meta.FieldInit { name: "x", value: quote { $p.y } }]
    let target = s.target
    let made = quote { $target { ..$inits } }
    let e = quote { let n: S = $made; n.y + n.x }"""),
    "arms_and_rest": value("""    let arms: std.Vec<std.meta.MatchArm> = []
    let i: u64 = 0
    while i < 3 {
        let at = std.meta.push_pat(mut b, std.meta.PatNode.U64 { value: i })
        arms.push(std.meta.arm(mut b, at, std.meta.u64_lit(mut b, i)))
        i = i + 1
    }
    let e = quote { match $p.x { ..$arms, _ => $p.x + $p.y } }"""),
    "hygiene_splice": quoted("let n: u64 = 1; $a + n - 1", "    let a = quote { let n: u64 = 40; n + 2 }"),
    "hygiene_outer": quoted("let n: u64 = $a; n + 2", "    let a = quote { let n: u64 = $p.x; n }"),
    "hygiene_written_name": value("""    let inner = std.meta.local(mut b, "n")
    let body = quote { let n: u64 = 1; $inner + n }
    let e = std.meta.let_expr(mut b, "n", u, quote { 41 }, body)""", HELPERS),
    "shadows_function": quoted("let twice: u64 = $p.x; twice + $p.y"),
    "assign": quoted("let n: u64 = 0; n = $p.x; n = n + $p.y; n"),
    "field_by_name": quoted("$p.$f + $p.$g", '    let f = "x"\n    let g = "y"'),
    "return_early": quoted("if $p.x == 40 { return 42 }; 0"),
    "block_value": quoted("let n: u64 = { let m: u64 = $p.x; m + 1 }; n + 1"),
    "nested_if": quoted("if $p.x == 1 { 1 } else if $p.x == 40 { if $p.y == 2 { 42 } else { 3 } } else { 2 }"),
    "tuple": quoted("let two: (u64, u64) = ($p.x, $p.y); two.0 + two.1"),
    "comment": quoted("let n: u64 = $p.x // and\n        // more\n        n + $p.y"),
    "chain_120": value("""    let e = quote { $p.x == 40 }
    let i: u64 = 0
    while i < 120 { let more = quote { $p.y == 2 }; e = quote { $e && $more }; i = i + 1 }""", ret="bool", check="if T.val(S { INIT }) { 42 } else { 1 }"),
    "unknown_name": quoted("nothing_here + $p.x"),
    "wrong_type": quoted('let n: u64 = "text"; n'),
}

if __name__ == "__main__":
    real.PROGRAMS = PROGRAMS
    real.main()
