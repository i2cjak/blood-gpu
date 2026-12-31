"""Check layout propagation across blocks and declaration orders on one server."""
import argparse
from pathlib import Path
import random
import subprocess
import tempfile

from map_source import ROOT, V


def cases():
    # The same 48 chains of 32 callers all reach a shared generic helper.
    # Put consecutive links in different parse blocks by interleaving chains.
    defs = ["fn leaf<A,B>() -> u64 { std.mem.size_of<A>() + std.mem.align_of<B>() }"]
    for depth in range(32):
        for lane in range(48):
            prev = f"hop{depth-1}_{lane}" if depth else "leaf"
            defs.append(f"fn hop{depth}_{lane}<A,B>() -> u64 {{ {prev}<B,A>() }}")
    body = ["pub fn main() -> u8 {"]
    for lane in range(48):
        args, expected = ("u16,str", 10) if lane % 2 else ("str,u32", 28)
        body.append(f"if hop31_{lane}<{args}>() != {expected} {{ return 1 }}")
    body.append("42 }")
    defs.append("\n".join(body))
    yield "forward", defs.copy()
    yield "reverse", defs[::-1]
    random.Random(42).shuffle(defs)
    yield "mixed", defs


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        requests = []
        outputs = []
        for name, definitions in cases():
            folder = Path(tmp) / name
            src, = V.package(folder, {"main.blood": ("\n".join(definitions)+"\n").encode()})
            for mode in ("dev", "release"):
                V.run(V.oracle(mode=mode), folder)
                out = subprocess.run([folder / ("cpu_"+mode)], capture_output=True, timeout=5)
                assert (out.returncode, out.stdout, out.stderr) == (42, b"", b""), out
            for repeat in range(4):
                target = folder / f"gpu{repeat}"
                outputs.append(target)
                requests.append(f"{target}\t{src}\n")
        cmd = [ROOT/"bench/gpu.sh", "check", "timeout", "-s", "KILL", "120",
               args.gpu.resolve(), "--std", V.library(), "--server"]
        run = subprocess.run(cmd, input="".join(requests), text=True, capture_output=True, check=True)
        assert run.stdout.splitlines() == ["0"]*len(outputs), (run.stdout, run.stderr)
        for target in outputs:
            out = subprocess.run([target], capture_output=True, timeout=5)
            assert (out.returncode, out.stdout, out.stderr) == (42, b"", b""), out
        print(f"All {len(outputs)} layout runs matched both Blood modes")


if __name__ == "__main__":
    main()
