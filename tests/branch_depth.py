"""Compare nested calls with a choice at each level on two compiler binaries."""
from pathlib import Path
import argparse
import subprocess
import tempfile


def source(depth, generic):
    fn = "fn f<T: Copy>(p: T) -> T { p }" if generic else "fn f(p: P) -> P { p }"
    expr = "p"
    for _ in range(depth):
        expr = "f(if c { p } else { " + expr + " })"
    return f"""@derive(Copy)
struct P {{ x: u64 }}
{fn}
fn main() -> u8 {{
    let p = P {{ x: 42 }}
    let c = p.x == 0
    let r = {expr}
    r.x.to_u8()
}}
"""


def run(binary, cases, std):
    for _, out in cases:
        out.unlink(missing_ok=True)
    requests = "".join(f"{out}\t{src}\n" for src, out in cases)
    cmd = [binary, *(["--std", "ref/blood/std"] if std else []), "--server"]
    result = subprocess.run(cmd, input=requests, text=True, capture_output=True, timeout=150)
    codes = result.stdout.split()
    assert result.returncode == 0 and len(codes) == len(cases), result.stderr
    for (src, out), code in zip(cases, codes):
        if code == "0":
            p = subprocess.run([out], capture_output=True, timeout=5)
            assert (p.returncode, p.stdout, p.stderr) == (42, b"", b""), (src, p)
        else:
            assert code == "1" and not out.exists(), (src, code, result.stderr)
    return codes


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base")
    parser.add_argument("gpu")
    args = parser.parse_args()
    top, lower = 48, []
    with tempfile.TemporaryDirectory(dir="build") as tmp:
        root = Path(tmp).resolve()
        cases = []
        for kind in ("plain", "generic"):
            for n in range(1, top + 1):
                src = root / f"{kind}_{n}.blood"
                src.write_text(source(n, kind == "generic"))
                cases.append((src, src.with_suffix("")))
        for std in (False, True):
            before, after = (run(binary, cases, std) for binary in (args.base, args.gpu))
            for i, kind in enumerate(("plain", "generic")):
                limits = []
                for results in (before, after):
                    codes = results[i * top:(i + 1) * top]
                    limit = codes.count("0")
                    assert codes == ["0"] * limit + ["1"] * (top - limit), (kind, codes)
                    assert 0 < limit < top, (std, kind, limit)
                    limits.append(limit)
                print("std" if std else "no std", kind, *limits, flush=True)
                if limits[1] < limits[0]:
                    lower.append(("std" if std else "no std", kind, *limits))
    assert not lower, lower  # after all rows, so that one does not hide the others


if __name__ == "__main__":
    main()
