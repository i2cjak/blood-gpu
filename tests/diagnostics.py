"""Force later errors to arrive first, in both GPU launch configurations."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as v


def cases():
    yield b"pub fn main() { (] }\n" * 256, b"(]", "unbalanced delimiter"
    yield b"pub fn main() {}\nfn first()\n" + b"fn bad()\n" * 256, b"fn bad()", "unbalanced delimiter"
    delay = "".join(f"let a{i}: u8 = 1; " for i in range(100))
    # Large builds can schedule main separately. Vary which launch contains
    # the earlier function. Within a pass, the slower first function wins.
    # Across passes, syntax must beat an earlier unknown name.
    padding = "".join(f"fn pad{i}() {{}}\n" for i in range(1536))
    for first, last in [("pub fn main", "fn other"), ("fn other", "pub fn main")]:
        for early, late, marker, error in [
            ("let = 2u8", "let = 3u8", "= 2u8", "syntax"),
            ("missing", "absent", "missing", "unknown name"),
            ("missing", "let = 3u8", "= 3u8", "syntax"),
        ]:
            source = f"{first}() -> u8 {{ {delay}{early} }}\n{padding}{last}() -> u8 {{ {late} }}\n"
            yield source.encode(), marker.encode(), error

    for workers in (64, 1536):
        # Blood only checks moves in reachable functions in build mode.
        # The first violation is delayed by local declarations. Later ones
        # can therefore finish first even when they start in a later block.
        moved = "let n = 1u8; let m = move n; m + n }"
        main = "pub fn main() -> u8 { early() + later0() }\n"
        first = "fn early() -> u8 { " + delay + moved + "\n"
        others = "".join(f"fn later{i}() -> u8 {{ {moved}\n" for i in range(workers))
        yield (main + first + others).encode(), b"n }", "use of a moved value"

        for first, rest, marker, error in [
            ("fn early(x: Missing) {}", "(x: Wrong) {}", "Missing", "type mismatch"),
            ("fn early() {" + delay + "let = 2u8 }", "() { let = 2u8 }", "= 2u8", "syntax"),
            ("fn early() -> u8 {" + delay + "missing }", "() -> u8 { absent }", "missing", "unknown name"),
        ]:
            others = "".join(f"fn later{i}{rest}\n" for i in range(workers))
            yield ("pub fn main() {}\n" + first + "\n" + others).encode(), marker.encode(), error


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=v.DEFAULT_GPU)
    gpu = parser.parse_args().gpu.resolve()
    v.BUILD.mkdir(exist_ok=True)
    requests, expected = [], []
    with tempfile.TemporaryDirectory(dir=v.BUILD) as folder:
        for i, (source, marker, error) in enumerate(cases()):
            subdir = Path(folder) / str(i)
            files = v.package(subdir, {"main.blood": source})
            oracle = v.run(v.oracle(), subdir, False)
            assert oracle.returncode == 1, oracle.stderr
            if error == "use of a moved value":
                assert b"rejected use_after_move" in oracle.stderr, oracle.stderr
            requests.append(f"{subdir}/gpu\t{files[0]}\n")
            expected.append(f"{error} at byte {source.index(marker)}\n")

        # Interleave phases so state left over from an earlier request also fails.
        repeats = 20
        # Start the timeout after acquiring a shared GPU slot. Oracle builds take no slot.
        command = [v.ROOT / "bench/gpu.sh", "check", "timeout", "-s", "KILL", "30", gpu, "--server"]
        result = subprocess.run(command, input="".join(requests) * repeats,
                                capture_output=True, text=True, check=True)
        assert result.stdout == "1\n" * len(requests) * repeats, result.stdout
        actual = result.stderr.splitlines(keepends=True)
        for i, (got, want) in enumerate(zip(actual, expected * repeats, strict=True)):
            assert got == want, (i, got, want)
        print(f"{len(expected)} oracle rejections, {len(actual)} deterministic diagnostics")


if __name__ == "__main__":
    main()
