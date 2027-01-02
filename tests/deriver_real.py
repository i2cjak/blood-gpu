"""bench/gpu.sh check python3 tests/deriver_real.py [--gpu build/blood-gpu] [--blood-only]
Derivers on upstream's own std.meta and upstream's own derivers, run by both compilers.
Every program is built by Blood --dev and --release and by the GPU with --std; the results must be equal.
"""
import argparse
import os
import re
import subprocess as sp
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BLOOD = (ROOT / ".local" / "blood").resolve()
STD = ROOT / "ref" / "blood" / "std"
# Without these Blood keeps its cache in the home folder or in /tmp.
CACHES = dict(os.environ, BLOOD_CACHE_DIR=str((ROOT / ".local").resolve() / "cache/blood"), XDG_CACHE_HOME=str((ROOT / ".local").resolve() / "cache"), TMPDIR=str((ROOT / ".local").resolve() / "tmp"))


def deriver(body, ret="u64", check="T.val(S { x: 42 }).to_u8()", target="struct S { x: u64 }"):
    return f"""fn derive_t(s: std.meta.Schema) -> std.meta.DerivePlan {{
    let b = std.meta.builder(s)
{body}
    std.meta.emit_one(b, "val", std.meta.OverflowMode.Default, e)
}}
@deriver(derive_t)
trait T {{ fn val(x: Self) -> {ret}; }}
@derive(T)
{target}
pub fn main() -> u8 {{ {check} }}
"""


def let_chain(n, quoted):
    wrap = 'e = std.meta.quote_site(mut b, e, "q")' if quoted else ""
    return deriver(f"""    let ty = std.meta.u64_ty(mut b)
    let e = std.meta.local(mut b, "v{n - 1}")
    let i: u64 = {n}
    while i > 0 {{
        i = i - 1
        let value = std.meta.u64_lit(mut b, i)
        e = std.meta.let_expr(mut b, "v${{i}}", ty, value, e)
        {wrap}
    }}""")


def text(literal):
    return deriver(f"    let e = std.meta.str_lit(mut b, {literal})", ret="str",
                   check=f"if T.val(S {{ x: 1 }}) == {literal} {{ 42 }} else {{ 1 }}")


PROGRAMS = {
    "let_1": let_chain(1, False),
    "let_125": let_chain(125, False),
    "let_125_quoted": let_chain(125, True),
    "let_240_quoted": let_chain(240, True),
    "let_shadows": deriver("""    let ty = std.meta.u64_ty(mut b)
    let two = std.meta.u64_lit(mut b, 42)
    let one = std.meta.u64_lit(mut b, 1)
    let v = std.meta.local(mut b, "v")
    let inner = std.meta.let_expr(mut b, "v", ty, two, v)
    let e = std.meta.let_expr(mut b, "v", ty, one, inner)"""),
    "let_u8_of_bare_int": deriver("""    let ty = std.meta.push_ty(mut b, std.meta.TyNode.Scalar { kind: std.meta.Scalar.U8 })
    let n = std.meta.uint_lit(mut b, 42)
    let v = std.meta.local(mut b, "v")
    let e = std.meta.let_expr(mut b, "v", ty, n, v)""", ret="u8", check="T.val(S { x: 1 })"),
    "field_of_param": deriver("""    let p = std.meta.param(mut b, 0)
    let e = std.meta.field_expr(mut b, p, "x")"""),
    "if_else": deriver("""    let c = std.meta.bool_lit(mut b, false)
    let t = std.meta.u64_lit(mut b, 1)
    let o = std.meta.u64_lit(mut b, 42)
    let e = std.meta.if_expr(mut b, c, t, o)"""),
    "text_plain": text('"abc"'),
    "text_empty": text('""'),
    "text_starts_b": text('"bytes"'),
    "text_starts_c": text('"cat"'),
    "text_escapes": text(r'"a\n\"b\\n$$c\u{e9}\x41"'),
    "arm_body": deriver("""    let pat = std.meta.wild_pat(mut b)
    let body = std.meta.u64_lit(mut b, 42)
    let arms: Vec<std.meta.MatchArm> = [std.meta.arm(mut b, pat, body)]
    let x = std.meta.param(mut b, 0)
    let e = std.meta.match_expr(mut b, x, arms)"""),
    "reads_linear_and_name": deriver("""    let info = std.meta.def_info(s, s.target)
    let n: u64 = match info.shape {
        std.meta.DefShape.Struct { linear, fields } => if !linear && info.name == "S" && fields[0].name == "x" { 42 } else { 2 },
        _ => 1,
    }
    let e = std.meta.u64_lit(mut b, n)"""),
    "vm_vec_capacity": deriver("""    let v: Vec<u64> = std.Vec.with_capacity<u64>(3)
    for i: u64 in 0..40 { v.push(i) }
    v.truncate(30)
    let e = std.meta.u64_lit(mut b, if v.len() == 30 && v[29] == 29 && v[0] == 0 { 42 } else { 1 })"""),
    "vm_vec_swap_reserve": deriver("""    let v: Vec<u64> = [1, 2, 3]
    v.reserve(50)
    v.swap(0, 2)
    let e = std.meta.u64_lit(mut b, if v.len() == 3 && v[0] == 3 && v[2] == 1 { 42 } else { 1 })"""),
    "vm_text_parts": deriver("""    let t = "dark_green"
    let e = std.meta.u64_lit(mut b, if t.starts_with("dark") && t.ends_with("green") && !t.starts_with("green") && t.len() == 10 { 42 } else { 1 })"""),
    "vm_camel_case": deriver("""    let e = std.meta.u64_lit(mut b, if std.text.camel_case("DarkGreenHTTP", '_') == "dark_green_h_t_t_p" { 42 } else { 1 })"""),
    "vm_camel_case_long": deriver("""    let e = std.meta.u64_lit(mut b, if std.text.camel_case("AVeryLongVariantNameIndeed", '_') == "a_very_long_variant_name_indeed" { 42 } else { 1 })"""),
    "vm_numbered": deriver("""    let e = std.meta.u64_lit(mut b, if std.meta.numbered("v_", 120) == "v_120" { 42 } else { 1 })"""),
    "enum_tag": """@derive(std.EnumTag)
enum Color { Red, Green { v: u64 }, Blue }
pub fn main() -> u8 { (std.EnumTag.tag(Color.Blue) * 10 + std.EnumTag.tag(Color.Green { v: 3 })).to_u8() }
""",
    "enum_tag_30": "@derive(std.EnumTag)\nenum E { " + ", ".join(f"V{i}" for i in range(30)) + " }\n"
                   "pub fn main() -> u8 { (std.EnumTag.tag(E.V29) + std.EnumTag.tag(E.V7)).to_u8() }\n",
    "enum_tag_on_struct": "@derive(std.EnumTag)\nstruct P { x: u64 }\npub fn main() -> u8 { std.EnumTag.tag(P { x: 1 }).to_u8() }\n",
    "name": """@derive(std.Name)
enum Color { Red, DarkGreen }
pub fn main() -> u8 { if std.Name.name(Color.DarkGreen) == "dark_green" && std.Name.name(Color.Red) == "red" { 42 } else { 1 } }
""",
    "name_on_struct": "@derive(std.Name)\nstruct P { x: u64 }\npub fn main() -> u8 { if std.Name.name(P { x: 1 }) == \"p\" { 1 } else { 2 } }\n",
    "variants": """@derive(std.Variants)
enum Color { Red, Green, Blue }
pub fn main() -> u8 { std.Variants.count<Color>().to_u8() }
""",
}


def observe(binary):
    r = sp.run([binary], capture_output=True, timeout=20)
    return r.returncode, r.stdout, r.stderr


def oracle(job):
    folder, mode = job
    work = folder / mode
    work.mkdir()
    (work / "main.blood").write_text((folder / "main.blood").read_text())
    (work / "package.blood").write_text('Package { name: "d" }\n')
    sp.run(["git", "init", "-q", work], check=True)
    r = sp.run([BLOOD, "--db", "s", "build", f"--{mode}", "main", "-o", "out"], cwd=work, env=CACHES, capture_output=True, text=True)
    return ("REFUSED", r.stdout + r.stderr) if r.returncode else observe(work / "out")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", type=Path, default=ROOT / "build" / "blood-gpu")
    ap.add_argument("--blood-only", action="store_true")
    args = ap.parse_args()
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        folders = {name: Path(tmp) / name for name in PROGRAMS}
        for name, folder in folders.items():
            folder.mkdir()
            (folder / "main.blood").write_text(PROGRAMS[name])
        jobs = [(f, mode) for f in folders.values() for mode in ("dev", "release")]
        with ThreadPoolExecutor(6) as pool:
            answers = dict(zip(jobs, pool.map(oracle, jobs)))
        if args.blood_only:
            for name, f in folders.items():
                print(name, str(answers[f, "dev"])[:600 if answers[f, "dev"][0] == "REFUSED" else 80],
                      answers[f, "dev"][0] == answers[f, "release"][0])
            return
        # One server takes all programs, so the library is read once.
        r = sp.run([args.gpu.resolve(), "--std", STD, "--server"], capture_output=True, text=True, timeout=120,
                   input="".join(f"{f / 'gpu'}\t{f / 'main.blood'}\n" for f in folders.values()))
        codes = re.findall(r"^\d+$", r.stdout, re.M)
        assert len(codes) == len(folders), r.stderr[:600]
        errors = iter([x for x in r.stderr.splitlines() if "at byte" in x])
        passed = 0
        for (name, f), code in zip(folders.items(), codes):
            want = answers[f, "dev"]
            got = observe(f / "gpu") if code == "0" else ("REFUSED", next(errors, "no message"))
            good = want == answers[f, "release"] if want[0] != "REFUSED" else answers[f, "release"][0] == "REFUSED"
            good &= got == want if want[0] != "REFUSED" else got[0] == "REFUSED"
            passed += good
            print("PASS" if good else "FAIL", name, "" if good else f"Blood {str(want)[:160]}, GPU {got}",
                  f"({got[1]})" if good and got[0] == "REFUSED" else "")
    print(f"\nderiver_real: {passed}/{len(PROGRAMS)} passed")
    raise SystemExit(passed < len(PROGRAMS))


if __name__ == "__main__":
    main()
