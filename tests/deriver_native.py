"""bench/gpu.sh check python3 tests/deriver_native.py [--gpu build/blood-gpu] [--blood-only]
DeriveVm::native does three functions of std in one step: the search for an attribute, Vec.len and Vec.get_view.
Each program here runs with std as it is, and with copies of std in which a comment was added to one text: then the
function is run like any other. Blood and all of these must give the same. The work that the compiler reports shows
which way was taken, so that neither a shortcut lost by a change nor one kept in spite of it goes unnoticed.
"""
import argparse, re, subprocess as sp, tempfile
from pathlib import Path
import deriver_real as real
from deriver_attrs import shown

ATTRS = """
fn arg(move key: str, n: i64) -> std.meta.AttrArg { std.meta.AttrArg { key, value: std.meta.AttrValue.Int { value: n } } }
fn find(a: std.Vec<std.meta.AttrArg>, key: str) -> str {
    try { let n = std.meta.attr_int(a, key, -1)?; "${n}" } catch { std.meta.Refused { field, reason } => "refused ${field} ${reason}" }
}
"""
BIG = ", ".join(f'arg("key{i}", {i})' for i in range(40))
PROGRAMS = {
    # Found first, in the middle and last; missing; one key the start of another; longer than a word; empty.
    "attribute": shown("""            let a: std.Vec<std.meta.AttrArg> = [arg("k", 1), arg("k2", 2), arg("a_key_longer_than_8", 3), arg("a_key_longer_than_9", 4), arg("", 5), arg("last", 6)]
            for key in ["k", "k2", "k3", "a_key_longer_than_8", "a_key_longer_than_9", "a_key_longer_than_", "", "last", "missing"] { t = "${t}${find(a, key)};" }""", extra=ATTRS),
    "attribute_twice": shown("""            let a: std.Vec<std.meta.AttrArg> = [arg("d", 1), arg("k", 2), arg("d", 3)]
            let b: std.Vec<std.meta.AttrArg> = [arg("d", 1), arg("d", 1)]
            t = "${find(a, "d")};${find(a, "k")};${find(b, "d")}" """, extra=ATTRS),
    "attribute_none": shown("""            let a: std.Vec<std.meta.AttrArg> = []
            t = "${find(a, "k")};${find(a, "")};${find(f.attrs, "k2")}" """, extra=ATTRS),
    "get_view": shown("""            let a: std.Vec<u64> = [10, 11, 12]
            let none: std.Vec<str> = []
            for i: u64 in [0u64, 2, 3, 4, 18446744073709551615] { match a.get_view(i) { std.Option.Some { value } => { t = "${t}${value};" }, _ => { t = "${t}none;" } } }
            match none.get_view(0) { std.Option.Some { value } => { t = "${t}${value};" }, _ => { t = "${t}none;" } }
            let r: std.Vec<std.meta.AttrArg> = [arg("x", 7), arg("y", 8)]
            match r.get_view(1) { std.Option.Some { value } => { t = "${t}${value.key};" }, _ => { t = "${t}none;" } }
            a.push(13)
            match a.get_view(3) { std.Option.Some { value } => { t = "${t}${value};" }, _ => { t = "${t}none;" } }""", extra=ATTRS),
    "len": shown("""            let a: std.Vec<u64> = []
            t = "${a.len()}"
            for i: u64 in 0..20 { a.push(i) }
            t = "${t} ${a.len()}"
            a.truncate(3)
            t = "${t} ${a.len()} ${f.attrs.len()}" """, extra=ATTRS),
    # Enough of each for the work to tell.
    "often_attribute": shown(f"""            let a: std.Vec<std.meta.AttrArg> = [{BIG}]
            let n: i64 = 0
            for i: u64 in 0..50 {{ n = n + (try {{ std.meta.attr_int(a, "key39", 0)? }} catch {{ std.meta.Refused {{ .. }} => 0 }}) }}
            t = "${{n}}" """, extra=ATTRS),
    "often_list": shown("""            let a: std.Vec<u64> = [1, 2, 3]
            let n: u64 = 0
            for i: u64 in 0..1000 { n = n + a.len(); match a.get_view(i % 4) { std.Option.Some { value } => { n = n + value }, _ => {} } }
            t = "${n}" """, extra=ATTRS),
}
# What a copy of std gets another statement in: the function itself, and one that it only calls.
CHANGES = {
    "attr_index": ("meta/attrs.blood", "    let found: Option<u64> = Option.None;\n", {"often_attribute"}),
    "vec_len": ("vec.blood", "    v.items.len()\n", {"often_attribute", "often_list"}),
    "get_view": ("vec.blood", "    if i < v.len() {\n        std.Option<view T>.Some { value: v.items.get(i) }\n", {"often_attribute", "often_list"}),
}


def changed_std(folder, file, text):
    sp.run(["cp", "-rs", str(real.ROOT / "ref/blood/std"), str(folder)], check=True)
    old = (folder / file).read_text()
    assert old.count(text) == 1, f"{file}: {old.count(text)} places"
    (folder / file).unlink()
    (folder / file).write_text(old.replace(text, "    let changed: u64 = 0\n" + text))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", type=Path, default=real.ROOT / "build" / "blood-gpu")
    ap.add_argument("--blood-only", action="store_true")
    args = ap.parse_args()
    from concurrent.futures import ThreadPoolExecutor
    with tempfile.TemporaryDirectory(dir=real.ROOT / "build") as tmp:
        tmp = Path(tmp)
        folders = {n: tmp / n for n in PROGRAMS}
        for n, f in folders.items():
            f.mkdir()
            (f / "main.blood").write_text(PROGRAMS[n].replace("let n: u64 = 7;", "std.sys.Stdio.eprintln(got); let n: u64 = 7;").replace("main() -> u8 {", "main() -> u8 needs { std.sys.Stdio } {"))
        with ThreadPoolExecutor(6) as pool:
            blood = dict(zip(PROGRAMS, pool.map(real.oracle, [(f, "dev") for f in folders.values()])))
        if args.blood_only:
            for n, got in blood.items():
                print(n, str(got)[:700])
            raise SystemExit(any(g[0] == "REFUSED" for g in blood.values()))
        stds = {"as it is": real.ROOT / "ref/blood/std"}
        for name, (file, text, _) in CHANGES.items():
            stds[name] = tmp / ("std_" + name)
            changed_std(stds[name], file, text)

        def run(job):
            n, which = job
            out = folders[n] / which.replace(" ", "_")
            r = sp.run([args.gpu.resolve(), "--profile", "--std", stds[which], out, folders[n] / "main.blood"], capture_output=True, text=True, timeout=60)
            work = re.search(r'"most_work":(\d+)', r.stderr)
            return (real.observe(out) if not r.returncode else ("REFUSED", r.stderr[-300:])), int(work[1]) if work else 0

        jobs = [(n, which) for n in PROGRAMS for which in stds]
        got = {j: run(j) for j in jobs}
    bad = 0
    for n, which in jobs:
        answer, work = got[n, which]
        base = got[n, "as it is"][1]
        slower = which != "as it is" and n in CHANGES[which][2]
        good = answer == blood[n] and (work > base * 1.2 if slower else True)
        bad += not good
        print("PASS" if good else "FAIL", n, which, f"work {work}", "" if good else f"Blood {str(blood[n])[:300]}, GPU {str(answer)[:300]}, work with std as it is {base}")
    print(f"\nderiver_native: {len(jobs) - bad}/{len(jobs)} passed")
    raise SystemExit(bool(bad))


if __name__ == "__main__":
    main()
