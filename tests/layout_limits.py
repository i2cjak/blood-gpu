"""Compare size-only queries around the signed 32-bit source layout limit."""
import argparse
from pathlib import Path
import subprocess
import tempfile

from map_source import ROOT, V


def records():
    base = "struct S16 { a: u64, b: u64 }\n"
    for n in (134217727, 134217728, 268435457):
        array = f"[S16; {n}]"
        size = n * 16
        yield f"plain_{n}", base + f"struct W {{ x: {array} }}", "W", size
        yield f"generic_{n}", base + f"struct W<T> {{ x: [T; {n}] }}", "W<S16>", size
        yield f"bound_{n}", base + "struct W<T> { x: T }", f"W<{array}>", size
        yield f"array_{n}", base, array, size
    for tail in (15, 16):
        decl = ("struct Block { x: [u8; 16] }\n"
                f"struct W {{ x: [Block; 134217727], tail: [u8; {tail}] }}")
        yield f"sum_{tail}", decl, "W", 2147483632 + tail
    for tail in (8, 9):
        decl = base + f"struct W {{ x: [S16; 134217727], tail: [u8; {tail}] }}"
        yield f"round_{tail}", decl, "W", (2147483632 + tail + 7) & ~7
    # A tuple is padded before each part and at its end.
    most = "[[u8; 32768]; 65535]"  # 2147450880 bytes
    for n, part, size in ((32766, "u8", 2147483647), (32767, "u8", 1 << 31), (32760, "u32", 2147483644),
                          (32761, "u32", 1 << 31), (32767, "()", 2147483647)):
        name = f"{n}_{'unit' if part == '()' else part}"
        yield f"tuple_{name}", "", f"({most}, [u8; {n}], {part})", size
        yield f"tuple_bound_{name}", f"struct W<T> {{ x: (T, {part}) }}", f"W<({most}, [u8; {n}])>", size
    yield "tuple_end", "", f"(u32, {most}, [u8; 32761])", 1 << 31
    yield "tuple_nested", "", f"((u32, {most}, [u8; 32753]), u32)", 2147483644


def cases():
    for name, decl, ty, size in records():
        yield name, decl, f"std.mem.size_of<{ty}>()", size
        yield "via_" + name, decl, f"measure<{ty}>()", size
    for tail in (8, 9, 16):
        decl = ("struct S16 { a: u64, b: u64 }\n"
                f"struct W<T> {{ x: T, a: u64, tail: [u8; {tail - 8}] }}\n"
                "fn layer<T>() -> u64 { measure<W<T>>() }\n"
                "fn relay<T>() -> u64 { layer<T>() }")
        for label, expr in (("wrapped", "measure<W<T>>()"), ("direct", "std.mem.size_of<W<T>>()")):
            yield (f"{label}_{tail}", decl.replace("measure<W<T>>()", expr),
                   "relay<[S16; 134217727]>()", (2147483632 + tail + 7) & ~7)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        requests, checks = [], []
        for name, decl, query, size in cases():
            code = (decl + "\nfn measure<T>() -> u64 { std.mem.size_of<T>() }\n"
                    "pub fn main() -> u8 {\n"
                    f"    if {query} == {size}u64"
                    " { 42 } else { 1 }\n}\n")
            folder = Path(tmp, name)
            src, = V.package(folder, {"main.blood": code.encode()})
            reject = size >= 1 << 31
            for mode in ("dev", "release"):
                r = V.run(V.oracle(mode=mode), folder, False)
                if reject:
                    assert r.returncode > 0 and b"write_shape" in r.stderr, (name, mode, r.stderr[:500])
                else:
                    assert not r.returncode, (name, mode, r.stderr[:500])
                    assert V.observe(folder / f"cpu_{mode}") == (42, b"", b""), (name, mode)
            out = folder / "gpu"
            requests.append(f"{out}\t{src}\n")
            checks.append((out, reject))
        cmd = [ROOT/"bench/gpu.sh", "check", "timeout", "-s", "KILL", "120",
               args.gpu.resolve(), "--std", V.library(), "--server"]
        run = subprocess.run(cmd, input="".join(requests), capture_output=True, text=True, check=True)
        replies = run.stdout.splitlines()
        assert len(replies) == len(checks), (replies, run.stderr[:500])
        errors = []
        for (out, reject), reply in zip(checks, replies):
            if reply != str(int(reject)) or (not reject and V.observe(out) != (42, b"", b"")):
                errors.append((out.parent.name, reply))
        assert not errors, (errors, run.stderr[:500])
        print(f"{len(checks)} layout limits matched both Blood modes")


if __name__ == "__main__":
    main()
