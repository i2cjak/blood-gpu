"""Compare package checks with Blood, including libraries and mixed server requests."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as v


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=v.DEFAULT_GPU)
    gpu = parser.parse_args().gpu.resolve()
    main_fn = b"pub fn main() -> u8 { 0 }\n"
    bad = b'test "bad" { let x: u64 = true }'
    wide = "".join(f"fn f{i}() -> u8 {{ 1 }}\n" for i in range(1536)).encode()
    cases = [
        (0, [wide + b'test "wide" { assert f1535() == 1 }']),
        (0, [b'test "ok" (seed: u64) { assert seed == seed }']),
        (1, [b'test "bad" (seed: u64) { let x: bool = seed }']),
        (0, [b'prop "ok" (seed: u64, yes: bool) { assert yes || seed == seed }']),
        (1, [b'prop "bad" (seed: u64) { assert seed }']),
        (0, [b'test "ok" { let x: u64 = 1 }']),
        (1, [bad]),
        (0, [b'pub fn main(x: u8) -> u64 { 0 }']),
        (1, [b'test "value" { 3u8 }']),
        (1, [b'test "move" { let x = 1u8; let y = move x; let z = x }']),
        (1, [b'test "unknown" { absent() }']),
        (0, [b'fn id(n: u8) -> u8 { n }', b'test "call" { assert id(1) == 1 }']),
        (1, [main_fn, bad]),
        (0, [b'test "raw" { let x: str = r#"foo"# }']),
        (1, [main_fn + bad]),
    ]
    with tempfile.TemporaryDirectory(dir=v.BUILD) as tmp:
        root = Path(tmp)
        requests, results = [], []
        for i, (expected, sources) in enumerate(cases):
            package = root / str(i)
            files = v.package(package, {f"file{j}.blood": src for j, src in enumerate(sources)})
            oracle = v.run([str(v.CPU), "--db", "db", "check"], package, False)
            assert oracle.returncode == expected, (sources, oracle.stderr)
            requests.append("\t".join(["--check", *map(str, files)]))
            results.append(str(expected))

        # The same source with a bad test builds, even immediately after a failed check.
        v.run(v.oracle(), package)
        requests += [f"app\t{files[0]}", requests[-1]]
        results += ["0", "1"]
        launch = [v.ROOT / "bench/gpu.sh", "check", "timeout", "-s", "KILL", "30", gpu]
        run = subprocess.run([*launch, "--server"], input="\n".join(requests) + "\n",
                             cwd=root, text=True, capture_output=True, check=True)
        assert run.stdout.splitlines() == results, (run.stdout, run.stderr, results)
        assert "use of a moved value" in run.stderr, run.stderr
        assert (root / "app").is_file() and not (root / "--check").exists()
        direct = subprocess.run([*launch, "--profile", *requests[0].split("\t")],
                                cwd=root, capture_output=True, check=True)
        assert b'"own"' in direct.stderr and b'"generate"' not in direct.stderr
        assert not (root / "--check").exists()
        # A retained library can contain unusable functions. Only their callers
        # should fail a check, even if the failed dependency is indirect.
        lib = root / "lib"
        lib.mkdir()
        (lib / "values.blood").write_text(
            "fn good() -> u8 { 1 }\nfn bad() -> u8 { true }\nfn indirect() -> u8 { bad() }\n")
        for name in ("good", "indirect"):
            (root / f"{name}.blood").write_text(f'test "call" {{ assert {name}() == 1 }}\n')
        kept = subprocess.run([*launch, "--std", lib, "--server"], cwd=root,
                              input="--check\tgood.blood\n--check\tindirect.blood\n--check\tgood.blood\n",
                              capture_output=True, text=True, check=True)
        assert kept.stdout == "0\n1\n0\n", (kept.stdout, kept.stderr)
        assert "type mismatch" in kept.stderr and not (root / "--check").exists()
        print(f"{len(cases)} package checks, mixed build/check, profile and library checks passed")


if __name__ == "__main__":
    main()
