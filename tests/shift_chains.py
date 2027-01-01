"""bench/gpu.sh check python3 tests/shift_chains.py [--gpu build/blood-gpu] [--base BIN]

Verify unsigned shift count widening against Blood dev and release:
- nested shift chains x << f(x << f(...)) at depths 8 and 24 (valid and invalid)
  with linear compile time
- all 6 wider-count unsigned pairs rejected
- equal-to and above-width shift counts trap with shift_out_of_bounds (rc=101)
- 5,000 shifts with variable counts in one function
- optional --base: deepest same-width shift chain master accepts still compiles
"""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V


def make_chain(depth, leaf):
    expr = leaf
    for _ in range(depth):
        expr = f"(x << f({expr}))"
    return (
        "fn f(v: u64) -> u32 {\n"
        "    ((v & 3u64) + 1u64).to_u32()\n"
        "}\n\n"
        "pub fn main() -> u8 {\n"
        "    let x: u64 = 1u64\n"
        f"    let r: u64 = {expr}\n"
        "    (r & 255u64).to_u8()\n"
        "}\n"
    )


def make_same_width_chain(depth):
    expr = "1u64"
    for _ in range(depth):
        expr = f"(x << ({expr} & 3u64))"
    return (
        "pub fn main() -> u8 {\n"
        "    let x: u64 = 1u64\n"
        f"    let r: u64 = {expr}\n"
        "    (r & 255u64).to_u8()\n"
        "}\n"
    )


def make_5000_shifts():
    lines = [
        "pub fn main() -> u8 {",
        "    let acc: u64 = 1u64",
        "    let s8: u8 = 1u8",
        "    let s16: u16 = 2u16",
        "    let s32: u32 = 3u32",
    ]
    for i in range(5000):
        c = ("s8", "s16", "s32")[i % 3]
        if i % 2 == 0:
            lines.append(f"    acc = ((acc << {c}) ^ 0x5au64) & 0xffffu64")
        else:
            lines.append(f"    acc = ((acc >> {c}) + 7u64) & 0xffffu64")
    lines.append("    (acc & 255u64).to_u8()")
    lines.append("}")
    return "\n".join(lines) + "\n"


def run_blood(folder, src, expect_ok):
    V.package(folder, {"main.blood": src.encode()})
    results = []
    for mode in ("dev", "release"):
        built = V.run(V.oracle(db=f"store_{mode}", mode=mode), folder, False)
        if expect_ok:
            assert built.returncode == 0, f"Blood --{mode} failed: {built.stderr}"
            res = V.run([str(folder / f"cpu_{mode}")], folder, False)
            results.append((res.returncode, res.stdout, res.stderr))
        else:
            assert built.returncode != 0, f"Blood --{mode} unexpectedly accepted"
    if expect_ok:
        # For traps, compare exit code, stdout, and trap category
        if results[0][0] == 101:
            assert results[1][0] == 101 and results[0][1] == results[1][1] == b""
            assert b"shift_out_of_bounds" in results[0][2] and b"shift_out_of_bounds" in results[1][2]
        else:
            assert results[0] == results[1], f"Blood dev/release differ: {results}"
        return results[0]
    return None


def start_server(gpu):
    return subprocess.Popen(
        [gpu, "--server"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        bufsize=1,
    )


def compile_req(proc, out_path, src_path):
    proc.stdin.write(f"{out_path}\t{src_path}\n")
    proc.stdin.flush()
    line = proc.stdout.readline()
    assert line, f"server exited unexpectedly: {proc.stderr.read()}"
    return int(line.strip())


def max_depth(proc, td, tag):
    lo, hi = 1, 96
    while lo < hi:
        mid = (lo + hi + 1) // 2
        src = td / f"{tag}_{mid}.blood"
        out = td / f"{tag}_{mid}"
        src.write_text(make_same_width_chain(mid))
        if compile_req(proc, out, src) == 0:
            lo = mid
        else:
            hi = mid - 1
    return lo


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", default=str(ROOT / "build/blood-gpu"))
    ap.add_argument("--base", default=None)
    args = ap.parse_args()
    gpu = str(Path(args.gpu).resolve())

    proc = start_server(gpu)
    base_proc = start_server(str(Path(args.base).resolve())) if args.base else None
    try:
        with tempfile.TemporaryDirectory() as tmp:
            td = Path(tmp)
            warm = td / "warm.blood"
            warm.write_text("pub fn main() -> u8 { 0u8 }\n")
            assert compile_req(proc, td / "warm", warm) == 0
            if base_proc:
                assert compile_req(base_proc, td / "warm_b", warm) == 0

            # 1. Valid and invalid nested chains at depth 8 and 24
            for kind, leaf, expect_ok in [
                ("valid", "1u64", True),
                ("invalid", "true", False),
            ]:
                times = {}
                for depth in (8, 24):
                    src = make_chain(depth, leaf)
                    sub = td / f"{kind}_{depth}"
                    sub.mkdir()
                    expected = run_blood(sub, src, expect_ok)
                    src_path = sub / "gpu.blood"
                    out_path = sub / "gpu_out"
                    src_path.write_text(src)

                    t0 = time.perf_counter()
                    rc = compile_req(proc, out_path, src_path)
                    dt_ms = (time.perf_counter() - t0) * 1000.0
                    times[depth] = dt_ms

                    if expect_ok:
                        assert rc == 0, f"{kind} depth {depth}: GPU failed rc={rc}"
                        res = subprocess.run([str(out_path)], capture_output=True)
                        got = (res.returncode, res.stdout, res.stderr)
                        assert got == expected, f"{kind} depth {depth}: got {got} != {expected}"
                    else:
                        assert rc != 0, f"{kind} depth {depth}: GPU unexpectedly accepted"
                    print(f"ok {kind} depth={depth}: compile={dt_ms:.2f} ms")

                limit = max(times[8] * 8.0, times[8] + 200.0)
                assert times[24] <= limit, (
                    f"{kind}: depth 24 took {times[24]:.2f} ms vs depth 8 {times[8]:.2f} ms"
                )

            # 2. All 6 wider-count unsigned pairs must be rejected
            wider_pairs = [
                ("u8", "u16"), ("u8", "u32"), ("u8", "u64"),
                ("u16", "u32"), ("u16", "u64"), ("u32", "u64"),
            ]
            for lt, rt in wider_pairs:
                src = (
                    "pub fn main() -> u8 {\n"
                    f"    let x: {lt} = 1{lt}\n"
                    f"    let s: {rt} = 2{rt}\n"
                    "    ((x << s).to_u64() & 255u64).to_u8()\n"
                    "}\n"
                )
                sub = td / f"wider_{lt}_{rt}"
                sub.mkdir()
                run_blood(sub, src, False)
                src_path = sub / "gpu.blood"
                src_path.write_text(src)
                rc = compile_req(proc, sub / "gpu_out", src_path)
                assert rc != 0, f"wider {lt} << {rt}: GPU unexpectedly accepted"
            print("ok wider_pairs: 6/6 rejected")

            # 3. Equal-to and above-width shift counts trap with shift_out_of_bounds
            trap_cases = [
                ("u8_eq", "u8", "u8", "8u8"),
                ("u16_eq", "u16", "u8", "16u8"),
                ("u32_eq", "u32", "u16", "32u16"),
                ("u64_eq", "u64", "u32", "64u32"),
                ("u64_gt", "u64", "u32", "65u32"),
            ]
            for name, lt, rt, amt in trap_cases:
                conv = "" if lt == "u64" else ".to_u64()"
                src = (
                    f"fn sh(x: {lt}, s: {rt}) -> {lt} {{ x << s }}\n"
                    "pub fn main() -> u8 {\n"
                    f"    (sh(1{lt}, {amt}){conv} & 255u64).to_u8()\n"
                    "}\n"
                )
                sub = td / f"trap_{name}"
                sub.mkdir()
                expected = run_blood(sub, src, True)
                assert expected[0] == 101
                src_path = sub / "gpu.blood"
                out_path = sub / "gpu_out"
                src_path.write_text(src)
                rc = compile_req(proc, out_path, src_path)
                assert rc == 0, f"trap {name}: GPU compile failed rc={rc}"
                res = subprocess.run([str(out_path)], capture_output=True)
                assert res.returncode == 101 and res.stdout == b"" and b"shift_out_of_bounds" in res.stderr, (
                    f"trap {name}: unexpected {(res.returncode, res.stdout, res.stderr)}"
                )
            print("ok oob_traps: 5/5 shift_out_of_bounds")

            # 4. 5,000 shifts with variable counts in one function
            src5k = make_5000_shifts()
            sub5k = td / "shifts_5000"
            sub5k.mkdir()
            expected5k = run_blood(sub5k, src5k, True)
            src5k_path = sub5k / "gpu.blood"
            out5k_path = sub5k / "gpu_out"
            src5k_path.write_text(src5k)
            t0 = time.perf_counter()
            rc = compile_req(proc, out5k_path, src5k_path)
            dt5k = (time.perf_counter() - t0) * 1000.0
            assert rc == 0, f"5000 shifts: GPU compile failed rc={rc}"
            res5k = subprocess.run([str(out5k_path)], capture_output=True)
            assert (res5k.returncode, res5k.stdout, res5k.stderr) == expected5k, (
                f"5000 shifts mismatch: {(res5k.returncode, res5k.stdout, res5k.stderr)} != {expected5k}"
            )
            print(f"ok shifts_5000: compile={dt5k:.2f} ms exit={res5k.returncode}")

            # 5. Deepest same-width shift chain vs base (when --base is supplied)
            d_new = max_depth(proc, td, "depth_new")
            if base_proc:
                d_base = max_depth(base_proc, td, "depth_base")
                print(f"ok max_chain_depth: new={d_new} base={d_base}")
                assert d_new >= d_base, f"max chain depth regressed: {d_new} < {d_base}"
            else:
                print(f"ok max_chain_depth: new={d_new}")
                assert d_new >= 24
    finally:
        proc.stdin.close()
        proc.wait(timeout=10)
        if base_proc:
            base_proc.stdin.close()
            base_proc.wait(timeout=10)
    print("shift_chains: all checks passed")


if __name__ == "__main__":
    main()
