"""Exercise recursion boundaries on a single resident compiler, including recovery."""
import argparse
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V
import linear_stack


# A literal of a struct with more than 16 fields, and a catch arm with nested patterns, have the
# largest frames below the check of the stack.
TYPES = f"""struct Wide {{ {", ".join(f"f{i}: u8" for i in range(20))} }}
enum Bad {{ No(Option<Option<u8>>), Off }}
fn risky(x: u8) -> u8 fails {{ Bad }} {{ if x == 9 {{ fail Bad.No(.Some(.Some(x))) }}
 x }}
"""
DEEP = 8  # levels of a pattern whose match is proved complete by its values
TYPES += (f"fn seen() -> {'Option<' * DEEP}(bool, bool){'>' * DEEP} {{ {'.Some(' * DEEP}(true, false){')' * DEEP} }}\n"
          f"fn far() -> {'Option<' * 30}(bool, bool){'>' * 30} {{ .None }}\n")
MANY = (4, 16)  # error types of a catch


def wide(inner):
    return "Wide { " + "".join(f"f{i}: 0, " for i in range(19)) + f"f19: {inner} }}.f19"


def catch(inner):
    return f"try {{ risky(9)? }} catch {{ Bad.No(.Some(.Some(9))) => {inner}, _ => 0 }}"


def errors(n):
    """n error types, and a function r{n} that fails with any of them."""
    enums = "".join(f"enum E{n}x{i} {{ No(Option<u8>), Off }}\n" for i in range(n))
    row = ", ".join(f"E{n}x{i}" for i in range(n))
    fails = "".join(f" if x == {10 + i} {{ fail E{n}x{i}.Off }}\n" for i in range(1, n))
    return f"{enums}fn r{n}(x: u8) -> u8 fails {{ {row} }} {{ if x == 9 {{ fail E{n}x0.No(.Some(x)) }}\n{fails} x }}\n"


def catches(n):
    return lambda inner: f"try {{ r{n}(9)? }} catch {{ E{n}x0.No(.Some(9)) => {inner}, _ => 0 }}"


def match(inner):
    return f"match Bad.No(.Some(.Some(9))) {{ .No(.Some(.Some(9))) => {inner}, _ => 0 }}"


def cover(inner, levels=DEEP, value="seen()"):
    """A match that only a proof over the values of its payload shows to be complete."""
    def some(k, x):
        return ".Some(" * k + x + ")" * k
    nones = "".join(f", {some(i, '.None')} => 0" for i in range(levels))
    return (f"match {value} {{ {some(levels, '(true, false)')} => {inner}, {some(levels, '(true, true)')} => 0, "
            f"{some(levels, '(false, _)')} => 0{nones} }}")


def loop(inner):
    return f"{{ let z: u8 = 0\n for _ in 0..1 {{ z = {inner} }}\n z }}"


def nest(n, *wrap):
    code = "7"
    for _ in range(n):
        for one in wrap:
            code = one(code)
    return code


# Copies of nested types. duplicate() keeps a stack of 32 types, and each filled needs a local for
# every level of its item. The programs of the second list need --std.
COPIES = """@derive(Copy)
struct R { a: u8, b: u8 }
@derive(Copy)
struct G<T> { v: T }
fn cp<T: Copy>(x: T) -> T { x }
fn R.pick(r: R, x: u8) -> u8 { x }
fn same<T>(move x: T) -> T { x }
"""
# A value whose copy walks twelve levels of types down to a Vec.
HOLDERS = "struct H0 { v: Vec<u8>, k: u8 }\n" + "".join(f"struct H{i} {{ v: H{i-1} }}\n" for i in range(1, 11))

QUOTE_TYPES = """namespace std.meta
@derive(Copy) pub struct Def { pub id: u64 }
@derive(Copy) pub struct Expr { pub id: u64 }
pub struct CallArg { pub e: Expr }
pub struct Builder { pub acc: u64 }
pub fn quote_site(mut b: Builder, e: Expr, s: str) -> Expr { e }
pub fn uint_lit(mut b: Builder, v: u64) -> Expr { Expr { id: v } }
pub fn read_arg(e: Expr) -> CallArg { CallArg { e } }
pub fn fn_call(mut b: Builder, d: Def, args: buf<CallArg>) -> Expr { Expr { id: 7 } }
"""


def quote_calls(n):
    inner = "$f(" * n + "7" + ")" * n
    return f"let b = std.meta.Builder {{ acc: 0 }}; let f = std.meta.Def {{ id: 0 }}; quote {{ {inner} }}.id.to_u8()"


def around(n, left, core, right):
    return left * n + core + right * n


def copy_generic(n):
    return (f"let g: {around(n, 'G<', 'R', '>')} = {around(n, 'G { v: ', 'R { a: 7, b: 1 }', ' }')}\n"
            f"let h = cp(g)\nh{'.v' * n}.a")


def copy_array(n):
    return f"let g: {around(n, '[', 'u8', '; 1]')} = {around(n, '[', '7', ']')}\nlet h = cp(g)\nh{'[0]' * n}"


def filled(n, ty="u8", item="7u8", field=""):
    return (f"let g: {around(n, 'std.Vec<', ty, '>')} = {around(n, 'std.Vec.filled(1u64, ', item, ')')}\n"
            f"g{'[0]' * n}{field}")


def filled_records(n):
    return filled(n, "R", "R { a: 7, b: 1 }", ".a")


def clones(n):
    return ("let h: Vec<u8> = [7]\n" + "let g = " + "".join(f"H{i} {{ v: " for i in range(10, 0, -1))
            + "H0 { v: h, k: 7 }" + " }" * 10 + "\n" + around(n, "if true { ", f"g.clone(){'.v' * 10}.k", " } else { 0 }"))


def copies(std):
    for name, limit, body in [("filled", 17, filled), ("filled-records", 15, filled_records), ("clones", 30, clones)] if std else [
            ("copy-generic", 31, copy_generic), ("copy-array", 32, copy_array)]:
        for depth in [limit, limit + 1, 256]:
            yield f"{name}-{depth}", body(depth), depth <= limit
    yield f"recovery-{'std' if std else 'copy'}", "7", True


def long_decimal(n, width=64):
    # Force lowerData() to round at depth n, before unwinding the if expressions.
    # Both prefixes require wideBits and both discard nonzero digits.
    literal, bits = (("1.00000000000000011103", "0x3ff0000000000001") if width == 64
                     else ("1.000000059604644775390625000001", "0x3f800001"))
    value = around(n, "if true { ", f"{literal}f{width}", f" }} else {{ 0.0f{width} }}")
    return f"let x: f{width} = {value}\nif x.to_bits() == {bits}u{width} {{ 7 }} else {{ 1 }}"


# Values under a Copy bound, each made of the one before. The walk through their parts may give up, but never say that
# they are not Copy: Triple looks at its argument in three ways, so a walk that forgets what it saw takes 3**n steps.
COPY_TYPES = """@derive(Copy)
struct Mark { n: u64 }
@derive(Copy)
struct Wrap<T> { x: T, y: Option<T> }
@derive(Copy)
struct Triple<T> { x: (T, Mark), y: Option<(Mark, T)>, z: Option<(T, T, Mark)> }
fn fit<T: std.Copy>(x: T) -> u8 { 7 }
"""


def bound(n, name, fields):
    ty, text = "u64", "let w0 = 1u64\nlet q = Mark { n: 1 }\n"
    for i in range(1, n + 1):
        ty = f"{name}<{ty}>"
        text += f"let w{i}: {ty} = {name} {{ {fields.format(f'w{i - 1}')} }}\n"
    return text + f"fit(w{n})"


def probes():
    # The root block and leaf consume two levels. Each if adds expr+block.
    # Left-associative sums nest in the AST without nesting parser calls.
    for name, limit, expression in [
        ("parens", 38, lambda n: "(" * n + "7" + ")" * n),
        ("calls", 38, lambda n: "keep(" * n + "7" + ")" * n),
        ("branches", 38, lambda n: "if true { " * n + "7" + " } else { 0 }" * n),
        ("long-f64", 38, long_decimal),
        ("long-f32", 38, lambda n: long_decimal(n, 32)),
        ("sum", 62, lambda n: "7" + " + 0" * n),
        ("mixed", 26, lambda n: "if true { " * 18 + "7" + " + 0" * n + " } else { 0 }" * 18),
        ("wide", 34, lambda n: nest(n, wide)),
        ("catch", 28, lambda n: nest(n, catch)),
        ("catch-wide", 15, lambda n: nest(n, wide, catch)),
        *((f"catch{k}", 30, lambda n, k=k: nest(n, catches(k))) for k in MANY),
        ("match", 37, lambda n: nest(n, match)),
        ("cover", 14, lambda n: nest(n, cover)),
        # Too deep for the proof, below any number of blocks: always the limit, never a full stack.
        ("cover-far", -1, lambda n: "if true { " * n + cover("7", 30, "far()") + " } else { 0 }" * n),
        ("for", 18, lambda n: nest(n, loop)),
        ("generic-call", 28, lambda n: "same(" * n + "7" + ")" * n),
        ("method", 32, lambda n: "R { a: 1, b: 2 }.pick(" * n + "7" + ")" * n),
        ("quote-calls", 47, quote_calls),
        ("copy-bound", 32, lambda n: bound(n, "Wrap", "x: {}, y: .None")),
        ("copy-bound-steps", 15, lambda n: bound(n, "Triple", "x: ({}, q), y: .None, z: .None")),
    ]:
        for depth in range(0, 41, 4) if limit < 0 else [limit, limit + 1, 256]:
            yield f"{name}-{depth}", expression(depth), depth <= limit
    yield "recovery", "7", True


def check(gpu, folder, probes, types, *flags):
    # Cross the 1280-declaration dispatch threshold. Keep the deep function
    # in the first warp alongside live lanes for the packed case.
    padding = "".join(f"fn pad{i}() -> u8 {{ 0 }}\n" for i in range(1280))
    requests, cases = [], []
    for mode, suffix in [("single", ""), ("packed", padding)]:
        for label, expr, required in probes():
            out = folder / f"{mode}-{label}"
            src = out.with_suffix(".blood")
            src.write_text(f"pub fn main() -> u8 {{ {expr} }}\nfn keep(x: u8) -> u8 {{ x }}\n{types}" + suffix)
            requests.append(f"{out}\t{src}\n")
            cases.append((out, required))

    result = subprocess.run([gpu, *flags, "--server"], input="".join(requests), text=True,
                            capture_output=True, timeout=60)
    replies = result.stdout.splitlines()
    if result.returncode or len(replies) != len(cases):
        pending = cases[min(len(replies), len(cases)-1)][0].name
        sys.exit(f"stack: server exit {result.returncode}, {len(replies)}/{len(cases)} replies "
                 f"near {pending}: {result.stderr[-600:]}")
    diagnostics = iter(result.stderr.splitlines())
    rejected = 0
    for (out, required), reply in zip(cases, replies):
        if reply == "1":
            msg = next(diagnostics, "")
            if required or out.exists() or not re.fullmatch(r"arena or nesting limit at byte [0-9]+", msg):
                sys.exit(f"stack: unexpected rejection or output for {out.name}: {msg}")
            rejected += 1
            continue
        if reply != "0" or not out.is_file():
            sys.exit(f"stack: {out.name} failed to publish (reply {reply!r})")
        run = subprocess.run([out], capture_output=True, timeout=5)
        if run.returncode != 7 or run.stdout or run.stderr:
            sys.exit(f"stack: wrong result for {out.name}: {run}")
    if list(diagnostics):
        sys.exit(f"stack: unexpected diagnostics: {result.stderr[-600:]}")
    print(f"stack {' '.join(map(str, flags[:1]))}: {len(cases)} requests, {rejected} clean limit rejections, "
          "both recovery probes passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    args = parser.parse_args()
    with V.gpu_lock(True), tempfile.TemporaryDirectory(dir=V.BUILD) as temp:
        gpu = V.resolve_cli_path(args.gpu)
        # Build-mode regressions. Both Blood builds skip the unused probe
        # and return 7. Blood check separately rejects its nested move.
        # The GPU lowers even unused bodies. Keep both overflow shapes:
        # a chain past the recursion cap and a queued sibling at each step.
        overflow = [
            linear_stack.source(22, 38, 70, 38, sibling=False, leaf_depth=0),
            linear_stack.source(25, 39, 25, 39),
        ]
        chain = linear_stack.source(25, 39, 70, 39)
        overflow.extend(chain.replace(", E0)", f", {side})")
                        for side in ("Option<u64>", "Option<E0>", "(E0,u64)", "D69"))
        verdicts = linear_stack.run(gpu, Path(temp), overflow)
        if verdicts != ["ok"] * len(overflow):
            sys.exit(f"stack: overflow chain or queued sibling rejected: {verdicts}")
        print("stack: all six enum chain and sibling cases returned 7")
        check(gpu, Path(temp), lambda: [*probes(), *copies(False)], "".join([TYPES, COPIES, COPY_TYPES, *map(errors, MANY), QUOTE_TYPES]))
        check(gpu, Path(temp), lambda: copies(True), COPIES + HOLDERS, "--std", V.library())
