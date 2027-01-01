"""A clone of a type with many parts works inside calls nested as deeply as BASE accepts around a small clone.

Usage: bench/gpu.sh check python3 tests/clone_depth.py BASE GPU
Each binary answers all depths in one server, so a stack overflow would also show as a lost server.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

TOP = 48
MANY = Path("tests/with_std/clone_many_parts.blood").read_text().split("fn main()")[0]
SMALL = """struct All { name: Vec<u8> }
fn whole() -> All { All { name: [110] } }
"""


def source(depth, many):
    head = MANY + 'fn whole() -> All { All { a: g0(), b: [g1()], c: .Some(g2()), name: "n" } }\n' if many else SMALL
    expr = "n + x.clone().name.len() - 1"
    for _ in range(depth):
        expr = "f(if c { n } else { " + expr + " })"
    return head + f"""fn f(p: u64) -> u64 {{ p }}
fn main() -> u8 {{
    let x = whole()
    let n = x.name.len() + 41
    let c = n == 0
    let r = {expr}
    r.to_u8()
}}
"""


def limit(binary, root, many):
    cases = []
    for n in range(1, TOP + 1):
        src = root / f"{many}_{n}.blood"
        src.write_text(source(n, many))
        out = src.with_suffix("")
        out.unlink(missing_ok=True)
        cases.append((src, out))
    requests = "".join(f"{out}\t{src}\n" for src, out in cases)
    result = subprocess.run([binary, "--std", "ref/blood/std", "--server"], input=requests, text=True,
                            capture_output=True, timeout=100)
    codes = result.stdout.split()
    assert result.returncode == 0 and len(codes) == TOP, result.stderr[-500:]
    n = codes.count("0")
    assert codes == ["0"] * n + ["1"] * (TOP - n), codes
    for src, out in cases[:n]:
        assert subprocess.run([out], timeout=5).returncode == 42, src
    return n


if __name__ == "__main__":
    base, gpu = sys.argv[1:]
    with tempfile.TemporaryDirectory(dir="build") as tmp:
        root = Path(tmp).resolve()
        before, small, many = limit(base, root, False), limit(gpu, root, False), limit(gpu, root, True)
    print(f"deepest clone: base {before}, now {small}, of many parts {many}")
    assert before > 0 and min(small, many) >= before
