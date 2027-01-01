"""Compare division and remainder code generation with a reference compiler."""
import argparse
from pathlib import Path
import subprocess
import tempfile

from quote_oracle import STUB_META


def programs():
    # Keep operands concrete, including the unsuffixed 3 in the remainder block.
    forms = [
        ("sum", "u64", "12", "2", "a / (b + 1)", "4"),
        ("neg", "i64", "12", "-3", "a / -b", "4"),
        ("inv", "u64", "12", "18446744073709551612", "a / ~b", "4"),
        ("block", "u64", "14", "2", "a % { let k = 3; k }", "2"),
        ("hex", "u64", "64", "2", "a / 0x10", "4"),
        ("float", "f64", "2.0", "2.0", "a / 0.5", "4.0"),
    ]
    for name, ty, left, right, expr, result in forms:
        params = f"const b: {ty} = {right}\n"
        decl = f"let a: {ty} = {left}"
        test = f"({expr}) == {result}"
        predicate = test.replace("a ", "self ", 1)
        yield name + "_plain", params + f"""pub fn main() -> u8 {{
    {decl}
    if {test} {{ 42 }} else {{ 1 }}
}}
"""
        yield name + "_const", params + f"""const a: {ty} = {left}
const answer: {ty} = {expr}
pub fn main() -> u8 {{ if answer == {result} {{ 42 }} else {{ 1 }} }}
"""
        # Splice the comparison so unsupported template syntax still exercises
        # the arithmetic and the builder receives its result.
        yield name + "_quote", STUB_META + f"""fn make(mut b: std.meta.Builder, a: {ty}, divisor: {ty}) -> std.meta.Expr {{
    quote {{ $({test.replace('b', 'divisor')}) }}
}}
pub fn main() -> u8 {{
    let builder = std.meta.Builder {{ acc: 0 }}
    let e = make(mut builder, {left}, {right})
    if builder.acc == 4 {{ 42 }} else {{ 1 }}
}}
"""
        yield name + "_guard", params + f"""pub fn main() -> u8 {{
    {decl}
    match 1u64 {{ 1 if {test} => 42, _ => 1 }}
}}
"""
        yield name + "_refined", params + f"""type Valid = {ty} where {predicate}
pub fn main() -> u8 {{ if Valid.check({left}) is .Some(_) {{ 42 }} else {{ 1 }} }}
"""


def compare(root, binaries):
    cases = list(programs())
    assert len(cases) == 30
    for name, source in cases:
        (root / (name + ".blood")).write_text(source)
    results = []
    for index, binary in enumerate(binaries):
        requests = ''.join(f"{root}/{name}.{index}\t{root}/{name}.blood\n" for name, _ in cases)
        proc = subprocess.run([binary, "--server"], input=requests, text=True,
                              stdout=subprocess.PIPE, check=True, timeout=180)
        rows = proc.stdout.splitlines()
        if len(rows) != len(cases):
            raise RuntimeError(f"{binary} returned {len(rows)} responses")
        results.append(rows)
    failed = 0
    for (name, _), old, new in zip(cases, *results):
        files = [root / f"{name}.{i}" for i in range(2)]
        if (old, new) != ("0", "0"):
            print(name, "compiler responses", old, new)
        elif files[0].read_bytes() != files[1].read_bytes():
            print(name, "different ELFs")
        elif subprocess.run([files[1]], timeout=5).returncode != 42:
            print(name, "unexpected value")
        else:
            continue
        failed += 1
    print(f"{len(cases)-failed}/{len(cases)} identical ELFs returning 42")
    return int(bool(failed))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--parent", required=True, type=Path)
    parser.add_argument("--gpu", required=True, type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir="build") as tmp:
        raise SystemExit(compare(Path(tmp).resolve(), [args.parent.resolve(), args.gpu.resolve()]))
