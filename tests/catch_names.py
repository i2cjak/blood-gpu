"""Compare bare, qualified and destructured errors with Blood."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as v


def cases():
    for fields, value in [("", ""), ("code: u8", "code: 7")]:
        for name in ("Fault", "ns.Fault", ".Fault", "Other", "Fault { .. }",
                     "ns.Fault { .. }", "ns.Fault { code }", "ns.Fault => 2, Fault"):
            yield f"""namespace ns
struct Fault {{ {fields} }}
struct Other {{}}
fn bad() -> u8 fails {{ Fault }} {{ fail Fault {{ {value} }} }}
pub fn main() -> u8 {{ try {{ bad()? }} catch {{ {name} => 9 }} }}
"""
    for pattern in ("Tag.A", "ns.Tag.A", "A", ".A", "Tag", "ns.Tag"):
        yield f"""namespace ns
enum Tag {{ A }}
fn bad() -> u8 fails {{ Tag }} {{ fail Tag.A }}
pub fn main() -> u8 {{ try {{ bad()? }} catch {{ {pattern} => 7 }} }}
"""
    for pattern in ("F | G", "ns.F | ns.G", "F => 1, G", "ns.F => 1, ns.G"):
        yield f"""namespace ns
struct F {{}}
struct G {{}}
fn bad(x: bool) -> u8 fails {{ F, G }} {{ if x {{ fail F {{}} }} else {{ fail G {{}} }} }}
pub fn main() -> u8 {{ try {{ bad(false)? }} catch {{ {pattern} => 9 }} }}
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
