"""Run with bench/gpu.sh check python3 tests/cstr.py [--gpu BIN] [--base PARENT].

Compare the literal bytes through write(2), including the trailing NUL. Keep
invalid and valid requests on the same server to check recovery.
"""
import argparse
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

# Interior source spelling and expected bytes, excluding the terminator.
VALID = [
    ("", b""), ("x", b"x"), ("é", "é".encode()), ("a\nb", b"a\nb"),
    (r"\n", b"\n"), (r"\r", b"\r"), (r"\t", b"\t"), (r"\x41", b"A"),
    (r"\x41\x7f", b"A\x7f"), (r"\u{e9}", "é".encode()),
    (r"\u{1F4A9}", "💩".encode()), (r"\n\r\t", b"\n\r\t"),
    (r'\"', b'"'), (r"\\", b"\\"), ("$$", b"$"), ("$1", b"$1"), ("$", b"$"),
    ("a" * 513, b"a" * 513),
]
INVALID = ["\0", r"\0", r"\x00", r"\u{0}", r"\x80", r"\xff", r"a\0b", r"a\x00b", r"a\u{0}b", r"\q", r"\$",
           "$a", "${x}", r"\b", r"\u{d800}", r"\u{110000}", r"\x4", r"\u{}"]
HEADER = '''shareable extern service Raw {
    fn write(fd: i32, p: std.ffi.CStr, n: u64) -> i64 = "write"
}
'''


def compile_requests(gpu, requests):
    server = subprocess.run([gpu, "--std", ROOT / "ref/blood/std", "--server"],
                            input="".join(requests), capture_output=True, text=True,
                            timeout=120, check=True)
    codes = re.findall(r"^\d+$", server.stdout, re.M)
    assert len(codes) == len(requests), server.stderr[:400]
    return codes


def depth(gpu, folder, generic, shape):
    # A parameter takes the leaf path, while both string forms take the
    # recursive Part path. Compare each existing shape against itself.
    ty = "str" if shape == "text" else "std.ffi.CStr"
    mode = "move " if shape == "text" else ""
    identity = ("fn ident<T>(move x: T) -> T { x }" if generic else
                f"fn ident({mode}x: {ty}) -> {ty} {{ x }}")
    expr = {"text": '"x"', "parameter": "value", "cstr": 'c"x"'}[shape]
    literal = shape == "cstr"
    requests = []
    for n in range(209):  # include depths beyond the 200-level guard
        source = folder / f"nested{n}.blood"
        main = ('provide { Raw } { if Raw.write(1, nested(c"y"), 2) == 2 { 42 } else { 1 } }'
                if literal else "42")
        source.write_text(HEADER + identity + "\n"
                          f"fn nested(value: {ty}) -> {ty} {{ {expr} }}\n"
                          f"pub fn main() -> u8 {{ {main} }}\n")
        requests.append(f"{folder / str(n)}\t{source}\n")
        expr = f"ident({expr})"
    codes = compile_requests(gpu, requests)
    count = codes.count("0")
    assert 1 < count < len(codes) and codes == ["0"] * count + ["1"] * (len(codes) - count), codes
    if literal:
        for n in range(count):
            got = V.observe(folder / str(n))
            assert got == (42, b"x\0", b""), (n, got)
    return count - 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    parser.add_argument("--base", type=Path, help="compiler to compare CStr call depth against")
    args = parser.parse_args()
    gpu = V.resolve_cli_path(args.gpu)
    cases = [(s, None) for s in INVALID] + VALID
    with tempfile.TemporaryDirectory(dir=V.BUILD) as temp:
        requests = []
        for i, (spelling, data) in enumerate(cases):
            folder = Path(temp, str(i))
            # The rejected forms never execute. Even an unexpected acceptance
            # would request only the first byte.
            size = 1 if data is None else len(data) + 1
            source = HEADER + f'''fn literal() -> std.ffi.CStr {{ c"{spelling}" }}
pub fn main() -> u8 {{
    provide {{ Raw }} {{
        if Raw.write(1, literal(), {size}) == {size} {{ 42 }} else {{ 1 }}
    }}
}}
'''
            file, = V.package(folder, {"main.blood": source.encode()})
            requests.append(f"{folder / 'gpu'}\t{file}\n")
            for mode in ("dev", "release"):
                result = V.run(V.oracle(mode=mode), folder, False)
                assert bool(result.returncode) == (data is None), (spelling, mode, result.stderr)
                if data is not None:
                    got = V.observe(folder / ("cpu_" + mode))
                    assert got == (42, data + b"\0", b""), (spelling, mode, got)
        codes = compile_requests(gpu, requests)
        for i, ((spelling, data), code) in enumerate(zip(cases, codes)):
            assert code == ("1" if data is None else "0"), (spelling, code, server.stderr[:400])
            if data is not None:
                got = V.observe(Path(temp, str(i), "gpu"))
                assert got == (42, data + b"\0", b""), (spelling, got)
        if args.base:
            with tempfile.TemporaryDirectory(dir=temp) as nested:
                for generic in (False, True):
                    base = V.resolve_cli_path(args.base)
                    limits = {}
                    for shape in ("parameter", "text"):
                        before = depth(base, Path(nested), generic, shape)
                        after = depth(gpu, Path(nested), generic, shape)
                        print("Generic" if generic else "Plain", shape, before, "->", after)
                        assert after >= before
                        limits[shape] = before
                    cstr = depth(gpu, Path(nested), generic, "cstr")
                    print("Generic" if generic else "Plain", "C literal", cstr)
                    assert cstr >= limits["text"]
    print(f"C strings: {len(VALID)} exact byte sequences, {len(INVALID)} rejections")


if __name__ == "__main__":
    main()
