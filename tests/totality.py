"""Compare direct and transitive calls from contracts against Blood."""
import argparse
from pathlib import Path
import subprocess
import tempfile

from check_oracle import v, verdict


def cases():
    for body in (
        "x + 1 > 0", "9 / x > 0", "let a: [u64; 3] = [1,2,3]; a[x - 1] > 0",
        "let i: u64 = 0; for j in 0..x { i = i + j }; i > 0",
        "let i: u64 = x; while i > 0 { i = i - 1 }; i == 0",
        "defer { let a: u64 = 1 }; true", "assert x > 0; true",
        "if x == 0 { true } else { h(x - 1) }", '"a$x".len() > 0', "x.to_f64() > 0.5",
        "x.to_u8() > 0", "x.to_i64() > 0", "1u8.to_u64() > 0",
        "1u8.to_i16() > 0", "1i8.to_u16() > 0", "1.0f32.to_u64() > 0",
        "x.to_u8().to_u64() == x",
        "let v: Vec<u64> = [x]; v.len() == 1",
    ):
        yield body, "fn h(x: u64) -> bool { " + body + " }"
    yield "generic", "fn h<T>(x: T) -> bool { true }"
    yield "mutual", ("fn h(x: u64) -> bool { if x == 0 { true } else { k(x - 1) } }\n"
                     "fn k(x: u64) -> bool { h(x) }")
    for leaf in ("true", "assert x > 0; true"):
        yield "shared " + leaf, (
            "fn k(x: u64) -> bool { " + leaf + " }\n"
            "fn left(x: u64) -> bool { k(x) }\n"
            "fn right(x: u64) -> bool { k(x) && k(x) }\n"
            "fn h(x: u64) -> bool { left(x) && right(x) }")
        yield "chain " + leaf, (
            "fn h(x: u64) -> bool { a0(x) }\n" +
            "".join(f"fn a{i}(x: u64) -> bool {{ a{i+1}(x) }}\n" for i in range(32)) +
            "fn a32(x: u64) -> bool { " + leaf + " }")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=v.DEFAULT_GPU)
    args = parser.parse_args()
    v.BUILD.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=v.BUILD) as tmp:
        requests, checks = [], []
        for name, helper in cases():
            for clause in ("requires h(p)", "ensures { y => h(y) }", "where h(self)"):
                source = (helper + "\nfn g(p: u64) -> u64 " + clause +
                          " { 7 }\npub fn main() -> u8 { g(3).to_u8() }\n")
                if clause.startswith("where"):
                    source = (helper + "\ntype R = u64 " + clause +
                              "\npub fn main() -> u8 { let p: R = R(3); 7 }\n")
                root = Path(tmp) / str(len(checks))
                file, = v.package(root, {"main.blood": source.encode()})
                if clause.startswith("where"):
                    run = v.run(v.oracle(), root, check=False)
                    if run.returncode:
                        assert b"unsupported construct: totality" in run.stderr, (name, run.stderr[:200])
                    reason = "totality_violation" if run.returncode else "ok"
                else:
                    reason = verdict(v.oracle(), root)
                assert reason in ("ok", "totality_violation"), (name, clause, reason)
                requests.append(f"{root}/gpu\t{file}\n")
                checks.append((name, clause, reason, source.rindex("h("), root))
        cmd = [v.ROOT / "bench/gpu.sh", "check", "timeout", "-s", "KILL", "90",
               args.gpu.resolve(), "--std", v.ROOT / "ref/blood/std", "--server"]
        run = subprocess.run(cmd, input="".join(requests), capture_output=True, text=True, check=True)
        replies = run.stdout.splitlines()
        assert len(replies) == len(checks), run.stderr[:500]
        errors = iter(run.stderr.splitlines())
        bad = []
        for (name, clause, reason, pos, root), reply in zip(checks, replies):
            got = next(errors, "no diagnostic") if reply != "0" else "ok"
            expected = "ok" if reason == "ok" else f"totality violation at byte {pos}"
            if got != expected:
                bad.append((name, clause, expected, got))
            elif got == "ok":
                v.compare(root)
        assert next(errors, None) is None
        for item in bad:
            print(item)
        print(f"{len(checks)-len(bad)}/{len(checks)} helper verdicts, offsets and outputs matched")
        return int(bool(bad))


if __name__ == "__main__":
    raise SystemExit(main())
