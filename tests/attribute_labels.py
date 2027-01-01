"""bench/gpu.sh check python3 tests/attribute_labels.py [--gpu build/blood-gpu]

Compare the names, labels and values of attributes with both Blood modes, without and with std.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as v


ACCEPT = (
    '',
    'short: "n", help: "a (b)"',
    'type: 1',
    'r#mut: 1',
    'view: 1',
    'flag, x: true',
    'a: .Ok',
    '.Ok',
    '1,',
    'x: 1\ny: 2',
    'a: r#"foo"#',
    'a: "a, b: ."',
)
REJECT = (
    'short: "n", .: "a (b)"',
    '.: 1',
    '42: 1',
    'mut: 1',
    'move: 1',
    'if: 1',
    '"x": 1',
    'a.b: 1',
    '(x): 1',
    ': 1',
    'a:',
    'a:: 1',
    'a:\nb: 2',
    'a: , b: 2',
    ',1',
    '1,,2',
    'a: x: 2',
    'a: 1 b: 2',
    '_: 1',
    'fn: 1',
    'true: 1',
)

# With std loaded every name is known. {} stands where the attribute goes.
HEAD = """pub trait Mark { fn mark(x: Self) -> u8 }
const K: u8 = 3
fn hex(x: u8) -> u8 { x }
service Sv { fn op() -> u8 }
type NZ = u64 where self != 0
"""
MAIN = "pub fn main() -> u8 { 7 }\n"
PLACES = {
    "field": "struct A { {} n: u8 }\nfn A.go(a: A) -> u8 { 1 }\n",
    "head": "{}\nstruct A { n: u8 }\nfn A.go(a: A) -> u8 { 1 }\n",
    "variant": "enum E { {} One, Two { a: u8 } }\n",
    "payload": "enum E { One, Two { {} a: u8 } }\n",
    "param": "fn g({} a: u8) -> u8 { a }\n",
}
VALUES = ('-3', '- 3', '0x1F', '0b11', '0o7', '1_000', '""', '"a$$b"', '"""\n x\n"""', 'r"ab"', 'r#"a"b"#', 'false', '(3)',
          '.One', 'self', 'K', 'hex', 'Mark', 'A', 'A.go', 'Sv', 'NZ', 'Option', 'std.Show', 'std.text.trim', 'std.Vec.push',
          'std.u8.MAX')
BAD_VALUES = ('3u8', '1.5', '1e3', "'a'", '"x${K}"', 'b"ab"', 'c"ab"', '-K', 'Scale', 'str', 'bool', 'Self', 'T', 'std', 'None',
              '.One(1)', '.One.Two', 'hex()', 'hex + K', '[K]', '{ K }', '|q| q', '"a" "b"', '3 4', 'hex$K', '$hex', 'hex K',
              'fn', 'Mark.mark', 'Sv.op', 'std.nope', 'nope.hex')
ARGUMENTS = ('', '"x"', '3', '-3', '.One', 'Scale', '(a)', '(3), a', '"x", a', 'a: 3,', 'a: 3\n b: 4', 'a\n b', 'a: 3\n, b',
             'a:\n 3', 'text\n: 3', 'true', 'self', 'std', 'r#if', 'r#if: 3')
BAD_ARGUMENTS = ('a.b', '[a]', '$a', 'a b', 'a: 3, "x"', '3, 4', 'a, .One', 'if', '_', 'Self', 'self: 3', 'region: 3', 'a: 3,, b')


def with_std():
    """(source, whether Blood takes it)"""
    for values, good in ((VALUES, True), (BAD_VALUES, False)):
        yield from ((HEAD + PLACES["field"].replace("{}", f"@Mark(key: {v})") + MAIN, good) for v in values)
    for arguments, good in ((ARGUMENTS, True), (BAD_ARGUMENTS, False)):
        yield from ((HEAD + PLACES["field"].replace("{}", f"@Mark({a})") + MAIN, good) for a in arguments)
    for place in PLACES.values():
        for text, good in (("@Mark", True), ("@Mark(key: hex)", True), ('@std.Name(text: "x")', True), ("@Nope", False),
                           ("@nope.Mark(hex)", False), ("@Mark(key: Scale)", False), ("@Mark(key: hex$K)", False)):
            yield HEAD + place.replace("{}", text) + MAIN, good
    yield '@derive(std.FromName)\nenum E { @std.Name(text: "one") One, Two }\n' + MAIN, True
    yield 'namespace tool\nstruct Options { @cli.Arg(short: "n", help: "a") a: u64 }\n' + MAIN, True
    yield 'extern service S { fn read(fd: i32, @ptr mut b: [u8]) -> i64 = "read" }\n' + MAIN, True
    for at in ("struct Q<T%s> { v: T }\n", "fn z() -> u8 { 1 %s }\n"):
        yield from ((at % c + MAIN, False) for c in "\\`#$~")
    yield "// \\ ` # $\nfn z() -> str { \"\\\\ ` # $\" }\nfn r#if() -> u8 { 1 }\n" + MAIN, True


def blood(root, good):
    """Whether both modes of Blood judge the package like this."""
    for mode in ("dev", "release"):
        r = v.run(v.oracle(mode=mode), root, False)
        if (r.returncode == 0) != good or (good and v.observe(root / ("cpu_" + mode))[0] != 7):
            return f"{mode}: {r.returncode} {r.stderr.decode(errors='replace')[:200]}"
    return None


def std_cases(folder, gpu):
    cases = list(with_std())
    roots = [folder / f"std{i}" for i in range(len(cases))]
    files = [v.package(root, {"main.blood": text.encode()})[0] for root, (text, _) in zip(roots, cases)]
    with ThreadPoolExecutor(6) as pool:
        said = list(pool.map(blood, roots, [good for _, good in cases]))
    assert not any(said), [(text, s) for (text, _), s in zip(cases, said) if s][:5]
    if not gpu:
        print(f"{len(cases)} cases judged as expected by both Blood builds")
        return
    r = subprocess.run([v.ROOT / "bench/gpu.sh", "check", "timeout", "-s", "KILL", "120", gpu.resolve(), "--std",
                        v.library(), "--server"], input="".join(f"{root}/gpu\t{file}\n" for root, file in zip(roots, files)),
                       text=True, capture_output=True, check=True)
    wrong = []
    for root, (text, good), code in zip(roots, cases, r.stdout.splitlines(), strict=True):
        if code != str(int(not good)) or (good and v.observe(root / "gpu")[0] != 7):
            wrong.append((text.removeprefix(HEAD).removesuffix(MAIN), good, code))
    assert not wrong, (len(wrong), wrong)
    print(f"{len(cases)} attribute cases with std matched both Blood builds")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--gpu", type=Path, default=v.DEFAULT_GPU)
    parser.add_argument("--blood", action="store_true", help="ask only Blood about the cases with std")
    args = parser.parse_args()
    v.BUILD.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=v.BUILD) as folder:
        std_cases(Path(folder), None if args.blood else args.gpu)
        if args.blood:
            return
        requests = []
        for i, arg in enumerate(ACCEPT + REJECT):
            root = Path(folder) / str(i)
            text = f"""namespace cli
struct Options {{ @cli.Arg({arg}) a: u64 }}
pub fn main() -> u8 {{ 7 }}
"""
            file, = v.package(root, {"main.blood": text.encode()})
            for mode in ("dev", "release"):
                r = v.run(v.oracle(mode=mode), root, False)
                if i < len(ACCEPT):
                    assert r.returncode == 0 and v.observe(root / ("cpu_" + mode))[0] == 7, (arg, r.stderr)
                else:
                    assert r.returncode == 1 and b"syntax_error" in r.stderr, (arg, r.stderr)
            requests.append(f"{root}/gpu\t{file}\n")
        cmd = [v.ROOT / "bench/gpu.sh", "check", "timeout", "-s", "KILL", "120",
               args.gpu.resolve(), "--server"]
        r = subprocess.run(cmd, input="".join(requests), text=True, capture_output=True, check=True)
        for i, (arg, code) in enumerate(zip(ACCEPT + REJECT, r.stdout.splitlines(), strict=True)):
            assert code == str(int(i >= len(ACCEPT))), (arg, code, r.stderr)
            if code == "0":
                assert v.observe(Path(folder) / str(i) / "gpu")[0] == 7, arg
        print(f"{len(requests)} field attribute cases matched both Blood builds")

        # Both attributes below occur in the runtime. The intrinsic is the
        # preceding function's body and does not annotate the following type.
        lib = Path(folder) / "lib"
        lib.mkdir()
        (lib / "abi.blood").write_text(
            'fn size<T>() -> u64 = @intrinsic("size_of")\n'
            '@derive(Copy) pub struct Plain { bits: u64 }\n'
            '@lang("c_long") pub struct Word { bits: u64 }\n')
        app = Path(folder) / "app.blood"
        app.write_text('pub fn main() -> u8 { let x = Plain { bits: 40 }\n'
                       'let y = Word { bits: 2 }\n (x.bits + y.bits).to_u8() }\n')
        out = Path(folder) / "out"
        subprocess.run([*cmd[:-1], "--std", lib, out, app], check=True)
        assert v.observe(out) == (42, b"", b"")
        print("retained attributes: 42")


if __name__ == "__main__":
    main()
