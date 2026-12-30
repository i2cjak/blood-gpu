"""Differential checks with unmodified definitions extracted from std/vec.blood.

Run via bench/gpu.sh check python3 tests/vec_source.py --gpu build/blood-gpu
"""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

CASES = {
    "index": """
        let v: std.Vec<u64> = [5, 2, 8, 1, 4, 3]
        (v[1] + v[4] * 10).to_u8()
    """,
    "write": """
        let v: std.Vec<u8> = [3, 4, 5]
        v[1] = 12
        v[0] + v[1] + v[2]
    """,
    "iterate": """
        let v: std.Vec<u64> = [4, 8, 16]
        let sum: u64 = 0
        for item in v { sum += item }
        sum.to_u8()
    """,
    "bounds": """
        let v: std.Vec<u8> = [8, 9]
        v[2]
    """,
    "growth": """
        let v: std.Vec<u64> = [11, 12]
        v.push(19)
        v.push(27)
        v.truncate(3)
        (v.len() + v[2]).to_u8()
    """,
    "empty": """
        let v: std.Vec<u64> = []
        v.push(42)
        v[0].to_u8()
    """,
}


def definitions(with_methods):
    lines = (ROOT / "ref/blood/std/vec.blood").read_text().splitlines()
    parts = ["namespace std;"]
    for prefix in ["pub struct std.Vec<"] + ([
        "pub fn std.buf.push<", "pub fn std.buf.len<", "pub fn std.buf.truncate<",
        "pub fn std.Vec.push<", "pub fn std.Vec.len<", "pub fn std.Vec.truncate<",
    ] if with_methods else []):
        start = next(i for i, line in enumerate(lines) if line.startswith(prefix))
        end = lines.index("}", start) if lines[start].endswith("{") else start
        parts.append("\n".join(lines[start:end + 1]))
    return "\n".join(parts) + "\n"


def execute(binary, folder):
    run = subprocess.run([binary], cwd=folder, capture_output=True, timeout=4)
    trap = V.TRAP_RE.search(run.stderr)
    return run.returncode, run.stdout, trap.group(1) if trap else run.stderr


def main():
    ap = argparse.ArgumentParser()
    mode = ap.add_mutually_exclusive_group(required=True)
    mode.add_argument("--gpu", type=Path)
    mode.add_argument("--oracle-only", action="store_true")
    args = ap.parse_args()
    errors = 0
    for label, body in CASES.items():
        with tempfile.TemporaryDirectory(dir=ROOT / "build") as work:
            folder = Path(work)
            app = "pub fn main() -> u8 {\n" + body + "}\n"
            files = V.package(folder, {"main.blood": app.encode()})
            expected = None
            for backend in ("dev", "release"):
                p = V.run(V.oracle(mode=backend), folder, check=False)
                if p.returncode:
                    print(label, backend, (p.stdout + p.stderr).decode(errors="replace")[:600])
                    errors += 1
                    break
                result = execute(folder / ("cpu_" + backend), folder)
                if expected is not None and expected != result:
                    raise RuntimeError((label, expected, result))
                expected = result
            else:
                if args.gpu:
                    vec = folder / "vec.blood"
                    vec.write_text(definitions(label in ("growth", "empty")))
                    p = subprocess.run([args.gpu.resolve(), "gpu", *files, vec], cwd=folder,
                                       capture_output=True, timeout=30)
                    if p.returncode:
                        print(label, "GPU rejected", p.stderr.decode(errors="replace"))
                        errors += 1
                        continue
                    result = execute(folder / "gpu", folder)
                    if result != expected:
                        print(label, expected, result)
                        errors += 1
                        continue
                print(label, expected)
    return int(bool(errors))


if __name__ == "__main__":
    sys.exit(main())
