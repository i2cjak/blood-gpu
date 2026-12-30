"""Compare parameterized trait dispatch with both Blood backends under bench/gpu.sh time."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

PRE = ""
BASE = """trait Read<T> { fn read(r: Self) -> T }
struct Reader { x: u8 }
impl Read<u8> for Reader { fn read(r: Self) -> u8 { r.x } }
"""
BOUND = "fn get<R: Read<u8>>(r: R) -> u8 { Read.read(r) }\n"
MATCH = """trait Match<K> {
 fn enabled(p: Self) -> bool
 fn equal(p: Self, a: K, b: K) -> bool
}
@derive(Copy) struct Matcher<K> {}
impl<K: std.Eq> Match<K> for Matcher<K> {
 fn enabled(p: Self) -> bool { true }
 fn equal(p: Self, a: K, b: K) -> bool { std.Eq.eq(a, b) }
}
fn probe<K, M: Match<K>>(a: K, b: K, m: M) -> u8 {
 if Match.enabled(m) && Match.equal(m, a, b) { 42 } else { 1 }
}
"""
CASES = [
    ("reject_overload", BASE + "impl Read<u64> for Reader { fn read(r: Self) -> u64 { 10 } }\n" + BOUND, "get(Reader { x:42 })"),
    ("direct", BASE, "Read.read(Reader { x:42 })"),
    ("method", BASE, "let r = Reader { x:42 }; r.read()"),
    ("bound", BASE + BOUND, "get(Reader { x:42 })"),
    ("matcher", MATCH, "probe(1u64, 1u64, Matcher<u64> {})"),
    ("reject_argument", BASE + BOUND.replace("Read<u8>", "Read<u64>").replace("-> u8", "-> u64"), "get(Reader { x:42 }).to_u8()"),
    ("reject_impl", BASE.replace("Read<u8>", "Read<u64>") + BOUND, "get(Reader { x:42 })"),
    ("reject_missing", BASE.replace("Read<u8>", "Read") + BOUND, "get(Reader { x:42 })"),
    ("reject_excess", BASE.replace("Read<u8>", "Read<u8,u8>") + BOUND, "get(Reader { x:42 })"),
    ("reject_match", MATCH, "probe(1u64, 1u64, Matcher<u8> {})"),
]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--gpu", type=Path)
    args = parser.parse_args()
    bad = []
    for name, decl, body in CASES:
        with tempfile.TemporaryDirectory(dir=ROOT / "build") as work:
            folder = Path(work)
            src = PRE + decl + "\npub fn main() -> u8 { " + body + " }\n"
            files = V.package(folder, {"main.blood": src.encode()})
            for mode in ("dev", "release", "gpu"):
                if mode == "gpu":
                    if not args.gpu:
                        continue
                    cmd = [args.gpu.resolve(), "gpu", *files]
                else:
                    cmd = V.oracle(mode=mode)
                p = V.run(cmd, folder, check=False)
                if p.returncode == 1 and name.startswith("reject_"):
                    continue
                if not p.returncode and not name.startswith("reject_"):
                    exe = folder / ("gpu" if mode == "gpu" else "cpu_" + mode)
                    p = subprocess.run([exe], capture_output=True, timeout=4)
                    if (p.returncode, p.stdout, p.stderr) == (42, b"", b""):
                        continue
                bad.append((name, mode, p.returncode, p.stderr[:180]))
    print(len(CASES), "cases", bad or "passed")
    return int(bool(bad))


if __name__ == "__main__":
    raise SystemExit(main())
