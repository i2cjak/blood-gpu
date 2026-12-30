"""GPU runtime regression for heap rewinds. Run with bench/gpu.sh time python3 tests/region_raw.py --gpu PATH.

The raw intrinsics are private to upstream std. This checks our internal ABI
directly, including a conservative lifetime for addresses exposed as u64.
"""
import argparse
from pathlib import Path
import resource
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]

# Consume 136 MB in temporary records after obtaining the raw address.
# With the static heap this requires the callee to reclaim its allocations.
PROBE = """
fn probe(i: u64) -> u64 {
    let b: [u64; 16] = [i; 16]
    b[3]
}
"""

CASES = {
    "rt_alloc": """
fn make_address(x: u8) -> u64 {
    let p = rt_alloc_host(8)
    rt_store_u8(p, 0, x)
    p
}
pub fn main() -> u8 {
    let p = make_address(15)
    let q = make_address(27)
    let sum: u64 = 0
    for i in 0..1000000 { sum = sum ^ probe(i) }
    if sum != 0 { return 1 }
    let answer = rt_load_u8(p, 0) + rt_load_u8(q, 0)
    rt_free_host(q)
    rt_free_host(p)
    answer
}
""",
    "rt_str_parts": """
fn make_address(x: u64) -> u64 {
    let s = "x$x"
    let parts = rt_str_parts(s)
    parts.0
}
pub fn main() -> u8 {
    let p = make_address(4)
    let q = make_address(2)
    let sum: u64 = 0
    for i in 0..1000000 { sum = sum ^ probe(i) }
    if sum != 0 { return 1 }
    (rt_load_u8(p, 1) - 48u8) * 10u8 + (rt_load_u8(q, 1) - 48u8)
}
""",
}


def static_heap():
    # Restrict the executable alone. 64 MiB of static RW data leaves
    # insufficient address space for the smallest dynamic heap mapping.
    resource.setrlimit(resource.RLIMIT_AS, (96 << 20, 96 << 20))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--gpu", required=True, type=Path)
    gpu = parser.parse_args().gpu.resolve()
    mem = (ROOT / "ref/blood/std/rt/mem.blood").read_text().splitlines()
    declarations = [line for line in mem if line.startswith("priv fn rt_")
                    and any(f'@intrinsic("{op}")' in line for op in
                            ("rt_alloc", "rt_free", "rt_str_parts", "rt_store_u8", "rt_load_u8"))]
    if len(declarations) != 5:
        raise RuntimeError(declarations)
    build = ROOT / "build"
    build.mkdir(exist_ok=True)
    failed = 0
    with tempfile.TemporaryDirectory(dir=build) as tmp:
        folder = Path(tmp)
        # Cross the 1280-function threshold for allocateWarp vs allocate.
        for padding in (0, 1400):
            filler = "".join(f"fn pad{i}() -> u64 {{ {i} }}\n" for i in range(padding))
            for label, source in CASES.items():
                app = folder / "app.blood"
                app.write_text("\n".join(declarations) + PROBE + source + filler)
                exe = folder / "app"
                result = subprocess.run([gpu, exe, app], cwd=folder, capture_output=True, timeout=30)
                if result.returncode:
                    print(label, padding, result.stderr.decode(errors="replace"))
                    failed += 1
                    continue
                for heap, limit in (("mapped", None), ("static", static_heap)):
                    result = subprocess.run([exe], cwd=folder, capture_output=True,
                                            preexec_fn=limit, timeout=10)
                    print(label, padding, heap, result.returncode, result.stderr)
                    failed += (result.returncode, result.stdout, result.stderr) != (42, b"", b"")
    return int(bool(failed))


if __name__ == "__main__":
    raise SystemExit(main())
