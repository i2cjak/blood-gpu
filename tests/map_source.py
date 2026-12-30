"""Differential checks against the resident, unmodified upstream Map library."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

CASES = {
    "empty": """let m = std.Map.new<u64, u8>()
        if m.is_empty() && m.len() == 0 { 42 } else { 1 }""",
    "reserve": """let m = std.Map.with_capacity<u64, u8>(40)
        if m.capacity() >= 40 { 42 } else { 2 }""",
    "insert": """let m = std.Map.new<u64, u8>()
        m.insert(7, 42)
        m.get(7) ?? 3""",
    "overwrite": """let m = std.Map.new<u64, u8>()
        m.insert(7, 1)
        m.insert(7, 42)
        if m.len() != 1 || m.contains(3) { return 4 }
        m.get(7) ?? 5""",
    "rehash": """let m = std.Map.new<u64, u64>()
        for i in 0..96u64 { m.insert(i, 2*i) }
        for i in 0..96u64 { if (m.get(i) ?? 999) != 2*i { return 6 } }
        (m.get(21) ?? 7).to_u8()""",
    "string": """let m = std.Map.new<str, u8>()
        m.insert("red", 7)
        m.insert("blue", 42)
        m.get("blue") ?? 8""",
}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--gpu", type=Path, required=True)
    opts = parser.parse_args()
    failed = []
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as work:
        root = Path(work)
        for name, body in CASES.items():
            folder = root / name
            folder.mkdir()
            source = "pub fn main() -> u8 {\n" + body + "\n}\n"
            V.package(folder, {"main.blood": source.encode()})
            for mode in ("dev", "release"):
                V.run(V.oracle(mode=mode), folder)
                p = subprocess.run([folder / ("cpu_" + mode)], capture_output=True, timeout=5)
                if (p.returncode, p.stdout, p.stderr) != (42, b"", b""):
                    raise RuntimeError((name, mode, p))
        with subprocess.Popen([opts.gpu.resolve(), "--std", ROOT / "ref/blood/std", "--server"],
                              text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as server:
            for name in CASES:
                folder = root / name
                out = folder / "gpu"
                print(out, folder / "main.blood", sep="\t", file=server.stdin, flush=True)
                reply = server.stdout.readline().strip()
                if reply != "0":
                    print(name, "compile failure", reply, flush=True)
                    failed.append(name)
                    continue
                p = subprocess.run([out], capture_output=True, timeout=5)
                print(name, p.returncode, p.stderr, flush=True)
                if (p.returncode, p.stdout, p.stderr) != (42, b"", b""):
                    failed.append(name)
            server.stdin.close()
            if server.wait(timeout=10):
                raise RuntimeError("GPU compiler server failed")
    return int(bool(failed))


if __name__ == "__main__":
    raise SystemExit(main())
