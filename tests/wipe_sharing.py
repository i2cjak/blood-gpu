#!/usr/bin/env python3
"""wipe_sharing.py BINARY: a buffer that grows in a program that wipes memory leaves every other value as it was.

Growth clears the block it leaves (src/wipe.cuh), which is right only if nothing else reads that block. Each program wipes a
buffer, grows one value, reads that and the one it was made from in full, and must print what Blood's program prints."""
import subprocess as sp, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(ROOT), str(ROOT / "tools")]
import packages as P  # noqa: E402
import verify as V  # noqa: E402

HEAD = """fn sum(xs: [u64]) -> u64 { let s = 7u64
 for x in xs { s = s * 31 % 1000003 + x }
 s }
fn sum8(xs: [u8]) -> u64 { let s = 7u64
 for x in xs { s = s * 31 % 1000003 + x.to_u64() }
 s }
fn grow(mut v: Vec<u64>, n: u64) { for i in 0u64..n { v.push(i * 3 + 1) } }
fn wiped() -> u64 { let k = std.Vec.new<u8>()
 for i in 0u64..40u64 { k.push((i + 1).to_u8()) }
 k.zeroize()
 k.len() }
"""
MAIN = """%spub fn main() -> u8 needs { std.sys.Stdio } {
 let out = wiped()
%s let _ = try { std.sys.Stdio.write_out("${out}\\n")? } catch { _ => return 9u8 }
 42
}
"""
CASES = {  # name: (main's body, declarations before it)
    # Parts of another buffer
    "part to_vec": (""" let src: Vec<u64> = [11, 12, 13, 14, 15, 16]
 let part = src[1..4].to_vec()
 grow(mut part, 50)
 out = out * 1000003 % 998244353 + sum(src)
 out = out * 1000003 % 998244353 + sum(part)
""", """"""),
    "part of a text": (""" let s = "a text that is long enough to be somewhere"
 let v = std.bytes.of_str(s[2..30])
 for i in 0u64..90u64 { v.push(65u8) }
 out = out * 1000003 % 998244353 + s.len()
 out = out * 1000003 % 998244353 + sum8(v)
 out = out * 1000003 % 998244353 + sum8(std.bytes.of_str(s))
""", """"""),
    "part of an array": (""" let src: [u64; 6] = [11, 12, 13, 14, 15, 16]
 let part = src[1..4].to_vec()
 grow(mut part, 50)
 out = out * 1000003 % 998244353 + sum(src)
 out = out * 1000003 % 998244353 + sum(part)
""", """"""),
    "whole array to_vec": (""" let src: [u64; 6] = [11, 12, 13, 14, 15, 16]
 let part = src.to_vec()
 grow(mut part, 50)
 out = out * 1000003 % 998244353 + sum(src)
 out = out * 1000003 % 998244353 + sum(part)
""", """"""),
    "cut in two": (""" let src: Vec<u64> = [11, 12, 13, 14, 15, 16]
 let tail = src[2..].to_vec()
 src.truncate(2)
 grow(mut tail, 50)
 out = out * 1000003 % 998244353 + sum(src)
 out = out * 1000003 % 998244353 + sum(tail)
 grow(mut src, 50)
 out = out * 1000003 % 998244353 + sum(src)
 out = out * 1000003 % 998244353 + sum(tail)
""", """"""),
    "drain": (""" let src: Vec<u64> = [11, 12, 13, 14, 15, 16]
 let got: Vec<u64> = []
 src.drain_with { move x => got.push(x) }
 grow(mut got, 50)
 out = out * 1000003 % 998244353 + sum(got)
""", """"""),
    "append_copy": (""" let src: Vec<u64> = [11, 12, 13, 14, 15, 16]
 let more: Vec<u64> = [1, 2, 3]
 src.append_copy(more)
 grow(mut src, 50)
 out = out * 1000003 % 998244353 + sum(src)
 out = out * 1000003 % 998244353 + sum(more)
 grow(mut more, 50)
 out = out * 1000003 % 998244353 + sum(src)
 out = out * 1000003 % 998244353 + sum(more)
""", """"""),
    "extend from a part": (""" let src: Vec<u64> = [11, 12, 13, 14, 15, 16]
 let to: Vec<u64> = []
 for x in src[2..5] { to.push(x) }
 grow(mut to, 50)
 out = out * 1000003 % 998244353 + sum(src)
 out = out * 1000003 % 998244353 + sum(to)
""", """"""),
    "clone": (""" let src: Vec<u64> = [11, 12, 13, 14, 15, 16]
 let twin = src.clone()
 grow(mut twin, 50)
 out = out * 1000003 % 998244353 + sum(src)
 out = out * 1000003 % 998244353 + sum(twin)
 grow(mut src, 90)
 out = out * 1000003 % 998244353 + sum(src)
 out = out * 1000003 % 998244353 + sum(twin)
""", """"""),
    "clone of lists": (""" let rows: Vec<Vec<u64>> = [[1, 2, 3], [4, 5, 6]]
 let twin = rows.clone()
 grow(mut twin[0], 50)
 grow(mut rows[1], 50)
 out = out * 1000003 % 998244353 + sum(rows[0])
 out = out * 1000003 % 998244353 + sum(rows[1])
 out = out * 1000003 % 998244353 + sum(twin[0])
 out = out * 1000003 % 998244353 + sum(twin[1])
""", """"""),
    "bytes and its vec": (""" let b = std.bytes.Bytes.new()
 for i in 0u64..40u64 { b.push_byte(i.to_u8()) }
 let t = b.view_of()[3..30].to_vec()
 let v = b.clone().into_vec()
 for i in 0u64..90u64 { v.push(1u8)
 t.push(2u8) }
 out = out * 1000003 % 998244353 + sum8(b.view_of())
 out = out * 1000003 % 998244353 + sum8(v)
 out = out * 1000003 % 998244353 + sum8(t)
""", """"""),
    "bytes from_vec": (""" let v: Vec<u8> = [1, 2, 3, 4, 5]
 let w = v.clone()
 let b = std.bytes.Bytes.from_vec(move v)
 for i in 0u64..90u64 { b.push_byte(i.to_u8()) }
 out = out * 1000003 % 998244353 + sum8(b.view_of())
 out = out * 1000003 % 998244353 + sum8(w)
""", """"""),
    "text and its bytes": (""" let s = "a text that is long enough to be somewhere"
 let v = std.bytes.of_str(s)
 for i in 0u64..90u64 { v.push(65u8) }
 out = out * 1000003 % 998244353 + s.len()
 out = out * 1000003 % 998244353 + sum8(v)
 out = out * 1000003 % 998244353 + sum8(std.bytes.of_str(s))
""", """"""),
    "take and insert": (""" let src: Vec<u64> = [11, 12, 13, 14]
 let x = src.take(1) ?? 0
 let _ = try { src.insert(1, 99)? } catch { _ => () }
 grow(mut src, 50)
 out = out * 1000003 % 998244353 + x
 out = out * 1000003 % 998244353 + sum(src)
""", """"""),
    "swapped": (""" let src: Vec<u64> = [11, 12, 13, 14, 15, 16]
 let other: Vec<u64> = [1, 2]
 let old = std.mem.replace<Vec<u64>>(mut src, move other)
 grow(mut src, 50)
 grow(mut old, 20)
 out = out * 1000003 % 998244353 + sum(src)
 out = out * 1000003 % 998244353 + sum(old)
""", """"""),
    # Buffers made of finished parts
    "from_fn": (""" let v = std.Vec.from_fn(6, { i => i * 5 })
 let w = v.clone()
 grow(mut v, 50)
 out = out * 1000003 % 998244353 + sum(v)
 out = out * 1000003 % 998244353 + sum(w)
""", """"""),
    "filled rows": (""" let v = std.Vec.filled<Vec<u64>>(3, [1, 2, 3])
 grow(mut v[1], 50)
 out = out * 1000003 % 998244353 + sum(v[0])
 out = out * 1000003 % 998244353 + sum(v[1])
 out = out * 1000003 % 998244353 + sum(v[2])
""", """"""),
    "sorted": (""" let v: Vec<u64> = []
 grow(mut v, 300)
 let w = v.clone()
 w.sort_unstable()
 w.reverse()
 grow(mut w, 400)
 out = out * 1000003 % 998244353 + sum(v)
 out = out * 1000003 % 998244353 + sum(w)
""", """"""),
    # Constants
    "const array": (""" for _ in 0u64..3u64 { let v = TABLE.to_vec()
 grow(mut v, 50)
 out = out * 1000003 % 998244353 + sum(v)
 out = out * 1000003 % 998244353 + sum(TABLE)
 }
""", """const TABLE: [u64; 5] = [21, 22, 23, 24, 25]
"""),
    "part of a const": (""" for _ in 0u64..3u64 { let v = TABLE[1..3].to_vec()
 grow(mut v, 50)
 out = out * 1000003 % 998244353 + sum(v)
 out = out * 1000003 % 998244353 + sum(TABLE)
 }
""", """const TABLE: [u64; 5] = [21, 22, 23, 24, 25]
"""),
    "const list clone": (""" for _ in 0u64..3u64 { let v = LIST.clone()
 grow(mut v, 50)
 out = out * 1000003 % 998244353 + sum(v)
 out = out * 1000003 % 998244353 + sum(LIST)
 }
""", """const LIST: Vec<u64> = [21, 22, 23]
"""),
    "literal in a loop": (""" for n in 0u64..4u64 { let v: Vec<u64> = [1, 2, 3]
 grow(mut v, n * 9)
 out = out * 1000003 % 998244353 + sum(v)
 }
""", """"""),
    # The handle in two places
    "record moved around": (""" let p = Pair { a: [1, 2, 3], b: [4, 5, 6] }
 let q = Pair { a: move p.a, b: p.b.clone() }
 grow(mut q.a, 50)
 grow(mut q.b, 30)
 out = out * 1000003 % 998244353 + sum(q.a)
 out = out * 1000003 % 998244353 + sum(q.b)
 out = out * 1000003 % 998244353 + sum(p.b)
""", """struct Pair { a: Vec<u64>, b: Vec<u64> }
"""),
    "record update": (""" let p = Pair { k: 1, xs: [1, 2, 3] }
 let q = p.clone()
 q.k = 2
 grow(mut q.xs, 50)
 out = out * 1000003 % 998244353 + sum(p.xs)
 out = out * 1000003 % 998244353 + sum(q.xs)
 out = out * 1000003 % 998244353 + q.k
""", """struct Pair { k: u64, xs: Vec<u64> }
"""),
    "array in a record copied": (""" let p = Grid { xs: [1, 2, 3] }
 let q = p
 let v = q.xs.to_vec()
 grow(mut v, 50)
 q.xs[0] = 9
 out = out * 1000003 % 998244353 + sum(p.xs)
 out = out * 1000003 % 998244353 + sum(q.xs)
 out = out * 1000003 % 998244353 + sum(v)
""", """@derive(std.Copy) struct Grid { xs: [u64; 3] }
"""),
    "closure grows": (""" let src: Vec<u64> = [11, 12, 13, 14, 15, 16]
 each(50, { n => src.push(n) })
 out = out * 1000003 % 998244353 + sum(src)
 out = out * 1000003 % 998244353 + src.len()
""", """fn each(n: u64, f: u64 -> ()) { for i in 0u64..n { f(i) } }
"""),
    "closure keeps a clone": (""" let src: Vec<u64> = [11, 12, 13, 14, 15, 16]
 let twin = src.clone()
 each(3, { n => grow(mut src, 50)
 out = out * 31 % 1000003 + sum(twin) + sum(src) + n })
 out = out * 1000003 % 998244353 + sum(twin)
 out = out * 1000003 % 998244353 + sum(src)
""", """fn each(n: u64, f: u64 -> ()) { for i in 0u64..n { f(i) } }
"""),
    "defer reads": (""" let log: Vec<u64> = []
 later(mut log)
 out = out * 1000003 % 998244353 + sum(log)
""", """fn later(mut log: Vec<u64>) { let v: Vec<u64> = [1, 2, 3]
 let was = v.clone()
 defer log.push(sum(was))
 defer log.push(sum(v))
 grow(mut v, 50) }
"""),
    "grown by a callee twice": (""" let src: Vec<u64> = [11, 12, 13, 14, 15, 16]
 two(mut src)
 out = out * 1000003 % 998244353 + sum(src)
""", """fn two(mut v: Vec<u64>) { grow(mut v, 20)
 let first = v[0]
 grow(mut v, 50)
 v.push(first) }
"""),
    "pushes its own item": (""" let src: Vec<u64> = [11, 12, 13, 14, 15, 16]
 for i in 0u64..40u64 { src.push(src[i]) }
 out = out * 1000003 % 998244353 + sum(src)
""", """"""),
    "copy within": (""" let b = std.bytes.Bytes.new()
 for i in 0u64..60u64 { b.push_byte(i.to_u8()) }
 let keep = b.view_of()[0..10].to_vec()
 for _ in 0u64..6u64 { let t = b.clone()
 b.push_bytes(t.view_of()) }
 out = out * 1000003 % 998244353 + sum8(b.view_of())
 out = out * 1000003 % 998244353 + sum8(keep)
""", """"""),
    "deque and map": (""" let m: std.Map<u64, Vec<u64>> = std.Map.new()
 for i in 0u64..40u64 { m.insert(i, [i, i + 1]) }
 let all = 0u64
 for i in 0u64..40u64 { if m.get_cloned(i) is .Some(v) { all = all * 31 % 1000003 + sum(v) } }
 out = out * 1000003 % 998244353 + all
""", """"""),
    "option holds it": (""" let src: Vec<u64> = [11, 12, 13, 14, 15, 16]
 let twin = src.clone()
 let o: Option<Vec<u64>> = Option.Some(move twin)
 match move o { .Some(x) => { let y = x
 grow(mut y, 50)
 out = out * 1000003 % 998244353 + sum(y)
 }, .None => {} }
 out = out * 1000003 % 998244353 + sum(src)
""", """"""),
}


def run(exe):
    try:
        r = sp.run([str(exe)], capture_output=True, text=True, timeout=20)
    except sp.TimeoutExpired:
        return "timeout"
    return f"{r.returncode} {r.stdout.strip()}"


def blood(d):
    """What Blood's own program prints."""
    (d / "package.blood").write_text('Package { name: "demo" }\n')
    r = sp.run([str(V.oracle()[0]), "--db", str(d / "db"), "build", "--dev", "main", "-o", "cpu"], cwd=d, capture_output=True, text=True)
    return run(d / "cpu") if r.returncode == 0 else "refused " + r.stderr[:200]


def main():
    server = P.start_server(Path(sys.argv[1]).resolve(), P.REF_BLOOD / "std")
    bad = 0
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as t:
        dirs = {}
        for i, (name, (body, before)) in enumerate(CASES.items()):
            dirs[name] = d = Path(t).resolve() / str(i)
            d.mkdir()
            (d / "main.blood").write_text(HEAD + MAIN % (before, body))
        with ThreadPoolExecutor(6) as pool:
            want = dict(zip(dirs, pool.map(blood, dirs.values())))
        for name, d in dirs.items():
            code, said = P.run_req(server, str(d / "gpu"), [d / "main.blood"])
            got = run(d / "gpu") if code == 0 else f"refused {said[:2]}"
            good = got == want[name] and got.startswith("42 ")
            bad += not good
            print("ok  " if good else "FAIL", name, f"| {got}" + ("" if good else f" | Blood {want[name]}"), flush=True)
    server.stdin.close()
    print("PASS" if not bad else f"{bad} of {len(CASES)} failed")
    sys.exit(bool(bad))


if __name__ == "__main__":
    main()
