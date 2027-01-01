"""bench/gpu.sh check python3 tests/cpu_count.py [--gpu build/blood-gpu]

std.os.cpu_count against Blood's --dev and --release builds on this machine: with
all its CPUs, pinned to some of them, and with sched_getaffinity refused, where
std asks sysconf instead.
"""
import argparse
import ctypes
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

SOURCE = b"""fn main() -> u8 {
    provide { std.os.Libc } {
        let n = std.os.cpu_count()
        if std.os.cpu_count() == n { (n % 251).to_u8() } else { 255 }
    }
}
"""


def refuse_affinity():
    """A seccomp filter under which sched_getaffinity (204) fails with EPERM."""
    rules = [(0x20, 0, 0, 0), (0x15, 0, 1, 204), (6, 0, 0, 0x00050001), (6, 0, 0, 0x7fff0000)]
    code = ctypes.create_string_buffer(b"".join(struct.pack("HBBI", *rule) for rule in rules))
    program = ctypes.create_string_buffer(struct.pack("HxxxxxxP", len(rules), ctypes.addressof(code)))
    libc = ctypes.CDLL(None, use_errno=True)
    if libc.prctl(38, 1, 0, 0, 0) or libc.prctl(22, 2, program, 0, 0):
        raise OSError(ctypes.get_errno(), "seccomp")


def pinned_and_refused(cpus):
    os.sched_setaffinity(0, cpus)
    refuse_affinity()


def pin(cpus):
    return lambda: os.sched_setaffinity(0, cpus)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    gpu = V.resolve_cli_path(parser.parse_args().gpu)
    have = sorted(os.sched_getaffinity(0))
    ways = {"all": None, "first four": pin(have[:4]), "last": pin(have[-1:]), "every third": pin(have[::3]),
            "refused": refuse_affinity,
            "first two, refused": lambda: pinned_and_refused(have[:2])}
    bad = 0
    V.BUILD.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        folder = Path(tmp)
        main_file, = V.package(folder, {"main.blood": SOURCE})
        package = folder / "package.blood"
        package.write_text(package.read_text().replace("Package {", "Package { ffi: Ffi {},", 1))
        for mode in ("dev", "release"):
            V.run(V.oracle(mode=mode), folder)
        p = subprocess.run([gpu, "--std", V.library(), folder / "gpu", main_file], capture_output=True, text=True)
        if p.returncode:
            raise SystemExit(p.stderr)
        for name, setup in ways.items():
            seen = {}
            for exe in ("cpu_dev", "cpu_release", "gpu"):
                p = subprocess.run([folder / exe], preexec_fn=setup, capture_output=True, timeout=10)
                seen[exe] = p.returncode, p.stdout, p.stderr
            same = seen["gpu"] == seen["cpu_dev"] == seen["cpu_release"] and 0 < seen["gpu"][0] < 255
            bad += not same
            print("ok " if same else "BAD", name, seen["gpu"] if same else seen)
    print(f"{len(ways) - bad} of {len(ways)} as Blood")
    return 1 if bad else 0


if __name__ == "__main__":
    raise SystemExit(main())
