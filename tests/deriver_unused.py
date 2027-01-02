"""bench/gpu.sh check python3 tests/deriver_unused.py [--gpu build/blood-gpu]
A derive that refuses is refused when main reaches it. A check refuses it always. Blood decides what is right:
each program goes through build --dev, build --release and check there, and through a build and --check here.
"""
import argparse
import subprocess as sp
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from deriver_real import BLOOD, CACHES, ROOT, STD

D = "@derive(std.EnumTag)\nstruct P { x: u64 }\n"
M = "pub fn main() -> u8 { 0 }\n"
TAG = "EnumTag expects an enum"
G = "fn g<T: std.EnumTag>(x: T) -> u64 { std.EnumTag.tag(x) }\n"
CALL = "fn call(f: fn(P) -> u64) -> u64 { f(P { x: 1 }) }\n"
W = """struct W<T> { v: T }
trait Num { fn num(x: Self) -> u64; }
impl<T: std.EnumTag> Num for W<T> { fn num(x: W<T>) -> u64 { 7 } }
fn n<T: Num>(x: T) -> u64 { Num.num(x) }
"""
PROGRAMS = {
    "unused":  D+M,
    "type_used_only":  D+"pub fn main() -> u8 { P { x: 0 }.x.to_u8() }\n",
    "direct":  D+"pub fn main() -> u8 { std.EnumTag.tag(P { x: 1 }).to_u8() }\n",
    "generic_bound":  D+"fn g<T: std.EnumTag>(x: T) -> u64 { std.EnumTag.tag(x) }\npub fn main() -> u8 { g(P { x: 1 }).to_u8() }\n",
    "bound_never_called_through":  D+"fn g<T: std.EnumTag>(x: T) -> u64 { 7 }\npub fn main() -> u8 { g(P { x: 1 }).to_u8() }\n",
    "from_unused_fn":  D+"fn f() -> u64 { std.EnumTag.tag(P { x: 1 }) }\n"+M,
    "from_unused_pub_fn":  D+"pub fn f() -> u64 { std.EnumTag.tag(P { x: 1 }) }\n"+M,
    "from_unused_chain":  D+"fn f() -> u64 { std.EnumTag.tag(P { x: 1 }) }\nfn h() -> u64 { f() }\n"+M,
    "from_dead_branch":  D+"pub fn main() -> u8 { if false { std.EnumTag.tag(P { x: 1 }).to_u8() } else { 0 } }\n",
    # main gets to the derive only through a dictionary or a function value.
    "generic_in_generic": D + G + "fn h<T: std.EnumTag>(x: T) -> u64 { g(x) }\npub fn main() -> u8 { h(P { x: 1 }).to_u8() }\n",
    "lambda": D + G + CALL + "pub fn main() -> u8 { call(|p| g(p)).to_u8() }\n",
    "lambda_in_unused_fn": D + G + CALL + "fn f() -> u64 { call(|p| g(p)) }\n" + M,
    "function_value": D + G + CALL + "fn k(p: P) -> u64 { g(p) }\npub fn main() -> u8 { call(k).to_u8() }\n",
    "conditional_impl": D + W + "pub fn main() -> u8 { n(W { v: P { x: 1 } }).to_u8() }\n",
    "conditional_impl_in_unused_fn": D + W + "fn f() -> u64 { n(W { v: P { x: 1 } }) }\n" + M,
    "two_refuse_one_used":  D+"@derive(std.Name)\nstruct Q { x: u64 }\npub fn main() -> u8 { std.EnumTag.tag(P { x: 1 }).to_u8() }\n",
}
# Limits and gaps of ours. Unused they pass. Used, the message says that the fault is not the program's.
T = """fn derive_t(s: std.meta.Schema) -> std.meta.DerivePlan {
    let n: u64 = 0
    while true { n = n + 1 }
    std.meta.DerivePlan.Refuse { field: "", reason: "never" }
}
@deriver(derive_t)
trait T { fn val(x: Self) -> u64; }
@derive(T)
struct S { x: u64 }
"""
OURS = {
    "endless_unused": (T + M, None),
    "endless_used": (T + "pub fn main() -> u8 { T.val(S { x: 1 }).to_u8() }\n", "which this compiler does not support"),
}
# More endless derives than the work of one compile allows, and a good one that main uses. In the first
# round the good one is kept. After the work is used up it never ran, and the message says so.
SPIN = T.split("@derive(T)")[0]
MANY = "".join(f"@derive(T)\nstruct S{k} {{ x: u64 }}\n" for k in range(40))
GOOD = "@derive(std.EnumTag)\nenum E { A, B }\n"
USE = "pub fn main() -> u8 { std.EnumTag.tag(E.B).to_u8() - 1 }\n"
TOGETHER = "exceeded the step limit of all derives together"
OURS["endless_40_good_first"] = (GOOD + SPIN + MANY + USE, None)
OURS["endless_40_good_last"] = (SPIN + MANY + GOOD + USE, TOGETHER)
# One operation on much text is as much work as many steps.
OURS["big_text"] = (T.replace("let n: u64 = 0", """let t: str = "abcdefgh"
    let n: u64 = 0
    while n < 17 { t = "${t}${t}"; n = n + 1 }
    let u: str = "${t}\"""").replace("while true { n = n + 1 }", "while true { if t == u { n = n + 1 } }") + M, None)


def oracle(job):
    folder, mode = job
    work = folder / mode
    work.mkdir()
    (work / "main.blood").write_text((folder / "main.blood").read_text())
    (work / "package.blood").write_text('Package { name: "u" }\n')
    sp.run(["git", "init", "-q", work], check=True)
    args = ["check"] if mode == "check" else ["build", f"--{mode}", "main", "-o", "out"]
    return sp.run([BLOOD, "--db", "s", *args], cwd=work, env=CACHES, capture_output=True).returncode == 0


def gpu(binary, folder, out):
    return sp.run([binary, "--std", STD, out, folder / "main.blood"], capture_output=True, text=True, timeout=60)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", type=Path, default=ROOT / "build" / "blood-gpu")
    binary = ap.parse_args().gpu.resolve()
    bad = []
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        folders = {}
        for name, text in {**PROGRAMS, **{k: v[0] for k, v in OURS.items()}}.items():
            folders[name] = Path(tmp) / name
            folders[name].mkdir()
            (folders[name] / "main.blood").write_text(text)
        jobs = [(folders[n], m) for n in PROGRAMS for m in ("dev", "release", "check")]
        with ThreadPoolExecutor(6) as pool:
            blood = dict(zip(jobs, pool.map(oracle, jobs)))
        for name in PROGRAMS:
            f = folders[name]
            built, checked = gpu(binary, f, f / "gpu"), gpu(binary, f, "--check")
            good = blood[f, "dev"] == blood[f, "release"] == (built.returncode == 0)
            good &= blood[f, "check"] == (checked.returncode == 0)
            for r in (built, checked):
                good &= r.returncode == 0 or (TAG in r.stderr and "derive refused at byte 8:" in r.stderr)
            if built.returncode == 0:
                good &= sp.run([f / "gpu"]).returncode == 0
            print("PASS" if good else "FAIL", name, built.stderr.strip() or "builds", "" if good else checked.stderr.strip())
            bad += [] if good else [name]
        for name, (_, want) in OURS.items():
            f = folders[name]
            built, checked = gpu(binary, f, f / "gpu"), gpu(binary, f, "--check")
            good = "does not support" in checked.stderr and (built.returncode == 0 if want is None else want in built.stderr)
            print("PASS" if good else "FAIL", name, built.stderr.strip() or "builds", "" if good else checked.stderr.strip())
            bad += [] if good else [name]
    total = len(PROGRAMS) + len(OURS)
    print(f"\nderiver_unused: {total - len(bad)}/{total} passed")
    raise SystemExit(bool(bad))


if __name__ == "__main__":
    main()
