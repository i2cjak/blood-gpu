"""Forms of main, built and in --check, each against Blood: bench/gpu.sh check python3 tests/main_forms.py --gpu build/blood-gpu
A plain main is read by plainSignature(), any other by signature(). Both have to give the same answers.
Without --gpu only Blood's own answers are checked."""
import argparse
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as v

# name: (source, exit code of the program or None when the build is refused, whether `check` accepts it)
FORMS = {
    "plain": ("pub fn main() -> u8 { 3 }", 3, True),
    "private": ("fn main() -> u8 { 3 }", 3, True),
    "nothing": ("pub fn main() { }", 0, True),
    "unit": ("pub fn main() -> () { }", 0, True),
    "param": ("pub fn main(a: u8) -> u8 { a }", None, True),
    "ret_u64": ("pub fn main() -> u64 { 3 }", None, True),
    "ret_bool": ("pub fn main() -> bool { true }", None, True),
    "ret_str": ('pub fn main() -> str { "a" }', None, True),
    "ret_struct": ("struct R { a: u8 }\npub fn main() -> R { R { a: 1 } }", None, True),
    "generic": ("pub fn main<T>() -> u8 { 3 }", None, True),
    "fails": ("enum E { A }\npub fn main() -> u8 fails {E} { 3 }", 3, True),
    "ensures": ("pub fn main() -> u8 ensures |r| r == 3 { 3 }", 3, True),
    "inline": ("@inline\npub fn main() -> u8 { 3 }", 3, True),
    "namespace": ("namespace a.b\npub fn main() -> u8 { 3 }", 3, True),
    "method": ("struct S { a: u8 }\nfn S.main(s: S) -> u8 { s.a }\npub fn main() -> u8 { S.main(S { a: 3 }) }", 3, True),
    "none": ("fn f() -> u8 { 3 }", None, True),
    "twice": ("pub fn main() -> u8 { 3 }\nfn main() -> u8 { 4 }", None, False),
    "twice_param": ("fn main(a: u8) -> u8 { a }\npub fn main() -> u8 { 3 }", None, False),
    "struct_too": ("struct main { a: u8 }\npub fn main() -> u8 { 3 }", None, False),
    # main may not be called. A build does not look at a function that is never reached.
    "called": ("fn f() -> u8 { main() }\npub fn main() -> u8 { 3 }", 3, False),
    "called_reached": ("fn f(a: bool) -> u8 { if a { main() } else { 3 } }\npub fn main() -> u8 { f(false) }", None, False),
    "helpers": ("fn f(a: u64) -> u64 { a + 1 }\npub fn main() -> u8 { f(2).to_u8() }\nfn g() { }", 3, True),
    "open": ("pub fn main( -> u8 { 3 }", None, False),
    "no_result": ("pub fn main() -> { 3 }", None, False),
    "no_arrow": ("pub fn main() u8 { 3 }", None, False),
    "bad_body": ("pub fn main() -> u8 { true }", None, False),
}
# What we still answer otherwise: nothing but main itself and tests may name a main without parameters.
KNOWN = {"called": (3, True), "called_reached": (3, True)}


def blood(job):
    folder, files = job
    build = v.run(v.oracle(), folder, check=False).returncode == 0
    code = subprocess.run([folder / "cpu_dev"], capture_output=True, timeout=30).returncode if build else None
    return code, v.run([str(v.CPU), "--db", "db", "check"], folder, check=False).returncode == 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path)
    gpu = parser.parse_args().gpu
    v.BUILD.mkdir(exist_ok=True)
    bad = known = 0
    with tempfile.TemporaryDirectory(dir=v.BUILD) as tmp:
        root = Path(tmp).resolve()
        jobs = [(root / n, v.package(root / n, {"main.blood": (s + "\n").encode()})) for n, (s, *_) in FORMS.items()]
        with ThreadPoolExecutor(4) as pool:
            for (name, (_, *want)), got in zip(FORMS.items(), pool.map(blood, jobs)):
                if tuple(want) != got:
                    bad += 1
                    print(f"FAIL {name}: Blood gives {got}, written down is {tuple(want)}")
        if gpu:
            asked = [(f"{d / 'gpu'}", f) for d, f in jobs] + [("--check", f) for _, f in jobs]
            run = subprocess.run([v.ROOT / "bench/gpu.sh", "check", "timeout", "-s", "KILL", "60", gpu.resolve(), "--server"],
                                 input="".join("\t".join(map(str, (o, *f))) + "\n" for o, f in asked), cwd=root, capture_output=True, text=True, check=True)
            answers = run.stdout.split()
            assert len(answers) == len(asked), run.stderr[-500:]
            for (name, (_, code, check)), (folder, _), built, checked in zip(FORMS.items(), jobs, answers, answers[len(jobs):]):
                ours = subprocess.run([folder / "gpu"], capture_output=True, timeout=30).returncode if built == "0" else None
                if name in KNOWN and (ours, checked == "0") == KNOWN[name]:
                    known += 1
                elif (ours, checked == "0") != (code, check):
                    bad += 1
                    print(f"FAIL {name}: {(ours, checked == '0')}, Blood {(code, check)}")
    print(f"main_forms: {len(FORMS)} forms, {bad} differ, {known} known to be accepted" + ("" if gpu else " (Blood only)"))
    return bad != 0


if __name__ == "__main__":
    sys.exit(main())
