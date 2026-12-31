"""A comma in type arguments is not a separator between defaults."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as v


def cases():
    for name, value in [("simple", "u64"), ("nested", "Vec<u64>"), ("qualified", "std.Vec<u64>")]:
        yield name, f"""struct S {{
    store: Map<u8,{value}> = Map.new<u8,{value}>(),
    tail: u8
}}
pub fn main() -> u8 {{ S {{ tail: 9 }}.tail }}
""", 9
    yield "record", """struct P<A,B> { a: A, b: B }
struct S { store: P<u8,u8> = P<u8,u8> { a: 1, b: 2 }, tail: u8 }
pub fn main() -> u8 { S { tail: 9 }.tail }
""", 9
    yield "parameter", """fn f(m: Map<u8,u64> = Map.new<u8,u64>(), n: u8 = 9) -> u8 { n }
pub fn main() -> u8 { f() }
""", 9
    yield "plain", """fn keep<A: Copy>(x: A) -> A { x }
fn f(n: u8 = keep<u8>(9)) -> u8 { n }
pub fn main() -> u8 { f() }
""", 9
    yield "uninferred", """fn pick<A,B>(x: A, y: B) -> u8 { 9 }
fn f(n: u8 = pick<u8,u64>(1,2)) -> u8 { n }
pub fn main() -> u8 { f() }
""", None
    yield "comparison", """const X: u64 = 1
const Y: u64 = 2
struct S { flag: bool = X < Y, tail: u8 = 9 }
pub fn main() -> u8 { S {}.tail }
""", None
    yield "ordinary", """fn f(x: u8, y: u8) -> u8 { if x < y { y } else { x } }
pub fn main() -> u8 { f(1,9) }
""", 9


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--gpu", type=Path, default=v.DEFAULT_GPU)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=v.BUILD) as folder:
        requests, targets = [], []
        for name, text, expected in cases():
            root = Path(folder) / name
            file, = v.package(root, {"main.blood": text.encode()})
            for mode in ("dev", "release"):
                r = v.run(v.oracle(mode=mode), root, False)
                if expected is None:
                    reason = b"argument_arity_mismatch" if name == "uninferred" else b"field_default"
                    assert r.returncode == 1 and reason in r.stderr, (name, r.stderr)
                else:
                    assert r.returncode == 0, (name, r.stderr)
                    assert v.observe(root / ("cpu_" + mode))[0] == expected
            requests.append(f"{root}/gpu\t{file}\n")
            targets.append((root, expected))
        cmd = [v.ROOT / "bench/gpu.sh", "check", "timeout", "-s", "KILL", "120",
               args.gpu.resolve(), "--std", v.ROOT / "ref/blood/std", "--server"]
        result = subprocess.run(cmd, input="".join(requests), text=True, capture_output=True, check=True)
        for (root, expected), code in zip(targets, result.stdout.splitlines(), strict=True):
            assert code == str(int(expected is None)), (root.name, result.stderr)
            if expected is not None:
                assert v.observe(root / "gpu")[0] == expected, root.name
        print(f"{len(targets)} defaults and comparisons matched both oracle builds")


if __name__ == "__main__":
    main()
