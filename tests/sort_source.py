"""Stable sorting through the resident standard library, including tiled merges."""
from map_source import ROOT, main

PREAMBLE = """
@repr(C)
struct Key { rank: u64, seq: u64 }
impl Ord for Key {
    fn cmp(a: Self, b: Self) -> Ordering { std.Ord.cmp(a.rank, b.rank) }
    fn unordered(a: Self) -> bool { false }
}
"""

CASES = {
    "compare": """if std.Ord.cmp("z", "a") is .Greater && "ab".cmp("abc") is .Less &&
        std.Ord.cmp("", "") is .Equal { 42 } else { 1 }""",
    "plain": """let v: Vec<u64> = [5, 2, 8]
        v.sort()
        v[0].to_u8()""",
    "string": """let v: Vec<str> = ["z", "ab", "a", "ab", ""]
        v.sort()
        if v[0] == "" && v[1] == "a" && v[2] == "ab" && v[3] == "ab" && v[4] == "z" { 42 } else { 1 }""",
    "stable": """let v = std.Vec.new<Key>()
        for i in 0..561u64 { v.push(Key { rank: i % 17, seq: i }) }
        v.sort()
        for i in 0..561u64 {
            if v[i].rank != i / 33 || v[i].seq != (i % 33) * 17 + i / 33 { return 3 }
        }
        42""",
}
for ty, n in (("u8", 257), ("u32", 513), ("u64", 769)):
    conv = "" if ty == "u64" else ".to_" + ty + "()"
    CASES[ty] = f"""let v = std.Vec.new<{ty}>()
        for i in 0..{n}u64 {{ v.push(((i * 37) % 101){conv}) }}
        v.sort()
        let pos: u64 = 0
        for k in 0..101u64 {{
            for i in 0..{n}u64 {{
                if (i * 37) % 101 == k {{
                    if v[pos] != k{conv} {{ return 4 }}
                    pos += 1
                }}
            }}
        }}
        if pos == {n} {{ 42 }} else {{ 5 }}"""

CASES["closures_vec"] = (ROOT / "tests/std_ladder/tier3/closures_vec.blood").read_text().split("-> u8 {", 1)[1].rsplit("}", 1)[0]

if __name__ == "__main__":
    raise SystemExit(main(CASES, PREAMBLE, {"plain": 2, "closures_vec": 34}))
