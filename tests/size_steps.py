#!/usr/bin/env python3
"""Verify per-function sizeC caching, growing step budget, and determinism."""
import argparse
import subprocess as sp
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
STD = (ROOT / "ref" / "blood" / "std").resolve()
BUILD = ROOT / "build"


def make_alternating_prog(calls: int, num_types: int = 1) -> str:
    lines = [
        "@repr(C) struct A { x: u64 }",
        "@repr(C) struct B { x: u32 }",
        "@repr(C) struct Mid { f0: A, f1: B, f2: A, f3: B, f4: A, f5: B, f6: A, f7: B }",
        "@repr(C) struct Other { a: A, m: B }",
    ]
    for k in range(num_types):
        fields = ", ".join(f"g{j}: {'Mid' if (j + k) % 2 == 0 else 'Other'}" for j in range(16))
        lines.append(f"@repr(C) struct Top{k} {{ {fields} }}")
    lines.append("pub fn main() -> u8 {")
    lines.append("    let t: u64 = 0")
    for i in range(calls):
        lines.append(f"    t = (t + std.mem.size_of<Top{i % num_types}>()) % 1009")
    lines.append("    (t % 251).to_u8()")
    lines.append("}")
    return "\n".join(lines) + "\n"


def make_copyc_prog(calls: int) -> str:
    lines = [
        "@repr(C) struct A { x: u64 }",
        "@repr(C) struct B { x: u32 }",
        "@repr(C) struct Mid { f0: A, f1: B, f2: A, f3: B }",
        "shareable extern service C {",
        '    fn nanosleep(mut want: Mid, mut left: Mid) -> i32 = "nanosleep";',
        "}",
        "fn run(mut a: Mid, mut b: Mid) -> u8 needs { C } {",
        "    if false {",
    ]
    for _ in range(calls):
        lines.append("        let _ = C.nanosleep(mut a, mut b)")
    lines.append("    }")
    lines.append("    42")
    lines.append("}")
    lines.append("pub fn main() -> u8 {")
    lines.append("    let t1 = Mid { f0: A { x: 1 }, f1: B { x: 2 }, f2: A { x: 3 }, f3: B { x: 4 } }")
    lines.append("    let t2 = Mid { f0: A { x: 1 }, f1: B { x: 2 }, f2: A { x: 3 }, f3: B { x: 4 } }")
    lines.append("    provide { C } { run(mut t1, mut t2) }")
    lines.append("}")
    return "\n".join(lines) + "\n"


def make_s0_s3_prog(uses: int) -> str:
    lines = ["@repr(C) struct S0 { " + ", ".join(f"f{j}: u8" for j in range(16)) + " }"]
    for lv in range(1, 4):
        lines.append(f"@repr(C) struct S{lv} {{ " + ", ".join(f"f{j}: S{lv-1}" for j in range(16)) + " }")
    lines.append("pub fn main() -> u8 {")
    lines.append("    let acc: u64 = 0")
    for _ in range(uses):
        lines.append("    acc = acc + std.mem.size_of<S3>()")
    lines.append("    if acc == 6553600u64 { 42 } else { 1 }")
    lines.append("}")
    return "\n".join(lines) + "\n"


def compile_and_run(gpu: Path, src: str, wd: Path, name: str):
    f = wd / f"{name}.blood"
    out = wd / name
    f.write_text(src)
    t0 = time.monotonic()
    r = sp.run([str(gpu), "--std", str(STD), str(out), str(f)], capture_output=True, text=True, timeout=30)
    dt = (time.monotonic() - t0) * 1000.0
    if r.returncode != 0:
        return r.returncode, -1, dt, r.stderr.strip()
    rc = sp.run([str(out)], timeout=5).returncode
    return 0, rc, dt, ""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", type=Path, required=True)
    ap.add_argument("--master", type=Path, default=None)
    args = ap.parse_args()
    gpu = args.gpu.resolve()
    master = args.master.resolve() if args.master else None
    BUILD.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(dir=BUILD) as d:
        wd = Path(d)
        cases = [
            ("alt_700", make_alternating_prog(700, 1)),
            ("alt_1000", make_alternating_prog(1000, 1)),
            ("alt_3000", make_alternating_prog(3000, 1)),
            ("alt_5000", make_alternating_prog(5000, 1)),
            ("rot40_1000", make_alternating_prog(1000, 40)),
            ("rot40_3000", make_alternating_prog(3000, 40)),
            ("rot40_5000", make_alternating_prog(5000, 40)),
            ("copyc_1000", make_copyc_prog(1000)),
            ("copyc_3000", make_copyc_prog(3000)),
            ("s0_s3_100", make_s0_s3_prog(100)),
        ]
        for name, src in cases:
            c, rc, dt, err = compile_and_run(gpu, src, wd, name)
            m_info = ""
            if master and name != "s0_s3_100":
                mc, mrc, mdt, merr = compile_and_run(master, src, wd, name + "_m")
                m_info = f" | master c={mc} rc={mrc} {mdt:.1f}ms"
                assert c == mc and rc == mrc, f"MISMATCH on {name}: new=({c},{rc},{err}) master=({mc},{mrc},{merr})"
            assert c == 0, f"FAIL {name}: {err}"
            print(f"OK {name:<12} c={c} rc={rc:<3} {dt:.1f}ms{m_info}")

        # 20 deterministic repeats of 40-type rotation at 3,000 lines via --server
        rot_src = make_alternating_prog(3000, 40)
        rf = wd / "rot40_det.blood"
        rf.write_text(rot_src)
        reqs = "".join(f"{wd / f'det_{k}'}\t{rf}\n" for k in range(20))
        r = sp.run([str(gpu), "--std", str(STD), "--server"], input=reqs, text=True, capture_output=True, timeout=60)
        reps = r.stdout.splitlines()
        assert len(reps) == 20 and all(x == "0" for x in reps), f"Non-deterministic rot40: {reps}"
        rcs = [sp.run([str(wd / f"det_{k}")], timeout=5).returncode for k in range(20)]
        assert len(set(rcs)) == 1, f"Runtime rc differed: {rcs}"
        print(f"OK rot40_det_20x: 20/20 identical compile=0 rc={rcs[0]}")

        # 300 different alternating Top types in rotation at 5,000 lines (past 192-entry cache cap), 5 repeats
        rot300_src = make_alternating_prog(5000, 300)
        r3f = wd / "rot300_5000.blood"
        r3f.write_text(rot300_src)
        m_rc = None
        if master:
            mc, mrc, mdt, merr = compile_and_run(master, rot300_src, wd, "rot300_5000_m")
            assert mc == 0, f"Master failed rot300_5000: {merr}"
            m_rc = mrc
        reqs300 = "".join(f"{wd / f'det300_{k}'}\t{r3f}\n" for k in range(5))
        r3 = sp.run([str(gpu), "--std", str(STD), "--server"], input=reqs300, text=True, capture_output=True, timeout=120)
        reps300 = r3.stdout.splitlines()
        assert len(reps300) == 5 and all(x == "0" for x in reps300), f"Failed rot300_5000: {reps300} {r3.stderr}"
        rcs300 = [sp.run([str(wd / f"det300_{k}")], timeout=5).returncode for k in range(5)]
        assert len(set(rcs300)) == 1, f"Runtime rc differed on rot300: {rcs300}"
        if m_rc is not None:
            assert rcs300[0] == m_rc, f"rot300 mismatch: new={rcs300[0]} master={m_rc}"
        print(f"OK rot300_5000_5x: 5/5 identical compile=0 rc={rcs300[0]}" + (f" (master rc={m_rc})" if m_rc is not None else ""))


if __name__ == "__main__":
    main()
