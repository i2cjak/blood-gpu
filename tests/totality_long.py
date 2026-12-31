"""Stress direct-call proofs.

python3 tests/totality_long.py --oracle
bench/gpu.sh time timeout -s KILL 180 python3 tests/totality_long.py
"""
import argparse
from pathlib import Path
from statistics import median
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]


REJECT = {"chain", "cycle", "depth65", "wide513"}


def shapes():
    n = 8192
    main = "pub fn main() -> u8 { 7 }\n"
    chain = main + "fn checked(x: u64) -> u64 requires h0(x) { x }\n"
    chain += "".join(f"fn h{i}(x: u64) -> bool {{ h{i+1}(x) }}\n" for i in range(n-1))
    chain += f"fn h{n-1}(x: u64) -> bool {{ "
    yield "chain", chain + "true }\n"
    yield "cycle", chain + "h0(x) }\n"
    for count in (64, 65, 512, 513):
        names = range(count)
        body = main + "fn checked(x: u64) -> u64 requires h0(x) { x }\n"
        for i in names:
            children = [i+1] if count <= 65 else [2*i+1, 2*i+2]
            expr = " && ".join(f"h{j}(x)" for j in children if j < count) or "true"
            body += f"fn h{i}(x: u64) -> bool {{ {expr} }}\n"
        yield ("depth" if count <= 65 else "wide") + str(count), body
    # Each caller also occurs in a rule, forcing the proof to process every
    # edge back from shared even when unreachable bodies are pruned.
    yield "shared", main + "fn shared(x: u64) -> bool { x > 0 }\n" + "".join(
        f"fn h{i}(x: u64) -> bool requires shared(x) {{ shared(x) }}\n"
        f"fn k{i}(x: u64) -> u64 requires h{i}(x) {{ x }}\n" for i in range(n))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=ROOT / "build/blood-gpu")
    parser.add_argument("--oracle", action="store_true", help="only check Blood verdicts")
    args = parser.parse_args()
    (ROOT / "build").mkdir(exist_ok=True)
    if args.oracle:
        from check_oracle import v
        with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
            for name, source in shapes():
                folder = Path(tmp) / name
                v.package(folder, {"main.blood": source.encode()})
                result = v.run([str(v.CPU), "--db", "store", "check"], folder, check=False)
                detail = result.stdout + result.stderr
                assert result.returncode == int(name in REJECT), (name, detail[:250])
                if name in REJECT:
                    assert b"rejected totality_violation:" in detail, (name, detail[:250])
                print(name, "totality_violation" if result.returncode else "ok")
        return
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        with subprocess.Popen([args.gpu.resolve(), "--server"], text=True, stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE) as server:
            try:
                for name, source in shapes():
                    file = Path(tmp, name + ".blood")
                    file.write_text(source)
                    times = []
                    for _ in range(7):
                        start = time.monotonic()
                        server.stdin.write(f"{tmp}/out\t{file}\n")
                        server.stdin.flush()
                        answer = server.stdout.readline().strip()
                        times.append((time.monotonic()-start)*1000)
                        if answer != "0":
                            error = server.stderr.readline().strip()
                            assert name in REJECT and answer == "1", (name, answer, error)
                            assert error == f"totality violation at byte {source.index('h0(x)')}", error
                        else:
                            assert name not in REJECT, name
                    print(f"{name} resident wall median {median(times[2:]):.3f} ms, "
                          f"max including warmup {max(times):.3f} ms", flush=True)
            finally:
                server.kill()


if __name__ == "__main__":
    main()
