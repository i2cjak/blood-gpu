"""bench/gpu.sh check python3 tests/lookup.py [--gpu build/blood-gpu] [--count 1500] [--seed 1] [--std]

Which declaration does a name mean? Each program declares the same name in one to three places:
the root, a, a.b (the path of most callers), a.b.c below it, the type a.b.T, and an unrelated z.
A declaration is in the file of the caller, or in another one, there with a namespace line or as a
dotted name, and may be priv. The caller uses the short name or one with a path. Each declaration
returns a number of its own, so a wrong choice shows in the exit code, not only in the verdict.
Names are functions, or types with a method. With --std the types are called NotFound, which std
has in its prelude, and the GPU compiler loads std. Blood's --dev build decides.
"""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import random
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

PLACES = ["", "a", "a.b", "a.b.c", "a.b.T", "z"]
FORMS = ["same file", "namespace", "dotted"]
# The namespace line of the caller's file, and the path the caller is declared with there.
CALLERS = [("a.b", "", "a.b"), ("a", "", "a"), ("", "", ""), ("", "a.b.", "a.b"), ("q", "a.b.", "a.b"),
           ("a", "a.b.", "a.b"), ("a.b", "T.", "a.b.T"), ("", "a.b.T.", "a.b.T")]
HEADS = ["", "", "", "a.", "b.", "a.b.", "c.", "b.c.", "a.b.c.", "z.", "T.", "a.b.T."]

# A priv item of another file: its short name is there for the whole namespace, a path to it only for its own
# file, and x.method() finds no method that the type itself declares. Outside every namespace, x.method() finds
# none in the file of the type either. (what, the caller's file, its file)
PRIVATE = [
    ('fn ns short', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { f() }\n',
     'namespace a.b\npriv fn f() -> u64 { 7 }\n'),
    ('fn ns qual', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { a.b.f() }\n',
     'namespace a.b\npriv fn f() -> u64 { 7 }\n'),
    ('fn dot short', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { f() }\n',
     'priv fn a.b.f() -> u64 { 7 }\n'),
    ('fn dot qual', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { a.b.f() }\n',
     'priv fn a.b.f() -> u64 { 7 }\n'),
    ('fn ns rel', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { b.f() }\n',
     'namespace a.b\npriv fn f() -> u64 { 7 }\n'),
    ('fn root short', 'run',
     'pub fn run() -> u64 { f() }\n',
     'priv fn f() -> u64 { 7 }\n'),
    ('fn root from ab', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { f() }\n',
     'priv fn f() -> u64 { 7 }\n'),
    ('path fn, ns short', 'a.b.run',
     'pub fn a.b.run() -> u64 { f() }\n',
     'namespace a.b\npriv fn f() -> u64 { 7 }\n'),
    ('path fn, dot short', 'a.b.run',
     'pub fn a.b.run() -> u64 { f() }\n',
     'priv fn a.b.f() -> u64 { 7 }\n'),
    ('path fn, ns qual', 'a.b.run',
     'pub fn a.b.run() -> u64 { a.b.f() }\n',
     'namespace a.b\npriv fn f() -> u64 { 7 }\n'),
    ('type lit ns', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { N { v: 7 }.v }\n',
     'namespace a.b\npriv struct N { v: u64 }\nfn N.mark(x: N) -> u64 { x.v + 6 }\n'),
    ('type lit dot', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { N { v: 7 }.v }\n',
     'priv struct a.b.N { v: u64 }\nfn a.b.N.mark(x: a.b.N) -> u64 { x.v + 6 }\n'),
    ('type lit qual', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { a.b.N { v: 7 }.v }\n',
     'namespace a.b\npriv struct N { v: u64 }\nfn N.mark(x: N) -> u64 { x.v + 6 }\n'),
    ('type method ns', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { N { v: 1 }.mark() }\n',
     'namespace a.b\npriv struct N { v: u64 }\nfn N.mark(x: N) -> u64 { x.v + 6 }\n'),
    ('type method dot', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { N { v: 1 }.mark() }\n',
     'priv struct a.b.N { v: u64 }\nfn a.b.N.mark(x: a.b.N) -> u64 { x.v + 6 }\n'),
    ('type method path', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { N.mark(N { v: 1 }) }\n',
     'namespace a.b\npriv struct N { v: u64 }\nfn N.mark(x: N) -> u64 { x.v + 6 }\n'),
    ('type method root', 'run',
     'pub fn run() -> u64 { N { v: 1 }.mark() }\n',
     'priv struct N { v: u64 }\nfn N.mark(x: N) -> u64 { x.v + 6 }\n'),
    ('pub type priv method', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { N { v: 1 }.mark() }\n',
     'namespace a.b\npub struct N { v: u64 }\npriv fn N.mark(x: N) -> u64 { x.v + 6 }\n'),
    ('value of priv type', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { mk().mark() }\n',
     'namespace a.b\npriv struct N { v: u64 }\nfn N.mark(x: N) -> u64 { x.v + 6 }\npub fn mk() -> N { N { v: 1 } }\n'),
    ('type in sig', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { { let q: N = mk()\n q.v } }\n',
     'namespace a.b\npriv struct N { v: u64 }\nfn N.mark(x: N) -> u64 { x.v + 6 }\npub fn mk() -> N { N { v: 7 } }\n'),
    ('type in sig qual', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { { let q: a.b.N = mk()\n q.v } }\n',
     'namespace a.b\npriv struct N { v: u64 }\nfn N.mark(x: N) -> u64 { x.v + 6 }\npub fn mk() -> N { N { v: 7 } }\n'),
    ('qual path method', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { a.b.N.mark(mk()) }\n',
     'namespace a.b\npriv struct N { v: u64 }\nfn N.mark(x: N) -> u64 { x.v + 6 }\npub fn mk() -> N { N { v: 1 } }\n'),
    ('qual path method pub type', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { a.b.N.mark(mk()) }\n',
     'namespace a.b\npub struct N { v: u64 }\npriv fn N.mark(x: N) -> u64 { x.v + 6 }\npub fn mk() -> N { N { v: 1 } }\n'),
    ('short path priv method', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { N.mark(mk()) }\n',
     'namespace a.b\npub struct N { v: u64 }\npriv fn N.mark(x: N) -> u64 { x.v + 6 }\npub fn mk() -> N { N { v: 1 } }\n'),
    ('trait method', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { mk().mark() }\n',
     'namespace a.b\npriv struct N { v: u64 }\ntrait T { fn mark(x: Self) -> u64 }\nimpl T for N { fn mark(x: N) -> u64 { x.v + 6 } }\npub fn mk() -> N { N { v: 1 } }\n'),
    ('trait and own', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { mk().mark() }\n',
     'namespace a.b\npriv struct N { v: u64 }\nfn N.mark(x: N) -> u64 { x.v + 6 }\ntrait T { fn mark(x: Self) -> u64 }\nimpl T for N { fn mark(x: N) -> u64 { x.v + 9 } }\npub fn mk() -> N { N { v: 1 } }\n'),
    ('enum short', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { match N.B { v: 7 } { .A => { 1 }, .B { v } => { v } } }\n',
     'namespace a.b\npriv enum N { A, B { v: u64 } }\n'),
    ('enum qual', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { match a.b.N.B { v: 7 } { .A => { 1 }, .B { v } => { v } } }\n',
     'namespace a.b\npriv enum N { A, B { v: u64 } }\n'),
    ('enum method', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { N.A.mark() }\n',
     'namespace a.b\npriv enum N { A, B { v: u64 } }\nfn N.mark(x: N) -> u64 { 7 }\n'),
    ('const short', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { N }\n',
     'namespace a.b\npriv const N: u64 = 7\n'),
    ('const qual', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { a.b.N }\n',
     'namespace a.b\npriv const N: u64 = 7\n'),
    ('const root qual', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { a.b.N }\n',
     'priv const a.b.N: u64 = 7\n'),
    ('service short', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { provide { L } { V.g() } }\n',
     'namespace a.b\npriv service V { fn g() -> u64 }\npub layer L: V { fn g() -> u64 { 7 } }\n'),
    ('service qual', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { provide { L } { a.b.V.g() } }\n',
     'namespace a.b\npriv service V { fn g() -> u64 }\npub layer L: V { fn g() -> u64 { 7 } }\n'),
    ('layer qual', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { provide { a.b.L } { V.g() } }\n',
     'namespace a.b\nservice V { fn g() -> u64 }\npriv layer L: V { fn g() -> u64 { 7 } }\n'),
    ('fn value qual', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { { let g: fn() -> u64 = a.b.f\n g() } }\n',
     'namespace a.b\npriv fn f() -> u64 { 7 }\n'),
    ('plain method', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { mk().mark() }\n',
     'namespace a.b\npub struct N { v: u64 }\nfn N.mark(x: N) -> u64 { 7 }\npub fn mk() -> N { N { v: 1 } }\n'),
    ('generic method', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { mk().mark() }\n',
     'namespace a.b\npriv struct N<T> { v: T }\nfn N.mark<T>(x: N<T>) -> u64 { 7 }\npub fn mk() -> N<u64> { N { v: 1 } }\n'),
    ('mut method', 'a.b.run',
     'namespace a.b\npub fn run() -> u64 { { let q = mk()\n q.up()\n q.v } }\n',
     'namespace a.b\npriv struct N { v: u64 }\nfn N.up(mut x: N) { x.v = 7 }\npub fn mk() -> N { N { v: 1 } }\n'),
    ('own file, root, x.method()', 'run',
     'priv struct N { v: u64 }\nfn N.mark(x: N) -> u64 { x.v }\npub fn run() -> u64 { let n = N { v: 7 }\n n.mark() }\n',
     'fn unused() -> u64 { 1 }\n'),
    ('own file, root, T.method(x)', 'run',
     'priv struct N { v: u64 }\nfn N.mark(x: N) -> u64 { x.v }\npub fn run() -> u64 { let n = N { v: 7 }\n N.mark(n) }\n',
     'fn unused() -> u64 { 1 }\n'),
    ('own file, root, method and trait', 'run',
     'priv struct N { v: u64 }\nfn N.mark(x: N) -> u64 { x.v }\ntrait T { fn mark(x: Self) -> u64 }\nimpl T for N { fn mark(x: N) -> u64 { x.v + 2 } }\npub fn run() -> u64 { let n = N { v: 7 }\n n.mark() }\n',
     'fn unused() -> u64 { 1 }\n'),
    ('own file, root, trait', 'run',
     'priv struct N { v: u64 }\ntrait T { fn mark(x: Self) -> u64 }\nimpl T for N { fn mark(x: N) -> u64 { x.v + 2 } }\npub fn run() -> u64 { let n = N { v: 7 }\n n.mark() }\n',
     'fn unused() -> u64 { 1 }\n'),
    ('own file, root, enum', 'run',
     'priv enum N { A, B }\nfn N.mark(x: N) -> u64 { 7 }\npub fn run() -> u64 { N.A.mark() }\n',
     'fn unused() -> u64 { 1 }\n'),
    ('own file, namespace, x.method()', 'app.run',
     'namespace app\npriv struct N { v: u64 }\nfn N.mark(x: N) -> u64 { x.v }\npub fn run() -> u64 { let n = N { v: 7 }\n n.mark() }\n',
     'fn unused() -> u64 { 1 }\n'),
    ('own file, namespace, method and trait', 'app.run',
     'namespace app\npriv struct N { v: u64 }\nfn N.mark(x: N) -> u64 { x.v }\ntrait T { fn mark(x: Self) -> u64 }\nimpl T for N { fn mark(x: N) -> u64 { x.v + 2 } }\npub fn run() -> u64 { let n = N { v: 7 }\n n.mark() }\n',
     'fn unused() -> u64 { 1 }\n'),
    ('own file, dotted, x.method()', 'run',
     'priv struct a.N { v: u64 }\nfn a.N.mark(x: a.N) -> u64 { x.v }\npub fn run() -> u64 { let n = a.N { v: 7 }\n n.mark() }\n',
     'fn unused() -> u64 { 1 }\n'),
]


def join(path, name):
    return f"{path}.{name}" if path else name


def program(rng, std):
    types = std or rng.random() < 0.4
    name = "NotFound" if std else "N" if types else "f"
    space, prefix, path = rng.choice(CALLERS)
    places = rng.sample(PLACES[:4] + PLACES[5:] if types else PLACES, rng.choice([1, 2, 2, 3]))
    own, others, what = [], {}, []
    for place in places:
        form, priv = rng.choice(FORMS), rng.choice(["", "", "priv "])
        code = PLACES.index(place) + 11
        # A type has no namespace of its own to write in a namespace line.
        if form == "namespace" and place not in ("", "a.b.T"):
            where, spaced = "", f"namespace {place}\n"
        else:
            where, spaced = place, ""
        whole = join(where, name)
        text = f"{priv}struct {whole} {{ v: u64 }}\nfn {whole}.mark(x: {join(place, name)}) -> u64 {{ x.v + {code} }}\n" \
            if types else f"{priv}fn {whole}() -> u64 {{ {code} }}\n"
        if form == "same file":
            own.append(text)
        else:
            others[f"d{len(others)}.blood"] = spaced + text
        what.append(f"{priv}{place or 'root'} ({form})")
    head = rng.choice(HEADS)
    call = f"{head}{name} {{ v: 1 }}.mark()" if types else f"{head}{name}()"
    caller = (f"namespace {space}\n" if space else "") + "".join(own) \
        + f"pub fn {prefix}run() -> u64 {{ {call} }}\n"
    files = {"main.blood": f"pub struct a.b.T {{ t: u64 }}\npub fn main() -> u8 {{ {join(path, 'run')}().to_u8() }}\n",
             "caller.blood": caller, **others}
    return files, f"{call} in {join(path, 'run')}, file of {space or 'root'}: {', '.join(what)}"


def upstream(folder, files):
    V.package(folder, {n: t.encode() for n, t in files.items()})
    built = V.run(V.oracle(), folder, False)
    if built.returncode:
        return "refused", (built.stderr or built.stdout).decode(errors="replace").split("\n")[0]
    return V.observe(folder / "cpu_dev")[0], ""


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    parser.add_argument("--count", type=int, default=1500)
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--std", action="store_true")
    parser.add_argument("--keep", type=Path, help="write the programs that differ to this folder")
    args = parser.parse_args()
    gpu, rng = V.resolve_cli_path(args.gpu), random.Random(args.seed)
    programs, seen = [], set()
    for what, run, caller, other in PRIVATE:
        programs.append(({"main.blood": f"pub fn main() -> u8 {{ {run}().to_u8() }}\n", "c.blood": caller,
                          "d.blood": other}, what))
    args.count += len(programs)
    while len(programs) < args.count:
        files, what = program(rng, args.std)
        key = tuple(files.items())
        if key not in seen:
            seen.add(key)
            programs.append((files, what))
    bad, tally = 0, Counter()
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp, ThreadPoolExecutor(min(12, os.cpu_count() or 1)) as pool:
        folders = [Path(tmp, str(i)) for i in range(len(programs))]
        for folder in folders:
            folder.mkdir()
        wants = list(pool.map(lambda x: upstream(x[0], x[1][0]), zip(folders, programs)))
        flags = ["--std", V.library()] if args.std else []
        server = subprocess.Popen([gpu, *flags, "--server"], cwd=ROOT, text=True, stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        for folder, (files, what), (want, why) in zip(folders, programs, wants):
            code = V.resident(server, [folder / n for n in files])
            got = V.observe(folder / "gpu")[0] if code == 0 else "refused"
            tally["refused" if want == "refused" else "run"] += 1
            if got != want:
                bad += 1
                print(f"DIFF Blood {want}, GPU {got}: {what} {why[:150]}", flush=True)
                if args.keep:
                    at = args.keep / str(bad)
                    at.mkdir(parents=True, exist_ok=True)
                    for n, t in files.items():
                        (at / n).write_text(t)
        server.stdin.close()
        server.wait(30)
    print(f"lookup: {len(programs) - bad} of {len(programs)} agree; Blood runs {tally['run']} and refuses {tally['refused']}")
    return bad > 0


if __name__ == "__main__":
    sys.exit(main())
