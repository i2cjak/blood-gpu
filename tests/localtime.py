"""bench/gpu.sh check python3 tests/localtime.py [--gpu build/blood-gpu]

Compile tests/semantics/localtime_test.blood directly and with --std ref/blood/std, and
compare both GPU binaries with Blood's --dev and --release builds across 16 TZ
environments (valid zones, POSIX TZ strings, missing/damaged TZif files, and
".." path-traversal names).
"""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

SOURCE = ROOT / "tests/semantics/localtime_test.blood"
FIXED_TZS = [
    ("unset", None),
    ("empty", ""),
    ("UTC", "UTC"),
    ("America/New_York", "America/New_York"),
    ("Asia/Tokyo", "Asia/Tokyo"),
    ("Europe/London", "Europe/London"),
    ("Australia/Sydney", "Australia/Sydney"),
    ("EST5EDT", "EST5EDT"),
    ("CET-1CEST,M3.5.0,M10.5.0/3", "CET-1CEST,M3.5.0,M10.5.0/3"),
    ("../../etc/localtime", "../../etc/localtime"),
    ("../etc/localtime", "../etc/localtime"),
    ("missing", ":/nonexistent/zone/file"),
    ("NoSuchZone", "NoSuchZone"),
]


def make_cases(folder):
    bad1 = folder / "bad_magic"
    bad2 = folder / "bad_counts"
    bad3 = folder / "bad_trunc"
    bad1.write_bytes(b"NOT_A_TZIF_FILE")
    bad2.write_bytes(b"TZif2" + b"\x00" * 15 + b"\xff" * 24)
    bad3.write_bytes(b"TZif2" + b"\x00" * 39)
    return FIXED_TZS + [
        ("damaged_magic", f":{bad1}"),
        ("damaged_counts", f":{bad2}"),
        ("damaged_trunc", f":{bad3}"),
    ]


def runs(exe, cases):
    base_env = {k: v for k, v in os.environ.items() if k != "TZ"}
    out = {}
    for name, tz in cases:
        env = base_env if tz is None else {**base_env, "TZ": tz}
        p = subprocess.run([os.fsencode(exe)], cwd=exe.parent, env=env,
                           stdin=subprocess.DEVNULL, capture_output=True, timeout=10)
        out[name] = p.returncode, p.stdout, p.stderr
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    gpu = V.resolve_cli_path(parser.parse_args().gpu)
    bad = count = 0
    V.BUILD.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        folder = Path(tmp)
        cases = make_cases(folder)
        V.package(folder, {"main.blood": SOURCE.read_bytes()})
        oracle = {}
        for mode, name in (("dev", "cpu_dev"), ("release", "cpu_release")):
            built = V.run(V.oracle(db=f"store_{mode}", mode=mode), folder, False)
            if built.returncode:
                sys.exit(f"Blood --{mode} refuses {SOURCE.name}: {built.stderr.decode(errors='replace')[:300]}")
            oracle[mode] = runs(folder / name, cases)

        targets = [
            ("direct", [gpu, folder / "gpu_direct", SOURCE], folder / "gpu_direct"),
            ("std", [gpu, "--std", ROOT / "ref/blood/std", folder / "gpu_std", SOURCE], folder / "gpu_std"),
        ]
        for label, cmd, exe in targets:
            res = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=120)
            got = runs(exe, cases) if res.returncode == 0 else {}
            for name, _ in cases:
                count += 1
                dev_r = oracle["dev"][name]
                rel_r = oracle["release"][name]
                got_r = got.get(name)
                fault = got_r != dev_r or dev_r != rel_r
                bad += fault
                if fault:
                    detail = got_r if res.returncode == 0 else f"compile failed ({res.returncode}): {res.stderr.strip()}"
                    print(f"FAIL {label}, {name}: dev {dev_r}, release {rel_r}, got {detail}")
    print(f"localtime: {count - bad}/{count} runs agree")
    return bad > 0


if __name__ == "__main__":
    sys.exit(main())
