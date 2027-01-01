"""The table of types that met a Copy bound is shared by all workers and cleared for every compile.

Same verdict and same bytes in repeated compiles, more types than the table holds, and no type
that is Copy in one request of a server counts in the next. Verdicts and results are Blood's."""
import argparse
import subprocess as sp
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V  # noqa: E402

ROUNDS = 20
HEAD = "@derive(Copy)\nstruct P { a: u64, b: u64 }\n"
ONE = "fn one<T: std.Copy>(x: T) -> u64 { 1 }\n"


def shared(functions, extra=""):
    """Every function asks for the same types, so many workers look them up and store them at once."""
    text = HEAD + "@derive(Copy)\nstruct W<T> { x: Option<(T, P)>, y: Option<(P, T)> }\n" + ONE + extra
    calls = " s += one(p) + one((p, 1u8)) + one((x, p)) + one(w) + one(Option.Some(w)) + one([p, p])\n"
    for i in range(functions):
        text += f"fn g{i}(x: u64) -> u64 {{\n let p = P {{ a: x, b: {i} }}\n let w: W<W<P>> = W {{ x: .None, y: .None }}\n let s: u64 = 0\n{calls} s\n}}\n"
    adds = "".join(f" t += g{i}({i})\n" for i in range(0, functions, functions // 16))
    if extra:
        adds += " t += wrong()\n"
    return text + f"pub fn main() -> u8 {{\n let t: u64 = 0\n{adds} (t % 251).to_u8()\n}}\n"


def many(types, bad=None):
    """One struct for each call, each with a struct inside so that it has to be looked at."""
    text = HEAD + ONE
    for i in range(types):
        text += ("" if i == bad else "@derive(Copy)\n") + f"struct S{i} {{ p: P, n: u64 }}\n"
    for i in range(0, types, 10):
        body = "".join(f" s += one(S{j} {{ p: p, n: {j} }})\n" for j in range(i, min(types, i + 10)))
        text += f"fn g{i}() -> u64 {{\n let p = P {{ a: 1, b: 2 }}\n let s: u64 = 0\n{body}{body} s\n}}\n"
    adds = "".join(f" t += g{i}()\n" for i in range(0, types, 10))
    return text + f"pub fn main() -> u8 {{\n let t: u64 = 0\n{adds} (t % 251).to_u8()\n}}\n"


def pair(use):
    """The same text twice, and only the first X is Copy: every item and type has the same number in both."""
    text = "{}\nstruct X {{ p: P }}\n@derive(Copy)\nstruct W<T> {{ x: T, p: P }}\n"
    tail = ONE + f"pub fn main() -> u8 {{\n let x = X {{ p: P {{ a: 1, b: 2 }} }}\n one({use}).to_u8()\n}}\n"
    return [HEAD + text.format(mark) + tail for mark in ("@derive(Copy)", "//derive(Copy)")]


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--gpu", type=Path, default=ROOT / "build/blood-gpu")
    gpu = ap.parse_args().gpu.resolve()
    broken = "struct N { p: P }\nfn wrong() -> u64 { one(N { p: P { a: 1, b: 2 } }) }\n"
    cases = {"shared": shared(1200), "shared-refused": shared(1200, broken),
             "full": many(3000), "full-refused": many(3000, 2711)}
    pairs = {f"pair{i}": pair(use) for i, use in enumerate(("x", "(x, 1u8)", "W { x: x, p: P { a: 1, b: 2 } }", "[x]"))}
    for name, two in pairs.items():
        cases[name + "-copy"], cases[name + "-not"] = two
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        files, want = {}, {}
        for name, text in cases.items():
            folder = Path(tmp, name).resolve()
            folder.mkdir()
            files[name] = V.package(folder, {"main.blood": text.encode()})[0]
            blood = V.run(V.oracle(), folder, False)
            want[name] = V.observe(folder / "cpu_dev") if blood.returncode == 0 else None
            assert (want[name] is None) == name.endswith(("refused", "not")), (name, blood.stderr[:300])
        order = [n for n in cases if not n.startswith("pair")] * ROUNDS
        order += [n + end for _ in range(ROUNDS) for n in pairs for end in ("-copy", "-not", "-copy")]
        for std in ([], ["--std", str(V.library())]):
            asked = "".join(f"{files[n].parent / str(k)}\t{files[n]}\n" for k, n in enumerate(order))
            done = sp.run([gpu, *std, "--server"], input=asked, capture_output=True, text=True, timeout=300)
            codes, told = done.stdout.split(), done.stderr.splitlines()
            assert len(codes) == len(order), (done.returncode, done.stderr[-300:])
            assert len(told) == codes.count("1"), done.stderr[-300:]
            told, first = iter(told), {}
            for k, (name, code) in enumerate(zip(order, codes, strict=True)):
                image = files[name].parent / str(k)
                got = image.read_bytes() if code == "0" else next(told)
                assert (code == "0") == (want[name] is not None), (std, k, name, code, got if code != "0" else "")
                assert first.setdefault(name, got) == got, (std, k, name, "differs from its first compile")
                if code == "0":
                    if first[name] is got:
                        assert V.observe(image) == want[name], (std, name)
                    image.unlink()
    print(f"copy_table: {len(cases)} programs, {len(order)} compiles each with and without --std, as in Blood")


if __name__ == "__main__":
    main()
