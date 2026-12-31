"""Exhaustiveness of enum pairs and nested enum fields, including missing cells."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as v


def variants(arms):
    yield arms
    for i in range(len(arms)):
        yield arms[:i] + arms[i + 1:]
    yield arms[:1] + arms


def cases():
    common = """enum A { X, Y }
enum B { L, R }
enum Wrap { Both { fst: A, snd: B }, End }
"""
    for expr, arms in [
        ("(A.X, B.R)", ["(.X, .L)", "(.X, .R)", "(.Y, .L)", "(.Y, .R)"]),
        ("(A.X, B.R)", ["(_, .L)", "(.X | .Y, .R)"]),
        ("(A.X, B.R)", ["(.X, .L) | (.Y, .L)", "(_, .R)"]),
        ("Wrap.Both { fst: A.Y, snd: B.R }",
         [".Both { fst: .X, .. }", ".Both { fst: .Y, .. }", ".End"]),
        ("Wrap.End", [".Both { snd: .L, .. }", ".Both { snd: .R, .. }", ".End"]),
    ]:
        for choices in variants(arms):
            body = ", ".join(f"{s} => {i+1}" for i, s in enumerate(choices))
            yield common + f"pub fn main() -> u8 {{ let target = {expr}; match target {{ {body} }} }}\n"
    for arms in variants([".Some(.Some(x)) => x", ".Some(.None) => 2", ".None => 3"]):
        yield "pub fn main() -> u8 { let x: Option<Option<u8>> = .Some(.Some(9)); match x { " + ", ".join(arms) + " } }\n"
    for arms in variants(["(.Some(x), .Some(y)) => x+y", "(.Some(x), .None) => x",
                          "(.None, .Some(y)) => y", "(.None, .None) => 0"]):
        yield """pub fn main() -> u8 {
    let x: Option<u8> = .Some(7)
    let y: Option<u8> = .Some(2)
    match (x,y) { """ + ", ".join(arms) + " } }\n"
    yield common + """pub fn main() -> u8 {
    match Wrap.End { .Both { fst: .X, .. } => 1, .Both { snd: .R, .. } => 2, .End => 3 }
}
"""
    yield common + """pub fn main() -> u8 {
    match (A.X, B.R) { (.X, _) if true => 1, (.Y, _) => 2 }
}
"""


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--gpu", type=Path, default=v.DEFAULT_GPU)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=v.BUILD) as folder:
        requests, expected = [], []
        for i, text in enumerate(cases()):
            root = Path(folder) / str(i)
            file, = v.package(root, {"main.blood": text.encode()})
            results = []
            for mode in ("dev", "release"):
                r = v.run(v.oracle(mode=mode), root, False)
                assert r.returncode in (0, 1), r.stderr
                if r.returncode:
                    assert b"syntax_error" not in r.stderr, (i, r.stderr)
                results.append(None if r.returncode else v.observe(root / ("cpu_" + mode)))
            assert results[0] == results[1], (i, results)
            expected.append((root, results[0]))
            requests.append(f"{root}/gpu\t{file}\n")
        cmd = [v.ROOT / "bench/gpu.sh", "check", "timeout", "-s", "KILL", "60",
               args.gpu.resolve(), "--server"]
        r = subprocess.run(cmd, input="".join(requests), capture_output=True, text=True, check=True)
        misses = []
        for (root, want), code in zip(expected, r.stdout.splitlines(), strict=True):
            assert code in ("0", "1")
            got = None if code == "1" else v.observe(root / "gpu")
            if got != want:
                misses.append((root.name, want, got))
        print(f"{len(expected)-len(misses)}/{len(expected)} matched both Blood builds", misses)
        return int(bool(misses))


if __name__ == "__main__":
    raise SystemExit(main())
