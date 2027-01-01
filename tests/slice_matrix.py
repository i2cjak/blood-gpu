"""python3 tests/slice_matrix.py [--gpu BIN] [--against BIN] [--only TEXT] [--list]

The methods of std.slice, each in small programs of its own, compared with Blood's --dev and
--release builds by exit code, stdout and stderr. A program that traps is compared without stderr,
which holds a backtrace in Blood.

- receiver: 32 calls on an array of 0, 1 or 5 items (u8, u64, bool, str, a struct) that is a local,
  a field or an element of an array.
- sort: each sorting method for each kind of item, in seven orders and at every length around the
  points where std changes its algorithm. Prints a line per length.
- cmp: common prefixes, different lengths, bytes of 128 and above.

--against names a second binary and lists each program that is right there and not here.
Fails on a wrong value, a crash, a hang, a program that only Blood refuses, or one lost against the
second binary. Programs that only we refuse are counted, not failed.

What Blood does is kept in .local/slice_matrix.json, for all worktrees. bench/gpu.sh is called here.
"""
import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

KEPT = ROOT / ".local/slice_matrix.json"
OUT = "std.sys.Stdio.eprintln"
MAIN = "fn main() needs { std.sys.Stdio } {\n"

# ---- receiver

HEAD = """@derive(Copy, Eq, Ord)
struct P { a: u64, b: u8 }
fn p(a: u64) -> P { P { a, b: 7 } }
struct H { n: u64, a: [TY; LEN], z: u64 }
fn pack(x: [TY]) -> str { let s = ""; for v in x { s = "${s} SHOW" }; s }
"""
ITEMS = {
    "u8": ("u8", ["5", "9", "1", "7", "3"], "${v}"),
    "u64": ("u64", ["5", "9000000000", "1", "7", "3"], "${v}"),
    "bool": ("bool", ["true", "false", "true", "true", "false"], "${v}"),
    "str": ("str", ['"e"', '"iota"', '""', '"g"', '"c"'], "${v}"),
    "P": ("P", ["p(5)", "p(9)", "p(1)", "p(7)", "p(3)"], "${v.a}/${v.b}"),
}
# where the array is: the declaration, the place, and how to read all of it afterwards
PLACES = {
    "local": ("let x: [TY; LEN] = LIT", "x", '"${pack(x)}"'),
    "field": ("let h = H { n: 11, a: LIT, z: 22 }", "h.a", '"${pack(h.a)} ${h.n} ${h.z}"'),
    "element": ("let g: [[TY; LEN]; 3] = [OTHER, LIT, OTHER]", "g[1]", '"${pack(g[0])} | ${pack(g[1])} | ${pack(g[2])}"'),
}
ORDER = '{ .Less => "less", .Equal => "same", .Greater => "more" }'
VALUES = {
    "len": '"${X.len()}"', "is_empty": '"${X.is_empty()}"', "eq_same": '"${X.eq(y)}"', "eq_other": '"${X.eq(o)}"',
    "eq_slice": '"${X.eq(y[0..5])}"', "cmp": f"match X.cmp(o) {ORDER}", "hash": '"${X.hash() == std.slice.hash(y)}"',
    "to_vec": "pack(X.to_vec().view_of())", "for_each": '{ let n = 0u64; X.for_each(|v| { n = n + 1 }); "${n}" }',
    "find_index": 'match X.find_index(|v| v == y[3]) { .Some { value } => "${value}", .None => "none" }',
    "any": '"${X.any(|v| v == y[4])}"', "all": '"${X.all(|v| v == y[4])}"', "partition_point": '"${X.partition_point(|v| v == y[0])}"',
}
WRITES = {
    "swap": "X.swap(0, 3)", "fill": "X.fill(y[1])", "copy_from": "{ let _ = X.copy_from(o) }", "copy_within": "X.copy_within(0, 2, 3)",
    "sort": "X.sort()", "sort_by": "X.sort_by(|a, b| b.cmp(a))", "sort_unstable": "X.sort_unstable()", "sort_by_key": "X.sort_by_key(|v| v)",
    "rotate": "X.rotate(0, 2, 5)", "chunks_mut_each": "X.chunks_mut_each(2, |i, mut c| { c[0] = y[0] })",
}
# std.bytes has these for [u8]. An array has none of them.
BYTE_VALUES = {
    "is_ascii": '"${X.is_ascii()}"', "starts_with": '"${X.starts_with(y[0..2])}"', "count_byte": '"${X.count_byte(9)}"',
    "load_u32_le": '"${X.load_u32_le(1)}"', "trim_ascii": "pack(X.trim_ascii())", "is_valid_utf8": '"${X.is_valid_utf8()}"',
}
BYTE_WRITES = {"store_u32_le_slice": "X.store_u32_le_slice(1, 0x01020304)", "copy_bytes": "{ let _ = X.copy_bytes(o) }"}


def receiver(size):
    for item, (ty, values, show) in ITEMS.items():
        literal = "[" + ", ".join(values[:size]) + "]"
        other = "[" + ", ".join(values[::-1][:size]) + "]"
        byte = item == "u8"
        groups = (True, {**VALUES, **(BYTE_VALUES if byte else {})}), (
            False, {**WRITES, **(BYTE_WRITES if byte else {}), **({"sort_u64": "X.sort_u64()"} if item == "u64" else {})})
        for place, (declared, x, whole) in PLACES.items():
            for value, calls in groups:
                for name, call in calls.items():
                    if size < 5:
                        call = re.sub(r"y\[(\d)\]", lambda m: values[int(m[1])], call)
                        for a, b in (("y[0..5]", f"y[0..{size}]"), ("y[0..2]", f"y[0..{size}]"), ("swap(0, 3)", "swap(0, 0)"),
                                     ("within(0, 2, 3)", f"within(0, 0, {size})"), ("rotate(0, 2, 5)", f"rotate(0, {size}, {size})")):
                            call = call.replace(a, b)
                    call = re.sub(r"\bX\b", x, call)
                    lines = [declared, "let y: [TY; LEN] = LIT", "let o: [TY; LEN] = OTHER"]
                    lines += [f"let r = {call}", f"{OUT}(r)"] if value else [call]
                    text = HEAD.replace("SHOW", show) + MAIN + "".join(f"    {line}\n" for line in [*lines, f"{OUT}({whole})"]) + "}\n"
                    for a, b in (("LIT", literal), ("OTHER", other), ("LEN", str(size)), ("TY", ty)):
                        text = text.replace(a, b)
                    yield f"receiver/{name}/{item}/{size}/{place}", text


# ---- sort

# SORT_UNSTABLE_INSERTION, the pair sort, SORT_ORD_INSERT_MAX, RADIX_INSERT_LEN, SORT_NINTHER_MIN, SORT_STACK_MAX, the
# MSD sorts of u64 and str, RADIX_STACK_SMALL_MAX, the MSD sort of keys, RADIX_STACK_MAX, LSD by 11 bits, RADIX_HEAP_MSD_MAX
POINTS = [2, 16, 24, 32, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384]
LENGTHS = sorted({0, *(n + d for n in POINTS for d in (-1, 0, 1))})
# the key of item i of n, r being random
ORDERS = {
    "random": "r >> 44", "wide": "r", "sorted": "i * 3", "reversed": "(n - i) * 3", "equal": "7",
    "few": "(r >> 40) % 5", "strays": "if i % 97 == 50 { r >> 44 } else { i * 3 }",
}
ORD = "@derive(Copy, Eq, Ord)\n"
# type, declaration, an item with key k and number i, a word of item v
KINDS = {
    "u8": ("u8", "", "(if k > 255 && !wide { 255 } else { k % 256 }).to_u8()", "v.to_u64()"),
    "u32": ("u32", "", "(k % 4294967296).to_u32()", "v.to_u64()"),
    "i32": ("i32", "", "((k % 4294967296).to_i64() - 2147483648).to_i32()", "(v.to_i64() + 2147483648).to_u64()"),
    "u64": ("u64", "", "k", "v"),
    "i64": ("i64", "", "(k >> 2).to_i64() - 1000", "(v + 1000).to_u64()"),
    "f64": ("f64", "", "(k >> 12).to_f64() - 1000.5", "(v + 1000.5).to_u64()"),
    "str": ("str", "", '"k${if wide { k } else { 1000000 + k }}"', "std.Hash.hash(v)"),
    "pair": ("P", ORD + "struct P { a: u64, b: u64 }\n", "P { a: k, b: i }", "v.a * 31 + v.b"),
    "large": ("Q", ORD + "struct Q { a: u64, b: u64, c: u64, d: u64, e: u64, f: u64 }\n",
              "Q { a: k, b: i, c: k, d: i, e: 5, f: i }", "v.a * 31 + v.b + v.c + v.d * 7 + v.e + v.f"),
}
SORTS = {
    "sort": "x.sort()", "sort_unstable": "x.sort_unstable()", "sort_by": "x.sort_by(|a, b| std.Ord.cmp(b, a))",
    "sort_unstable_by": "x.sort_unstable_by(|a, b| std.Ord.cmp(b, a))",
}
SORT = """// Lengths around the points where std.slice sorts in another way.
DECL@overflow(wrap)
fn next(r: u64) -> u64 { r * 6364136223846793005 + 1442695040888963407 }
fn key(i: u64, n: u64, r: u64) -> u64 { KEY }
fn item(k: u64, i: u64, wide: bool) -> TY { ITEM }
@overflow(wrap)
fn word(v: TY) -> u64 { WORD }
@overflow(wrap)
fn fold(x: [TY]) -> u64 { let h = 14695981039346656037u64; for v in x { h = (h ^ word(v)) * 1099511628211 }; h }
fn sorted(mut x: [TY]) { CALL }
fn main() needs { std.sys.Stdio } {
    let r = 88172645463325252u64
    for n in LENGTHS {
        let v: Vec<TY> = []
        for i in 0..n { r = next(r); v.push(item(key(i, n, r), i, WIDE)) }
        sorted(mut v[0..n])
        OUT("${n} ${fold(v[0..n])}")
    }
}
"""


def sorts():
    for kind, (ty, declared, item, word) in KINDS.items():
        calls = dict(SORTS)
        if kind not in ("u8", "str", "pair", "large"):
            calls[f"sort_{kind}"] = f"x.sort_{kind}()"
        calls["sort_by_key"] = f"x.sort_by_key(|v| {dict(pair='v.a', large='v.a', str='v.clone()').get(kind, 'v')})"
        for method, call in calls.items():
            for order, key in ORDERS.items():
                text = SORT
                lengths = "[" + ", ".join(f"{n}u64" if not i else str(n) for i, n in enumerate(LENGTHS)) + "]"
                for a, b in (("DECL", declared), ("KEY", key), ("ITEM", item), ("WORD", word), ("CALL", call), ("LENGTHS", lengths),
                             ("WIDE", "true" if order in ("random", "wide", "few") else "false"), ("OUT", OUT), ("TY", ty)):
                    text = re.sub(rf"\b{a}\b" if a != "DECL" else a, lambda m: b, text)
                yield f"sort/{method}/{kind}/{order}", text


# ---- cmp

CMP = """fn way(o: std.Ordering) -> str { match o ORDER }
fn main() needs { std.sys.Stdio } {
    for n in [0u64, 1, 2, 7, 8, 15, 16, 17, 18, 31, 33, 63, 64, 65, 66, 127, 129, 130, 200, 257] {
        let a: Vec<TY> = []
        for i in 0..n { a.push(ITEM) }
        let b = a.clone()
        b.push(MORE)
        let s = "${n} ${way(std.slice.cmp(a[0..n], b[0..n]))} ${way(std.slice.cmp(a[0..n], b[0..n + 1]))} ${way(std.slice.cmp(b[0..n + 1], a[0..n]))}"
        for at in [0u64, 1, 15, 16, 17, 63, 64, 65, 128, 256] {
            if at < n {
                b[at] = LARGE
                s = "${s} ${way(std.slice.cmp(a[0..n], b[0..n]))} ${way(std.slice.cmp(b[0..n], a[0..n]))} ${way(b[at..n].cmp(a[at..n]))}"
                b[at] = a[at].clone()
            }
        }
        OUT(s)
    }
}
"""
# an item, one more item, and one above all of the others
COMPARED = {
    "u8": ("u8", "", "(i % 120).to_u8()", "0", "200"), "u8_high": ("u8", "", "(128 + i % 100).to_u8()", "1", "255"),
    "u64": ("u64", "", "i", "0", "18446744073709551615"), "i64": ("i64", "", "i.to_i64() - 100", "-5", "9000000000"),
    "bool": ("bool", "", "false", "false", "true"), "str": ("str", "", '"k${i}"', '""', '"é"'),
    "pair": ("P", ORD + "struct P { a: u64, b: u64 }\n", "P { a: 1, b: i }", "P { a: 0, b: 0 }", "P { a: 1, b: 1000 }"),
}


def compares():
    for kind, (ty, declared, item, more, large) in COMPARED.items():
        text = declared + CMP
        for a, b in (("ORDER", ORDER), ("ITEM", item), ("MORE", more), ("LARGE", large), ("OUT", OUT), ("TY", ty)):
            text = re.sub(rf"\b{a}\b", lambda m: b, text)
        yield f"cmp/{kind}", text


def programs():
    for size in (5, 1, 0):
        yield from receiver(size)
    yield from sorts()
    yield from compares()


# ---- running


def observe(exe):
    try:
        p = subprocess.run([str(exe)], cwd=exe.parent, stdin=subprocess.DEVNULL, capture_output=True, timeout=30)
    except subprocess.TimeoutExpired:
        return ["hangs"]
    text = p.stdout + (p.stderr if p.returncode == 0 else b"")
    return [p.returncode, text.decode(errors="replace")]


def blood(name, text):
    seen = []
    with tempfile.TemporaryDirectory(dir=V.BUILD, prefix="slice_") as tmp:
        folder = Path(tmp)
        V.package(folder, {"main.blood": text.encode()})
        for mode in ("dev", "release"):
            built = V.run(V.oracle(db=f"store_{mode}", mode=mode), folder, False)
            seen.append(["refused", built.stderr.decode(errors="replace")[:160]] if built.returncode else observe(folder / f"cpu_{mode}"))
    if seen[0] != seen[1] and not seen[0][0] == seen[1][0] == "refused":
        sys.exit(f"Blood's builds differ on {name}: {seen}")
    return seen[0]


def wanted(chosen):
    """What Blood does with each program. Only the ones not seen before are built."""
    version = os.stat((ROOT / ".local/blood").resolve())
    keys = {n: hashlib.sha256(f"{version.st_size} {version.st_mtime_ns}\n{t}".encode()).hexdigest() for n, t in chosen.items()}
    with open(KEPT.with_suffix(".lock"), "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        kept = json.loads(KEPT.read_text()) if KEPT.exists() else {}
        todo = [n for n in chosen if keys[n] not in kept]
        if todo:
            print(f"building {len(todo)} programs with Blood", flush=True)
        for at in range(0, len(todo), 80):  # saved in between, so that a stopped run loses little
            part = todo[at:at + 80]
            with ThreadPoolExecutor(8) as pool:
                kept.update(zip((keys[n] for n in part), pool.map(lambda n: blood(n, chosen[n]), part)))
            KEPT.with_suffix(".new").write_text(json.dumps(kept))
            KEPT.with_suffix(".new").replace(KEPT)
    return {n: kept[keys[n]] for n in chosen}


def judge(gpu, chosen, wants):
    """Program -> what is to say about it."""
    names = list(chosen)
    with tempfile.TemporaryDirectory(dir=V.BUILD, prefix="slice_") as tmp:
        folder = Path(tmp)
        for i, n in enumerate(names):
            (folder / f"{i}.blood").write_text(chosen[n])

        def serve(part):
            requests = "".join(f"{folder / str(i)}\t{folder / str(i)}.blood\n" for i in part)
            server = subprocess.run([ROOT / "bench/gpu.sh", "check", gpu, "--std", V.library(), "--server"], cwd=ROOT,
                                    input=requests, capture_output=True, text=True, timeout=900)
            codes = re.findall(r"^\d+$", server.stdout, re.M)
            if len(codes) != len(part):
                sys.exit(f"{gpu}: the server answered {len(codes)} of {len(part)} requests: {server.stderr[-400:]}")
            return dict(zip(part, codes))

        codes = {}
        with ThreadPoolExecutor(2) as pool:
            for some in pool.map(serve, [range(0, len(names), 2), range(1, len(names), 2)]):
                codes.update(some)

        def one(i):
            want, refused = wants[names[i]], codes[i] != "0"
            if want[0] == "refused":
                return "refused by both" if refused else "only Blood refuses"
            if refused:
                return "only we refuse"
            got = observe(folder / str(i))
            if got == want:
                return "right"
            return "hangs" if got == ["hangs"] else "crash or trap" if got[0] < 0 or got[0] > 100 else "wrong value"

        with ThreadPoolExecutor(8) as pool:
            return dict(zip(names, pool.map(one, range(len(names)))))


KINDS_OF_END = ["right", "wrong value", "crash or trap", "hangs", "only Blood refuses", "only we refuse", "refused by both"]
FAULTS = {"wrong value", "crash or trap", "hangs", "only Blood refuses"}


def grouped(names):
    groups = defaultdict(list)
    for n in names:
        kind, *rest = n.split("/")
        groups["/".join([kind, *rest[:1]])].append("/".join(rest[1:]) or "-")
    for group, members in groups.items():
        yield f"  {group}: {len(members)}: {' '.join(members[:12])}{' ...' if len(members) > 12 else ''}"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    parser.add_argument("--against", type=Path)
    parser.add_argument("--only", default="", help="only programs with this in their name")
    parser.add_argument("--list", action="store_true", help="print the programs instead")
    args = parser.parse_args()
    chosen = {n: t for n, t in programs() if args.only in n}
    if args.list:
        for n, t in chosen.items():
            print(f"// {n}\n{t}")
        return 0
    wants = wanted(chosen)
    binaries = [V.resolve_cli_path(p) for p in (args.gpu, args.against) if p]
    results = [judge(b, chosen, wants) for b in binaries]
    here = results[0]
    counts = [Counter(r.values()) for r in results]
    print(f"{len(chosen)} programs", *(b.name for b in binaries), sep="\t")
    for end in KINDS_OF_END:
        print(f"{end:20}", *(c[end] for c in counts), sep="\t")
    for end in KINDS_OF_END[1:-1]:
        if counts[0][end]:
            print(end, *grouped(n for n in chosen if here[n] == end), sep="\n")
    bad = sum(counts[0][end] for end in FAULTS)
    if args.against:
        lost = [n for n in chosen if results[1][n] == "right" and here[n] != "right"]
        bad += len(lost)
        print(f"lost against {binaries[1].name}: {len(lost)}", *grouped(lost), sep="\n")
        print(f"new against {binaries[1].name}: {sum(here[n] == 'right' != results[1][n] for n in chosen)}")
    print(f"slice_matrix: {counts[0]['right']}/{len(chosen)} right, {bad} faults")
    return bad > 0


if __name__ == "__main__":
    sys.exit(main())
