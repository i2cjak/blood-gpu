#!/usr/bin/env python3
"""The first error of a large program doesn't depend on how many functions share a block on the GPU.

Usage: first_error.py COMPILER

Above 1,280 items the compiler packs functions loosely where their lengths differ much, and tightly where they are alike
(looseLanes() in src/compiler.cu). The same 1,400 uneven functions, with the same two errors, are compiled alone and with
3,000 equal functions behind them, so once each way. The later error lies in a short function, which is done first.
"""
import os
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ERRORS = {  # kind: (the lines, what the compiler says)
    "type": (" let z: u64 = true\n", "type mismatch"),
    "ownership": (" let v: Vec<u64> = [a]\n let w = move v\n let z = v.len()\n", "use of a moved value"),
}


def program(kind, first, second, padded):
    error = ERRORS[kind][0]
    out = []
    for i in range(1400):
        long = i % 32 == 0
        body = "".join(f" let x{k} = a * {k + 2} + b\n" for k in range(200 if long else 1))
        body += error if i == 480 and first else ""
        body += error if i == 901 and second else ""
        out.append(f"fn f{i}(a: u64, b: u64) -> u64 {{\n{body} a + b + {i} }}\n")
    out.append("pub fn main() -> u8 { 42 }\n")
    if padded:
        out += [f"fn g{i}(a: u64, b: u64) -> u64 {{\n let x0 = a * 2 + b\n x0 + {i} }}\n" for i in range(3000)]
    return "".join(out)


def message(compiler, folder, text):
    source, out = folder / "p.blood", folder / "p"
    source.write_text(text)
    out.unlink(missing_ok=True)
    run = subprocess.run([compiler, "--std", str(ROOT / "ref/blood/std"), str(out), str(source)], capture_output=True, text=True, timeout=120, cwd=folder)
    if run.returncode == 0:
        return f"exit {subprocess.run([str(out)], timeout=10).returncode}"
    return (run.stderr + run.stdout).strip().splitlines()[0]


def main():
    compiler = str(Path(sys.argv[1]).resolve())
    temp = ROOT / ".local/tmp"
    temp.mkdir(parents=True, exist_ok=True)
    os.environ.setdefault("CUDA_CACHE_PATH", str(ROOT / ".local/cuda"))
    bad = 0
    with tempfile.TemporaryDirectory(dir=temp) as name:
        for kind in ERRORS:
            seen = {}
            for what, first, second in (("both", 1, 1), ("first", 1, 0), ("second", 0, 1), ("none", 0, 0)):
                for padded in (False, True):
                    seen[what, padded] = message(compiler, Path(name), program(kind, first, second, padded))
            same = len({seen[w, p] for w in ("both", "first") for p in (False, True)}) == 1
            named = ERRORS[kind][1] in seen["both", False]
            other = seen["second", False] == seen["second", True] != seen["both", False]
            clean = seen["none", False] == seen["none", True] == "exit 42"
            bad += not (same and named and other and clean)
            print("ok  " if same and named and other and clean else "FAIL", kind, seen["both", False])
            if not (same and named and other and clean):
                print("\n".join(f"  {k}: {v}" for k, v in seen.items()))
    sys.exit(bool(bad))


if __name__ == "__main__":
    main()
