#!/usr/bin/env python3
"""Programs above 1280 items take other launches and kernels than small ones. The small suites never
reach those. So every single-file language test is compiled alone and beside 1500 more functions, and
both programs must do the same. Generated trees and rich programs must run as well.
  bench/gpu.sh check python3 tests/wide.py --gpu BIN
"""
import argparse, subprocess as sp, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify
from bench import run as bench

PAD = "".join(f"fn wide_pad{i}(x: u64) -> u64 {{ wide_pad{(i * 7 + 1) % 1500}(x) + {i} }}\n" for i in range(1500)).encode()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", type=Path, default=ROOT / "build/blood-gpu")
    gpu = ap.parse_args().gpu.resolve()
    pairs = {}
    for f in sorted((ROOT / "tests/language").glob("*.blood")):
        text = f.read_bytes()
        if not text.startswith(b"namespace"):
            pairs[f.stem] = ({"main.blood": text}, {"main.blood": text, "wide_pad.blood": PAD})
    trees = {"tree-8192": bench.generate_tree(13, 32), "tree-32768": bench.generate_tree(15, 32)}
    alone = {k: v[0] for k, v in trees.items()}
    alone |= {"rich-2048": bench.generate_rich(64, 32), "rich-4096": bench.generate_rich(128, 32)}
    bad = []
    (ROOT / "build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp, verify.server_process(gpu) as server:
        def build(name, sources):
            folder = Path(tmp, name)
            files = []
            for k, v in sources.items():
                if k.endswith(".blood") and k != "package.blood":
                    p = folder / k
                    p.parent.mkdir(parents=True, exist_ok=True)
                    p.write_bytes(v if isinstance(v, bytes) else v.encode())
                    files.append(p)
            code, why = verify.resident_detail(server, files)
            if code:
                bad.append(f"{name}: not compiled: {why}")
                return None
            return files[0].parent / "gpu"

        def run(exe):
            r = sp.run([exe], capture_output=True, timeout=30)
            return r.returncode, r.stdout, r.stderr

        built = [(n, build(n + "/small", a), build(n + "/large", b)) for n, (a, b) in pairs.items()]
        big = [(n, build(n, s)) for n, s in alone.items()]
        with ThreadPoolExecutor(8) as pool:
            for name, small, large in built:
                if small and large:
                    a, b = pool.submit(run, small), pool.submit(run, large)
                    if a.result() != b.result():
                        bad.append(f"{name}: alone {a.result()}, in a large program {b.result()}")
            for name, exe in big:
                if exe and (code := run(exe)[0]) < 0:
                    bad.append(f"{name}: killed by signal {-code}")
    print(*bad, sep="\n")
    print(f"wide: {len(pairs) + len(alone) - len(bad)}/{len(pairs) + len(alone)}")
    return bool(bad)


if __name__ == "__main__":
    sys.exit(main())
