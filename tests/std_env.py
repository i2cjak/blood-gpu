"""bench/gpu.sh check python3 tests/std_env.py [--gpu build/blood-gpu]

Compile programs that read std.sys.Env with --std ref/blood/std, and compare them
with Blood's --dev and --release builds under several variables and argument lists,
bytes that are no UTF-8 included. tests/with_std.py runs programs without arguments, and none that
ends by a signal, as process_sigterm.blood does.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

FILES = [
    ROOT / "tests/semantics/env_raw.blood",
    ROOT / "tests/semantics/env_arguments.blood",
    ROOT / "tests/with_std/env_missing.blood",
    ROOT / "tests/with_std/env_args.blood",
    ROOT / "tests/semantics/process_sigterm.blood",
]
ARGUMENTS = {"none": [], "two": [b"-l", b"a b"], "empty": [b""], "long": [b"x" * 300, b"\xc3\xa9"],
             "no UTF-8": [b"a\xffb", b"\xe2\x82", b"\xed\xa0\x80"]}
VARIABLES = {b"PATH": b"/usr/bin", b"X" * 256: b"long", b"BLOOD_ENV_RAW": b"hello", b"BLOOD_ENV_EMPTY": b"", b"BLOOD_ENV_BYTES": b"\xff",
             **{b"BLOOD_ENV_%d" % n: b"a" * n for n in (1, 23, 24)}}


def runs(exe):
    out = {}
    for name, arguments in ARGUMENTS.items():
        p = subprocess.run([os.fsencode(exe), *arguments], cwd=exe.parent, env=VARIABLES, stdin=subprocess.DEVNULL, capture_output=True, timeout=10)
        out[name] = p.returncode, p.stdout, p.stderr
    return out


def wanted(folder, f):
    V.package(folder, {f.name: f.read_bytes()})
    seen = []
    for mode, name in (("dev", "cpu_dev"), ("release", "cpu_release")):
        built = V.run(V.oracle(db=f"store_{mode}", mode=mode), folder, False)
        if built.returncode:
            sys.exit(f"Blood --{mode} refuses {f.name}: {built.stderr.decode(errors='replace')[:300]}")
        seen.append(runs(folder / name))
    return seen


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    gpu = V.resolve_cli_path(parser.parse_args().gpu)
    bad = count = 0
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp, ThreadPoolExecutor(4) as pool:
        folders = [Path(tmp, str(i)) for i in range(len(FILES))]
        for folder in folders:
            folder.mkdir()
        wants = [pool.submit(wanted, *pair) for pair in zip(folders, FILES)]
        requests = "".join(f"{d / 'gpu'}\t{f}\n" for d, f in zip(folders, FILES))
        server = subprocess.run([gpu, "--std", ROOT / "ref/blood/std", "--server"], cwd=ROOT,
                                input=requests, capture_output=True, text=True, timeout=120)
        codes = re.findall(r"^\d+$", server.stdout, re.M)
        if len(codes) != len(FILES):
            sys.exit(f"the server answered {len(codes)} of {len(FILES)} requests: {server.stderr[:400]}")
        for f, folder, code, want in zip(FILES, folders, codes, wants):
            dev, release = want.result()
            got = runs(folder / "gpu") if code == "0" else {}
            for name in ARGUMENTS:
                count += 1
                fault = got.get(name) != dev[name] or dev[name] != release[name]
                bad += fault
                if fault:
                    print(f"FAIL {f.stem}, {name}: dev {dev[name]}, release {release[name]}, got {got.get(name, 'refused with ' + code)}")
    print(f"std_env: {count - bad}/{count} runs agree")
    return bad > 0


if __name__ == "__main__":
    sys.exit(main())
