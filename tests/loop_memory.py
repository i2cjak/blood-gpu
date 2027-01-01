"""Run with bench/gpu.sh check python3 tests/loop_memory.py [--gpu BIN].

A short loop that allocates runs a million times inside a loop or a call that cannot release memory
itself. The last pass of `..=hi` must release what it made, like the last pass of `..hi + 1`.
"""
import argparse
import os
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LOOP = """fn main() -> u8 {
    let last: str = ""
    let hi: u16 = 255
    let n: u64 = 0
    let k: u64 = 0
    while k < 1000000 {
        for i in RANGE { let s = "${i} is the number"
            n = n + s.len() }
        last = "x"
        k = k + 1
    }
    if n == 34000000 && last.len() == 1 { 42 } else { 1 }
}
"""
CALL = """struct Out { text: str, n: u64 }
fn step(hi: u16, mut o: Out) -> () {
    for i in RANGE { let s = "${i} is the number"
        o.n = o.n + s.len() }
    o.text = "x"
}
fn main() -> u8 {
    let o = Out { text: "", n: 0 }
    let k: u64 = 0
    while k < 1000000 { step(255, mut o)
        k = k + 1 }
    if o.n == 34000000 { 42 } else { 1 }
}
"""


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--gpu", type=Path, default=ROOT / "build/blood-gpu")
    gpu = p.parse_args().gpu.resolve()
    failed = 0
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as d:
        folder = Path(d)
        for name, text in (("loop", LOOP), ("call", CALL)):
            peak = []
            for kind, span in (("open", "254u16..hi + 1"), ("inclusive", "254u16..=hi")):
                source, exe = folder / f"{name}_{kind}.blood", folder / f"{name}_{kind}"
                source.write_text(text.replace("RANGE", span))
                subprocess.run([gpu, exe, source], check=True, timeout=120)
                pid = os.posix_spawn(exe, [exe], {})
                _, status, usage = os.wait4(pid, 0)
                assert os.waitstatus_to_exitcode(status) == 42, (name, kind, status)
                peak.append(usage.ru_maxrss / 1024)
            good = peak[1] < peak[0] + 8
            failed += not good
            print(f"{'ok  ' if good else 'FAIL'} {name}: ..hi + 1 {peak[0]:.1f} MiB, ..=hi {peak[1]:.1f} MiB")
    print(f"loop memory: {2 - failed} of 2")
    return failed


if __name__ == "__main__":
    raise SystemExit(main())
