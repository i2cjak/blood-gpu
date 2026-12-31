#!/usr/bin/env python3
"""bench/gpu.sh check python3 tests/clone_2000.py [--gpu build/blood-gpu] [--count 2000]

Generates and runs a live program with N distinct structs holding Vec<u64> (default 2000,
~64 MiB of clone IR scratch), calling every generated clone function, mutating every clone's
Vec, checking deep-clone isolation, and verifying output sensitivity when one leaf changes.
"""
import argparse
from pathlib import Path
import subprocess as sp
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V


def generate(n, last_val):
    lines = []
    for i in range(n):
        lines.append(f"struct S{i} {{ v: Vec<u64> }}")
        lines.append(f"fn c{i}(x: S{i}) -> S{i} {{ x.clone() }}")
    batch = 100
    nb = (n + batch - 1) // batch
    for b in range(nb):
        lo, hi = b * batch, min(n, (b + 1) * batch)
        lines.append(f"fn run_batch_{b}() -> u64 {{")
        lines.append("    let acc: u64 = 0u64;")
        for i in range(lo, hi):
            val = last_val if i == n - 1 else (1 if i == 0 else 0)
            lines.append(
                f"    {{ let v: Vec<u64> = Vec.new(); v.push({val}u64); "
                f"let s = S{i} {{ v: move v }}; let c = c{i}(s); c.v.push(99u64); "
                f"acc = acc + (try {{ s.v.get(0)? }} catch {{ std.NotFound {{}} => 0u64 }}) "
                f"+ (if s.v.len() == 1u64 && c.v.len() == 2u64 {{ 0u64 }} else {{ 100u64 }}); }}"
            )
        lines.append("    acc")
        lines.append("}")
    lines.append("pub fn main() -> u8 {")
    lines.append("    let sum: u64 = " + " + ".join(f"run_batch_{b}()" for b in range(nb)) + ";")
    lines.append("    sum.to_u8()")
    lines.append("}")
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    parser.add_argument("--count", type=int, default=2000)
    args = parser.parse_args()
    gpu = V.resolve_cli_path(args.gpu)

    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        d = Path(tmp)
        for last_val, want in ((41, 42), (42, 43)):
            src = d / f"c{args.count}_{want}.blood"
            out = d / f"c{args.count}_{want}"
            src.write_text(generate(args.count, last_val))
            r = sp.run([gpu, "--std", ROOT / "ref/blood/std", out, src], capture_output=True, text=True, timeout=120)
            if r.returncode != 0:
                sys.exit(f"compile failed ({r.returncode}) for want={want}: {r.stderr}")
            rc, stdout, stderr = V.observe(out)
            if rc != want:
                sys.exit(f"expected exit {want}, got {rc} (stdout={stdout!r}, stderr={stderr!r})")
            print(f"clone_{args.count} (want={want}): PASS (exe={out.stat().st_size} B, rc={rc})")


if __name__ == "__main__":
    main()
