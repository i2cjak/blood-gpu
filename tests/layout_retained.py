"""Run under bench/gpu.sh check with a compiler binary as the first argument."""
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def check(binary, folder):
    probe = ROOT / "tests/with_std/layout_retained.blood"
    requests = [probe]
    for n in (4, 1024, 1):
        src = folder / f"other{n}.blood"
        src.write_text("".join(f"@align(32) struct S{i} {{ x: u8 }}\n" for i in range(n))
                       + "pub fn main() -> u8 { std.mem.size_of<S0>().to_u8() }\n")
        requests.append(src)
    requests.append(probe)
    outputs = [folder / f"out{i}" for i in range(len(requests))]
    lines = "".join(f"{out}\t{src}\n" for out, src in zip(outputs, requests))
    run = subprocess.run([binary, "--std", ROOT / "ref/blood/std", "--server"],
                         input=lines, text=True, capture_output=True, timeout=120)
    assert run.returncode == 0 and run.stdout.split() == ["0"] * len(requests), run
    for out, expected in zip(outputs, (42, 32, 32, 32, 42)):
        result = subprocess.run([out], capture_output=True, timeout=5)
        assert (result.returncode, result.stdout, result.stderr) == (expected, b"", b""), (out, result)
    print("Retained layout before and after three requests passed")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        check(Path(sys.argv[1]).resolve(), Path(tmp))
