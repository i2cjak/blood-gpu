"""Compare callback failure rows with both Blood backends under bench/gpu.sh time."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

PRE = """struct Bad { n: u8 }
struct Other { n: u8 }
fn inc(x:u8) -> u8 { x+1 }
fn risky(x:u8) -> u8 fails { Bad } { if x==0 { fail Bad { n: 42 } }; x+1 }
"""
APPLY = "fn apply(x:u8, f: |u8| -> u8 fails E) -> u8 fails E { f(x)? }\n"
MIX = APPLY.replace("fails E { f(x)?", "fails { Other, E } { if x==9 { fail Other { n: 42 } }; f(x)?")
NEST = APPLY + "fn nest(x:u8,f: |u8| -> u8 fails E) -> u8 fails E { apply(x,f)? }\n"
INLINE = "@inline " + APPLY
CASES = [
    ("empty", APPLY, "apply(41, |x| x+1)"),
    ("name", APPLY, "apply(41, inc)"),
    ("named_ok", APPLY, "apply(41, risky) ?? 1"),
    ("typed", APPLY, "try { apply(0, risky)? } catch { Bad { n } => n }"),
    ("block", APPLY, "apply(0, |x| risky(x)?) ?? 42"),
    ("capture", APPLY, "let i:u8 = 42; try { apply(0, |x| { if x==0 { fail Bad { n:i } }; x })? } catch { Bad { n } => n }"),
    ("mixed", MIX, "apply(0, risky) ?? 42"),
    ("fixed", MIX, "apply(9, inc) ?? 42"),
    ("nested", NEST, "nest(0, risky) ?? 42"),
    ("implicit", APPLY.replace("fails E {", "{"), "apply(0, risky) ?? 42"),
    ("inline", INLINE, "try { apply(0, |x| risky(x)?) } catch { Bad { n } => n }"),
    ("generic", "fn apply<T>(x:T, f: |T| -> T fails E) -> T fails E { f(x)? }", "apply(41u8, |x| x+1)"),
    ("reject_empty", APPLY, "apply(41, inc)?"),
    ("reject_missing", APPLY, "apply(0, risky)"),
    ("reject_row", APPLY.replace("fails E {", "fails { Other } {"), "apply(0, risky) ?? 42"),
    ("reject_unbound", "fn apply() -> u8 fails E { 42 }", "apply()"),
    ("reject_open_catch", APPLY.replace("f(x)?", "f(x) ?? 42"), "apply(0,risky) ?? 1"),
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
