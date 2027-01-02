"""bench/gpu.sh check python3 tests/deriver_limit.py [--gpu build/blood-gpu]
A derive that runs into the step limit: when main needs it the program is refused, with a message that names the
derive and the limit, and no output is written. An output of an earlier build stays as it was.
"""
import argparse, subprocess as sp, tempfile
from pathlib import Path
import deriver_oracle as DO
from deriver_s2 import STEPS

SPIN = DO.STD_META_STUB + """
namespace app;
fn derive_spin(s: std.meta.Schema) -> std.meta.DerivePlan {
    let i: u64 = 0
    while true { i = i + 1 }
    std.meta.DerivePlan.Refuse { field: "", reason: "unreachable" }
}
@deriver(derive_spin)
trait Spin { fn val(x: Self) -> u64; }
@derive(Spin)
struct Endless { x: u64 }
"""
USED = SPIN + "pub fn main() -> u8 { Spin.val(Endless { x: 1 }).to_u8() }\n"
UNUSED = SPIN + "pub fn main() -> u8 { 7 }\n"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", type=Path, default=Path("build/blood-gpu"))
    gpu = ap.parse_args().gpu.resolve()
    bad = 0

    def check(name, good, got):
        nonlocal bad
        bad += not good
        print("PASS" if good else "FAIL", name, "" if good else repr(got)[:400])

    with tempfile.TemporaryDirectory() as tmp:
        src, out = Path(tmp) / "main.blood", Path(tmp) / "out"
        build = lambda target: sp.run([gpu, target, src], capture_output=True, text=True, timeout=60)
        says = lambda r: r.returncode != 0 and f"derive Spin on Endless exceeded step limit ({STEPS})" in r.stderr
        src.write_text(USED)
        r = build(out)
        check("refused", says(r), (r.returncode, r.stderr))
        check("no_output", sorted(p.name for p in Path(tmp).iterdir()) == ["main.blood"], [p.name for p in Path(tmp).iterdir()])
        out.write_bytes(b"an earlier build")
        r = build(out)
        check("refused_again", says(r), (r.returncode, r.stderr))
        check("earlier_output_kept", out.read_bytes() == b"an earlier build", out.read_bytes()[:40])
        src.write_text(UNUSED)
        r = build(out)
        ran = sp.run([out], timeout=10).returncode if not r.returncode else None
        check("unused", ran == 7, (r.returncode, r.stderr, ran))
        r = build("--check")
        check("unused_check", says(r), (r.returncode, r.stderr))
    raise SystemExit(bool(bad))


if __name__ == "__main__":
    main()
