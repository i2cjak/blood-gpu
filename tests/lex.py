"""Run under flock .local/gpu.lock after make. Compares lexer tokens with Blood."""
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as v


def main():
    v.run([".local/sdk/nvidia/cu13/bin/nvcc", "-std=c++17", "-arch=sm_120",
           "tests/lex.cu", "build/front.o", "-o", "build/lex"], v.ROOT)
    with tempfile.TemporaryDirectory(dir=v.BUILD) as work:
        files, expected = [], []

        def add(src, valid, token=None, holes=None):
            folder = Path(work) / str(len(files))
            f, = v.package(folder, {"main.blood": src})
            cpu = v.run(v.oracle(), folder, False)
            assert (cpu.returncode == 0) == valid, (src, cpu.stderr)
            if token and token[-1] >= 0:
                assert v.run(["./cpu_dev"], folder, False).returncode == token[-1] % 251
            files.append(f)
            expected.append((valid, token, holes))

        for char, scalar in [("π", 960), ("🦀", 129408), ('"', 34), ("}", 125),
                             (r"\'", 39), (r"\\", 92), (r"\x7f", 127), (r"\0", 0),
                             (r"\u{+10ffff}", 1114111), (r"\u{000000000041}", 65),
                             ("ab", None), ("", None), (r"\$", None), (r"\x80", None),
                             (r"\u{d800}", None), (r"\u{110000}", None), (r"\u{}", None)]:
            prefix = b"pub fn main() -> u8 { let n: u64 = "
            lit = f"'{char}'".encode()
            add(prefix + lit + b"\n(n % 251).to_u8() }", scalar is not None,
                (len(prefix), len(lit), ord("0"), scalar) if scalar is not None else None)
        prefix = b"pub fn main() { let x: f64 = "
        for number in [b"1.0", b"1e-3f64", b"2_3.4_5E+2_f64"]:
            add(prefix + number + b" }", True, (len(prefix), len(number), ord("0"), -1))
        for head in [b"\xef\xbb\xbf#! /usr/bin/blood\n", b"// }\r\v\f", b"// \xf0\x9f\xa6\x80\n"]:
            add(head + b"pub fn main() {}", True)
        for bad in [b"\xc0\xaf", b"\xed\xa0\x80", b"\xf4\x90\x80\x80", b"\x80"]:
            add(b"// " + bad + b"\npub fn main() {}", False)
        template = b'pub fn main() { let s: str = %s }'
        for string, count in [(b'"${if true { 3u64 } else { 5u64 }}"', 1),
                              (b'"a${"b${2u64}"}c"', 2),
                              (b'"${"${"${7u64}"}"}"', 3),
                              (b'"a${"}"}${"{"}"', 2),
                              (b'"${if true { "x" } else { "y" }}"', 1),
                              (b'"$$${7u64} $${"', 1)]:
            add(template % string, True, holes=count)
        for string in [b'"${1u64 //x\n}"', b'"${1u64 /*x*/}"', b'"${2u64"']:
            add(template % string, False)
        # Raw strings (r"...", r#"..."#, r##"..."##) and raw identifiers (r#type)
        for string in [b'r"a\\n${x}"', b'r#"a"b\\n"#', b'r##"a"#b"##', b'r#""#']:
            add(template % string, True, holes=0)
        add(template % b'r#"unterminated"', False)
        add(b'pub fn main() -> u8 { let r#type: u64 = 7; r#type.to_u8() }\n', True)
        # Byte strings (b"...")
        btemplate = b'pub fn main() -> u8 { let s: [u8] = %s; s.len().to_u8() }\n'
        for string in [b'b"a\\nb\\x7f\\xff\\x00"', b'b"${x}"', b'b""']:
            add(btemplate % string, True, holes=0)
        for string in [b'b"\\u{41}"', 'b"π"'.encode(), b'b"""\n  hi\n  """', b'b"\\$"', b'b"unterminated']:
            add(btemplate % string, False)
        # C strings (c"...")
        ctemplate = b'pub fn main() -> u8 { let _ = %s; 0 }\n'
        for string in [b'c"hello\\n"', b'c"$$"', b'c""']:
            add(ctemplate % string, True, holes=0)
        for string in [b'c"hi\\0"', b'c"${x}"', b'c"""\n  hi\n  """', b'c"unterminated']:
            add(ctemplate % string, False)
        # Block strings ("""\n...\n""") including quotes, interpolation, and raw strings inside holes
        for string, count in [
            (b'"""\n  hi\n  """', 0),
            (b'"""\n  "hi" ""ok""\n  """', 0),
            (b'"""\n  v=${if true { 1u64 } else { 2u64 }}\n  """', 1),
            (b'"""\n  ${r#"raw"in"block"#}\n  """', 1),
        ]:
            add(template % string, True, holes=count)
        for string in [b'"""hi"""', b'"""\n  hi\n  """"', b'"""\n  hi"""\n  """', b'"""\n  unterminated']:
            add(template % string, False)
        # Special string inside interpolation hole (Expr and Inner states in provisional DFA)
        add(template % b'"${r#"x"#}"', True, holes=1)
        add(template % b'"${"${r"x"}"}"', True, holes=2)
        # Multi-chunk (>8 KiB) mixed raw/byte/C/block strings including a block string straddling chunk boundaries
        pad = b"".join(f"fn pad_{i}(x: u64) -> u64 {{ x + {i} }}\n".encode() for i in range(90))
        pad2 = b"".join(f"fn pad2_{i}(x: u64) -> u64 {{ x + {i} }}\n".encode() for i in range(90))
        big_block = b'"""\n' + (b'  line with "quotes" and text 0123456789\n' * 40) + b'  """'
        big_mixed = (
            pad
            + b'pub fn main() -> u8 {\n'
            + b'  let a: str = r#"raw "quoted" text"#\n'
            + b'  let b: [u8] = b"bytes\\x7f\\xff"\n'
            + b'  let c = c"cstr\\n"\n'
            + b'  let d: str = ' + big_block + b'\n'
            + b'  let _ = (a, b, c, d)\n'
            + b'  0\n}\n'
            + pad2
        )
        add(big_mixed, True, holes=0)
        lines = v.run(["build/lex", *files], v.ROOT).stdout.splitlines()
        for f, (valid, token, holes), line in zip(files, expected, lines, strict=True):
            err, *tokens = line.split()
            assert (err == b"0") == valid, (f.read_bytes(), line)
            spans = [tuple(map(int, t.split(b","))) for t in tokens]
            if token:
                assert token in spans, line
            if holes is not None:
                src = f.read_bytes()
                starts = [i for i, t in enumerate(spans) if t[2] == 267]
                assert len(starts) == holes, (src, line)
                for i in starts:
                    pos, size, _, end = spans[i]
                    assert src[pos:pos + size] == b"${" and end > i
                    assert spans[end][2:] == (ord("}"), i)
                if holes == 1:
                    assert spans[spans[starts[0]][3]][0] == src.rfind(b"}", 0, -1)
        # Check every delimiter mate independently of the parser's nesting limit.
        # A non-delimiter between equal low depth bits exposes a missed wide retry.
        probes = []
        for depth in (126, 127, 128, 129, 255, 256, 4096):
            f = Path(work) / f"depth-{depth}"
            f.write_bytes(b"( " * depth + b"x" + b" )" * depth)
            probes.append(f)
        result = v.run(["build/lex", *probes], v.ROOT).stdout.splitlines()
        for f, line in zip(probes, result, strict=True):
            err, *tokens = line.split()
            depth = int(f.name.split("-")[1])
            assert err == b"0" and len(tokens) == 2 * depth + 1, f
            for i, token in enumerate(tokens):
                if i != depth:
                    assert int(token.split(b",")[-1]) == 2 * depth - i, (f, token)
        print(f"{len(lines)} lexer comparisons and {len(result)} nesting probes passed")


if __name__ == "__main__":
    main()
