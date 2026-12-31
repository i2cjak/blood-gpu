"""Check forwarding through deep chains, distinct leaves and repeated calls."""
import argparse
from pathlib import Path
import subprocess
import tempfile

from map_source import ROOT, V


def programs():
    for sized in (False, True):
        expr = "std.mem.size_of<T>()" if sized else "8u64"
        label = "size" if sized else "plain"
        for count in (300, 1000):
            lines = [f"fn f0<T>() -> u64 {{ {expr} }}"]
            for i in range(1, count):
                lines.append(f"fn f{i}<T>() -> u64 {{ f{i-1}<T>() }}")
            lines.append(f"pub fn main() -> u8 {{ (34u64 + f{count-1}<u64>()).to_u8() }}")
            yield f"{label}_chain{count}", lines
        for count in (1, 300):
            lines = [f"fn f{i}<T>() -> u64 {{ {expr} }}" for i in range(count)]
            lines.append("fn fan<T>() -> u64 { let total = 0u64")
            lines.extend(f"total += f{i % count}<T>()" for i in range(300))
            lines.extend(["total }", "pub fn main() -> u8 { if fan<u64>() == 2400u64 { 42 } else { 1 } }"])
            yield f"{label}_fan{count}", lines


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    parser.add_argument("--baseline", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        inputs = []
        for name, lines in programs():
            folder = Path(tmp, name)
            src, = V.package(folder, {"main.blood": ("\n".join(lines)+"\n").encode()})
            for mode in ("dev", "release"):
                run = V.run(V.oracle(mode=mode), folder, False)
                assert not run.returncode, (name, mode, run.returncode, run.stderr[:400])
                assert V.observe(folder / f"cpu_{mode}") == (42, b"", b""), (name, mode)
            print(name, "dev and release 42", flush=True)
            inputs.append(src)
        for label, binary in (("baseline", args.baseline), ("candidate", args.gpu)):
            if not binary:
                continue
            cmd = [ROOT/"bench/gpu.sh", "check", "timeout", "-s", "KILL", "120",
                   binary.resolve(), "--std", V.library(), "--server"]
            requests = "".join(f"{src.parent/label}\t{src}\n" for src in inputs)
            run = subprocess.run(cmd, input=requests, capture_output=True, text=True, check=True)
            replies = run.stdout.splitlines()
            assert len(replies) == len(inputs), (replies, run.stderr[:400])
            for src, reply in zip(inputs, replies):
                assert reply in ("0", "1"), reply
                if reply == "0":
                    assert V.observe(src.parent/label) == (42, b"", b""), (label, src)
                print(label, src.parent.name, "42" if reply == "0" else "rejected")
            if label == "candidate":
                assert replies == ["0"]*len(inputs), run.stderr


if __name__ == "__main__":
    main()
