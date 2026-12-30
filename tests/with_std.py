"""bench/gpu.sh check python3 tests/with_std.py [--gpu build/blood-gpu]

Compile tests/with_std/*.blood with --std ref/blood/std and compare what they
do with Blood's --dev and --release builds.

tests/with_std/gaps holds programs that still go wrong with --std. The first
line says why. They must keep failing: once one behaves, or is refused, this
fails too, so that the program moves up to the regular cases. Where Blood does
not let a program reach the function, `// want N` gives the exit code.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V


def wanted(folder, f):
    """What Blood's build does, or an error text."""
    want = re.search(r"^// want (\d+)", f.read_text(), re.M)
    if want:
        return int(want[1]), b"", b""
    V.package(folder, {f.name: f.read_bytes()})
    seen = []
    for mode, name in (("dev", "cpu_dev"), ("release", "cpu_release")):
        built = V.run(V.oracle(db=f"store_{mode}", mode=mode), folder, False)
        if built.returncode:
            return f"Blood --{mode} refuses it: {built.stderr.decode(errors='replace')[:200]}"
        seen.append(V.observe(folder / name))
    return seen[0] if seen[0] == seen[1] else f"Blood's builds differ: {seen}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    gpu = V.resolve_cli_path(parser.parse_args().gpu)
    here = ROOT / "tests/with_std"
    files = sorted(here.glob("*.blood")) + sorted((here / "gaps").glob("*.blood"))
    bad = 0
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp, ThreadPoolExecutor(4) as pool:
        folders = [Path(tmp, str(i)) for i in range(len(files))]
        for folder in folders:
            folder.mkdir()
        wants = [pool.submit(wanted, *pair) for pair in zip(folders, files)]
        requests = "".join(f"{d / 'gpu'}\t{f}\n" for d, f in zip(folders, files))
        server = subprocess.run([gpu, "--std", ROOT / "ref/blood/std", "--server"], cwd=ROOT,
                                input=requests, capture_output=True, text=True, timeout=120)
        codes = re.findall(r"^\d+$", server.stdout, re.M)
        if len(codes) != len(files):
            sys.exit(f"the server answered {len(codes)} of {len(files)} requests: {server.stderr[:400]}")
        for f, folder, code, want in zip(files, folders, codes, wants):
            want = want.result()
            got = V.observe(folder / "gpu") if code == "0" else f"refused with {code}"
            gap = f.parent.name == "gaps"
            if isinstance(want, str):
                fault = want
            elif gap:
                fault = "gap closed; move it to the regular cases" if got == want or code != "0" else ""
            else:
                fault = "" if got == want else f"wanted {want}, got {got}"
            bad += bool(fault)
            print(f"{'FAIL' if fault else 'KNOWN GAP' if gap else 'ok'} {f.stem}: {fault or got}", flush=True)
    print(f"with_std: {len(files) - bad}/{len(files)} as expected")
    return bad > 0


if __name__ == "__main__":
    sys.exit(main())
