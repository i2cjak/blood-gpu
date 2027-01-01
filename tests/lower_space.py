"""Run under bench/gpu.sh check with a compiler path as the first argument."""
from pathlib import Path
import os
import subprocess as sp
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V
from full_table import SLOTS, records


def comparison(fields=16, count=1):
    # Lower::ordering loops over runs of three or more equal field types.
    # Alternate records so every comparison still emits its own operations.
    names = [f"f{i}" for i in range(fields)]
    head = ("@derive(Eq, Ord, Copy) struct P { x: u64, y: u64 }\n"
            "@derive(Eq, Ord, Copy) struct Q { x: u64, y: u64 }\n"
            "@derive(Eq, Ord, Copy) struct S { " + ", ".join(n+(": Q" if i%2 else ": P") for i,n in enumerate(names)) + " }\n")
    op, want = ("<", "false") if fields != 8 else ("==", "true")
    body = "".join(f"fn c{i}(a: S, b: S) -> bool {{ a {op} b }}\n" for i in range(count))
    app = ("pub fn main() -> u8 { let p: P = P { x: 1, y: 2 }\n"
           " let q: Q = Q { x: 1, y: 2 }\n"
           " let s: S = S { " + ", ".join(n+(": q" if i%2 else ": p") for i,n in enumerate(names)) + " }\n"
           f" if c{count-1}(s, s) == {want} {{ 7 }} else {{ 1 }} }}\n")
    return head+body+app


SMALL = "pub fn main() -> u8 { 7 }\n"
TUPLE = """pub fn main() -> u8 { let n: ((u8, u8), (u8, u8)) = ((1u8, 2u8), (1u8, 2u8))
 if n > n { 1 } else { 7 } }
"""
EXTRA = """struct Box { x: u8 }
fn eat(move a: Box) {}
fn misuse(move a: Box) -> u8 { eat(move a)
 a.x }
"""


def cases():
    eq = comparison(8)
    head, app = eq.split("pub fn main")
    yield "tuple", TUPLE, None
    yield "eq", eq, None
    yield "lt", comparison(), None
    yield "grow64", comparison(96), None
    # Signatures need a larger type table. Lowering the comparison then
    # grows twice, retaining that table size until the request finishes.
    both = records(range(40000, 40000 + SLOTS + 1)) + comparison(96)
    assert len(both) < 16 * SLOTS
    yield "both", both, None
    # A small literal also forces parser growth before resolve can run.
    short = (ROOT / "tests/language/many_defaults2.blood").read_text()
    combined = short.replace("fn main()", "fn defaults()") + both
    assert len(combined) < 16 * SLOTS
    yield "parse_type_lower", combined, None
    # Enough functions and a long main to put main on the side stream.
    yield "side", comparison(count=1500).replace("let p:", "".join(
        f"let a{i} = {i}u8\n" for i in range(64)) + "let p:"), None
    yield "rule", head + "fn checked(a: S) -> u8 requires c0(a, a) { 7 }\npub fn main" + app.split(" if ")[0] + " checked(s) }\n", None
    yield "impl", head.split("fn c0")[0] + """trait Same { fn same(a: Self, b: Self) -> bool }
impl Same for S { fn same(a: S, b: S) -> bool { a == b } }
fn call<T: Same>(a: T, b: T) -> bool { T.same(a, b) }
pub fn main""" + app.replace("c0(", "call("), None
    crowd = comparison(count=1000)
    yield "crowd", crowd, None
    yield "mixed", crowd.replace("{ 7 }", "{ bad() }") + "fn bad() -> u8 { false }\n", "type mismatch"
    yield "own", eq.replace("{ 7 }", "{ misuse(Box { x: 7 }) }") + EXTRA, "use of a moved value"
    yield "limit", comparison(count=5000), "arena or nesting limit"
    yield "small", SMALL, None


def run(gpu, folder, lib=None):
    src, exe, log = folder/"main.blood", folder/"out", folder/"log"
    options = ["--std", lib] if lib else []
    with log.open("w") as stream, sp.Popen([gpu, *options, "--server"], stdin=sp.PIPE,
            stdout=sp.PIPE, stderr=stream, text=True, env=dict(os.environ, BLOOD_ARENA_LOG="1")) as server:
        def request(text, error):
            src.write_text(text)
            start = log.stat().st_size
            print(exe, src, sep="\t", file=server.stdin, flush=True)
            reply = server.stdout.readline()
            lines = log.read_bytes()[start:].decode().splitlines()
            assert reply == ("1\n" if error else "0\n"), (reply, lines)
            if error:
                assert lines[-1].startswith(error+" at byte "), lines
            else:
                assert V.observe(exe) == (7, b"", b"")
            return tuple(lines)

        if lib:
            for program in ["pub fn main() -> u8 { grown() }", SMALL, "pub fn main() -> u8 { grown() }"]:
                request(program, None)
        else:
            for name, text, error in cases():
                repeats = 20 if name in ("crowd", "mixed", "own", "limit") else 1
                replies = {request(text, error) for _ in range(repeats)}
                assert len(replies) == 1, (name, replies)
                if name in ("grow64", "both"):
                    assert len(next(iter(replies))) == 2, replies
                if name == "parse_type_lower":
                    lines = next(iter(replies))
                    assert any(line.startswith("retry parse:") for line in lines), lines
                    assert any(line.startswith("retry lowering:") for line in lines), lines
                print(name, repeats, replies)
                assert not request(SMALL, None)
        server.stdin.close()


def library_start(gpu, folder):
    # No application requests, so every retry here belongs to loading std.
    log = folder / "library.log"
    env = dict(os.environ, BLOOD_ARENA_LOG="1", BLOOD_LIBRARY_LOG=str(log))
    load = sp.run([gpu, "--std", V.library(), "--server"], input="", text=True,
                  capture_output=True, env=env, check=True, timeout=120)
    summary = log.read_text().splitlines()[-1]
    print(summary)
    assert summary.endswith(" unusable") and int(summary.split()[-2]) <= 575, summary
    assert not any(line.startswith("retry ") for line in load.stderr.splitlines()), load.stderr


def main():
    gpu = Path(sys.argv[1]).resolve() if len(sys.argv)>1 else V.DEFAULT_GPU
    with tempfile.TemporaryDirectory(dir=ROOT/"build") as tmp:
        folder = Path(tmp)
        library_start(gpu, folder)
        run(gpu, folder)
        lib = folder/"std"
        lib.mkdir()
        (lib/"grown.blood").write_text(comparison().replace("fn main", "fn grown"))
        run(gpu, folder, lib)
        # A refused library body must not invalidate an unrelated export.
        (lib/"grown.blood").write_text(comparison(count=5000).replace("fn main", "fn exceeds") +
                                       "pub fn grown() -> u8 { 7 }\n")
        run(gpu, folder, lib)


if __name__ == "__main__":
    main()
