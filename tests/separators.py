"""Items, operations and statements joined by a space, a new line and `;`. Blood and blood-gpu must agree on each.

Run: bench/gpu.sh check python3 tests/separators.py [--gpu BIN]
Every first part is valid Blood when a new line follows, and the test fails if one is not.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess as sp
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V  # noqa: E402

ITEMS = {
    "fn": "fn a() -> u64 { 1 }",
    "struct": "struct S { x: u64 }",
    "enum": "enum E { A, B }",
    "const": "const C: u64 = 1",
    "priv const": "priv const P: u64 = 2",
    "refined type": "type T = u64 where self <= 9",
    "trait": "trait Q { fn q(a: Self) -> u64 }",
    "impl": "struct W { x: u64 } trait Q { fn q(a: Self) -> u64 } impl Q for W { fn q(a: W) -> u64 { a.x } }",
    "method": "struct K { x: u64 } fn K.g(k: K) -> u64 { k.x }",
    "service": "service B { fn o(x: u64) -> u64; }",
    "layer": "service B { fn o(x: u64) -> u64; } layer L: B { fn o(x: u64) -> u64 { x } }",
    "attribute": "@derive(Eq) struct D { x: u64 }",
    "test": 'test "t" { }',
}
NEXT_ITEMS = {
    "fn": "fn zz() -> u64 { 2 }",
    "const": "const ZZ: u64 = 3",
    "struct": "struct ZZ { y: u64 }",
    "attribute": "@inline fn zz() -> u64 { 2 }",
}
STATEMENTS = {
    "typed let": "let a: u64 = 1",
    "let": "let a = 1u64",
    "assign": "z = 2",
    "add": "z += 1",
    "call": "h(1)",
    "if": "if z > 0 { z = 1 }",
    "while": "while z > 9 { z = 1 }",
    "for": "for i in 0..2 { z += i }",
    "block": "{ z = 1 }",
    "match": "match z { 0 => {}, _ => {} }",
    "defer": "defer h(2)",
    "assert": "assert(z >= 0)",
}
NEXT_STATEMENTS = {"let": "let q: u64 = 5\n    z.to_u8()", "assign": "z = 4\n    z.to_u8()", "call": "h(3)\n    z.to_u8()", "result": "z.to_u8()"}
# Operations of a service or trait; {} is the type of the parameter.
OPERATIONS = {"operation": "fn a(a: {}) -> u64", "operation with body": "fn a(a: {}) -> u64 {{ 1 }}"}
NEXT_OPERATIONS = {"fn": "fn b(a: {}) -> u64", "priv fn": "priv fn b(a: {}) -> u64", "end": ""}
# Programs that Blood accepts and blood-gpu still refuses. One that starts to pass fails the test, so it gets removed here.
KNOWN = {"service operation, new line, priv fn", "trait operation, new line, priv fn"}
# tests/gaps/accept/trait_default_method.blood: an operation of a trait cannot have a body yet.
KNOWN |= {f"trait operation with body, {join}, {then}" for join in ("space", "new line") for then in NEXT_OPERATIONS}
JOINS = {"space": " ", "new line": "\n", "semicolon": "; "}


def programs():
    for first, a in ITEMS.items():
        for then, b in NEXT_ITEMS.items():
            for join, c in JOINS.items():
                yield f"{first}, {join}, {then}", join, f"{a}{c}{b}\npub fn main() -> u8 {{ 3 }}\n"
    for kind, parameter in {"service": "u64", "trait": "Self"}.items():
        for first, a in OPERATIONS.items():
            for then, b in NEXT_OPERATIONS.items():
                for join, c in JOINS.items():
                    yield (f"{kind} {first}, {join}, {then}", join,
                           f"{kind} Z {{ {a.format(parameter)}{c}{b.format(parameter)} }}\npub fn main() -> u8 {{ 3 }}\n")
    for first, a in STATEMENTS.items():
        for then, b in NEXT_STATEMENTS.items():
            for join, c in JOINS.items():
                yield (f"{first} statement, {join}, {then}", join,
                       f"fn h(x: u64) {{ }}\npub fn main() -> u8 {{\n    let z: u64 = 1\n    {a}{c}{b}\n}}\n")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--gpu", type=Path, default=V.BUILD / "blood-gpu")
    binary = ap.parse_args().gpu.resolve()
    cases, bad, known = list(programs()), [], 0
    with tempfile.TemporaryDirectory(dir=V.BUILD) as work:
        files = []
        for i, (_, _, source) in enumerate(cases):
            folder = Path(work).resolve() / str(i)
            folder.mkdir()
            files += V.package(folder, {"main.blood": source.encode()})
        with ThreadPoolExecutor(8) as pool:
            blood = list(pool.map(lambda f: V.run(V.oracle(), f.parent, False), files))
        requests = "".join(f"{f.parent}/gpu\t{f}\n" for f in files)
        ours = sp.run([str(binary), "--server"], input=requests, capture_output=True, text=True, timeout=120).stdout.split()
    if len(ours) != len(cases):
        bad.append(f"server stopped at: {cases[len(ours)][0]}")
    for (name, join, _), theirs, code in zip(cases, blood, ours):
        if theirs.returncode not in (0, 1) or code not in ("0", "1"):
            bad.append(f"{name}: failed, Blood {theirs.returncode}, blood-gpu {code}")
        elif join == "new line" and theirs.returncode:
            bad.append(f"{name}: not valid Blood, so this case tests nothing")
        elif name in KNOWN and (theirs.returncode, code) == (0, "1"):
            known += 1
        elif name in KNOWN:
            bad.append(f"{name}: no longer refused, remove it from KNOWN")
        elif (theirs.returncode == 0) != (code == "0"):
            bad.append(f"{name}: {'accepted, Blood refuses it' if code == '0' else 'refused, Blood accepts it'}")
    print("\n".join("FAIL " + b for b in bad) or f"{len(cases) - known} programs agree, {known} known to be refused")
    return bool(bad)


if __name__ == "__main__":
    sys.exit(main())
