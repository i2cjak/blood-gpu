#!/usr/bin/env python3
"""An if or a match of the library that asks for the system becomes the branch for Linux.

That happens in std alone, so a copy of the library with one more file holds the branches. A program
prints what each gives. With --blood, Blood runs the same program in both modes and must print the same.
tests/std_branches.py [--gpu BIN] [--blood]"""
import argparse, shutil, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

CHECK = """namespace std.rt;

priv linear struct CheckTok { n: u64 }
priv fn check_use(move t: CheckTok) -> u64 { let CheckTok { n } = move t; n }

priv fn check_else_if(n: u64) -> u64 {
    if n == 0 { 1 } else if std.os.target() is .MacOs { 2 } else if std.os.target() is .Linux { 3 + n } else { 4 }
}
priv fn check_first_of_chain(n: u64) -> u64 {
    if std.os.target() is .Windows { 1 } else if n > 5 { 2 } else if std.os.linux() { 3 } else { 4 }
}
priv fn check_value(n: u64) -> u64 {
    let a = 100 + if std.os.linux() { let k = n * 2; k + 1 } else { 7 } * 10
    let b: (u64, u64) = match std.os.target() { .MacOs => (n, 1), .Linux => (n + 1, 2), _ => (0, 3) }
    a + b.0 * 1000 + b.1 * 100000
}
priv fn check_argument(n: u64) -> u64 {
    check_else_if(if std.os.target() is .Linux { n + 1 } else { 0 }) + match std.os.target() { .Linux => n, _ => 50 }
}
priv fn check_guard(n: u64) -> u64 {
    match std.os.target() { .Linux if n > 5 => 1, .Linux => 2, _ => 3 }
}
priv fn check_other_guard(n: u64) -> u64 {
    match std.os.target() { .MacOs if n > 5 => 1, .Linux => 2, _ => 3 }
}
priv fn check_either(n: u64) -> u64 {
    let a = if std.os.target() is .Linux | .MacOs { n } else { 90 }
    let b = match std.os.target() { .Windows | .Wasm => 80, .MacOs | .Linux => n * 3 }
    a * 100 + b
}
priv fn check_no_else(n: u64) -> u64 {
    let sum = n
    if std.os.target() is .MacOs { sum += 1000 }
    if std.os.target() is .Linux { sum += 10 }
    if !std.os.linux() { return 77 }
    match std.os.target() { .Windows => { sum += 5000 }, _ => { sum += 100 } }
    sum
}
priv fn check_only_other(n: u64) -> u64 {
    match std.os.target() { .MacOs => 1, .Windows => 2, _ => n + 3 }
}
priv fn check_loop(n: u64) -> u64 {
    let sum: u64 = 0
    for i in 0u64..n {
        if std.os.target() is .Linux { if i == 2 { continue } } else { break }
        match std.os.target() { .Linux => { if i == 6 { break }; sum += i }, _ => { return 9 } }
    }
    sum
}
priv fn check_nested(n: u64) -> u64 {
    if std.os.linux() { match std.os.target() { .Linux => { if n > 1 { if std.os.macos() { 1 } else { 20 + n } } else { 2 } }, _ => 3 } } else { 4 }
}
priv fn check_linear(n: u64) -> u64 {
    let t = CheckTok { n: n }
    let u = CheckTok { n: n + 1 }
    let a = if std.os.target() is .Linux { check_use(move t) } else { check_use(move t) + 50 }
    let b = match std.os.target() { .MacOs => check_use(move u) + 60, _ => check_use(move u) }
    a * 100 + b
}
pub fn std.mem.branch_check(n: u64) -> str {
    let a = "${check_else_if(n)} ${check_first_of_chain(n)} ${check_value(n)} ${check_argument(n)}"
    let b = "${check_guard(n)} ${check_other_guard(n)} ${check_either(n)} ${check_no_else(n)}"
    "$a $b ${check_only_other(n)} ${check_loop(n)} ${check_nested(n)} ${check_linear(n)}"
}
"""
MAIN = """fn main() -> u8 needs { std.sys.Stdio } fails { std.sys.IoError } {
    for n in [0u64, 1, 5, 6, 9] { std.sys.Stdio.write_out("${std.mem.branch_check(n)}\\n")? }
    0
}
"""
# An arm that can never be reached: a wildcard before the arm for Linux.
FIRST = "priv fn check_any_first() -> u64 { match std.os.target() { _ => 1, .Linux => 2 } }\n"


def expected():
    lines = []
    for n in (0, 1, 5, 6, 9):
        chain = lambda v: 3 + v if v else 1
        lines.append([chain(n), 2 if n > 5 else 3, 100 + (2 * n + 1) * 10 + (n + 1) * 1000 + 200000, chain(n + 1) + n,
                      1 if n > 5 else 2, 2, n * 100 + n * 3, n + 110,
                      n + 3, sum(i for i in range(min(n, 6)) if i != 2), 20 + n if n > 1 else 2, n * 100 + n + 1])
    return "".join(" ".join(map(str, line)) + "\n" for line in lines)


def library(home):
    shutil.copytree(V.library(), home / "std")
    (home / "std/rt/branch_check.blood").write_text(CHECK)


def right(name, ran, want):
    ok = (ran.returncode, ran.stdout, ran.stderr) == (0, want, "")
    print(f"{name}: " + ("right" if ok else f"WRONG {ran.returncode}\n{ran.stdout}{ran.stderr[:200]}\nwanted\n{want}"))
    return ok


def blood(home, want):
    library(home)
    (home / "app").mkdir()
    (home / "workspace.blood").write_text('Workspace { members: ["std", "app"] }\n')
    (home / "app/package.blood").write_text('Package { name: "app", entry: "app.main" }\n')
    (home / "app/main.blood").write_text("namespace app\n" + MAIN)
    subprocess.run(["git", "init", "-q", str(home)], check=True)

    def tool(*args):
        ran = subprocess.run([str(V.SHARED_ROOT / ".local/blood"), "--db", "st", *args], cwd=home, capture_output=True, text=True, timeout=300)
        return ran.returncode, ran.stdout + ran.stderr

    code, text = tool("load", ".")
    ok = code == 0
    for mode in ("dev", "release") if ok else ():
        code, text = tool("build", f"--{mode}", "app.main", "-o", mode)
        if code:
            ok = False
            break
        ok &= right(f"Blood {mode}", subprocess.run([str(home / mode)], capture_output=True, text=True, timeout=60), want)
    if code:
        print("Blood does not build it:", text[-2000:])
        return False
    (home / "std/rt/branch_check.blood").write_text(CHECK + FIRST)
    code, text = tool("load", ".")
    refused = code != 0 and "check_any_first" in text
    print("Blood, wildcard first: " + ("refused" if refused else "WRONG, accepted\n" + text[-600:]))
    return ok and refused


def main():
    args = argparse.ArgumentParser()
    args.add_argument("--gpu", default=str(ROOT / "build/blood-gpu"))
    args.add_argument("--blood", action="store_true")
    args = args.parse_args()
    want = expected()
    with tempfile.TemporaryDirectory(dir=ROOT / "build", prefix="branches_") as home:
        home = Path(home)
        if args.blood:
            return not blood(home, want)
        library(home)
        (home / "main.blood").write_text(MAIN)
        made = subprocess.run([str(Path(args.gpu).resolve()), "--std", str(home / "std"), str(home / "out"), str(home / "main.blood")],
                              capture_output=True, text=True, timeout=300)
        if not (home / "out").exists():
            print("refused", made.stdout[-1000:], made.stderr[-1000:])
            return True
        return not right("compiled", subprocess.run([str(home / "out")], capture_output=True, text=True, timeout=60), want)


if __name__ == "__main__":
    sys.exit(main())
