"""Name checking after a suppressed test-body type error in build mode."""
import argparse
from pathlib import Path
import subprocess
import tempfile

from check_oracle import MAIN, v, verdict


def cases():
    for body in (
        "let a = 1u64; take(a)",
        "let n = 1u64; n.nonexistent()",
        "let f: fn(u64) -> u64 = { x => x + 1 }; take(f(2))",
        "let f: fn(u64) -> u64 = { x => missing(x) }; take(f(2))",
        "take(missing)",
        "missing(); absent()",
    ):
        yield body
    for n in (16, 64, 256, 512):
        # Keep each block below the oracle's resolve-depth limit.
        body = ""
        for start in range(0, n, 64):
            body += "if true {\n"
            body += "".join(f"let k{i} = {i}u64; take(k{i});\n"
                            for i in range(start, min(n, start + 64)))
            body += "}\n"
        yield body
        yield body + "take(missing)"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=v.DEFAULT_GPU)
    args = parser.parse_args()
    v.BUILD.mkdir(exist_ok=True)
    requests, expected, diagnostics = [], [], []
    with tempfile.TemporaryDirectory(dir=v.BUILD) as folder:
        for i, body in enumerate(cases()):
            source = MAIN + 'fn take(n: u64) {}\ntest "probe" { let bad: u64 = true;\n' + body + '\n}\n'
            root = Path(folder) / str(i)
            file, = v.package(root, {"main.blood": source.encode()})
            reason = verdict(v.oracle(), root)
            reject = "missing" in body
            assert reason == ("unbound_name" if reject else "ok"), (i, reason)
            if reject:
                diagnostics.append(f"unknown name at byte {source.index('missing')}")
            requests.append(f"{root}/gpu\t{file}\n")
            expected.append(str(int(reject)))
        cmd = [v.ROOT / "bench/gpu.sh", "check", "timeout", "-s", "KILL", "60",
               args.gpu.resolve(), "--server"]
        run = subprocess.run(cmd, input="".join(requests), capture_output=True, text=True, check=True)
        assert run.stdout.splitlines() == expected, (run.stdout, run.stderr)
        assert run.stderr.splitlines() == diagnostics, (run.stderr, diagnostics)
        print(f"{len(expected)} build verdicts and {len(diagnostics)} diagnostic offsets matched")


if __name__ == "__main__":
    main()
