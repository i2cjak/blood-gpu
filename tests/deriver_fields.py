"""bench/gpu.sh check python3 tests/deriver_fields.py [--gpu build/blood-gpu] [--blood-only]
Derives that ask for the types of fields, the trait's functions and which types have an impl: std.Hash and
std.Default on upstream's own std.meta, compared with Blood's dev and release output.
"""
import deriver_real as real

H="std.Hash.hash"
def struct(fields,a,b,extra=""):
    return f"{extra}@derive(std.Hash)\nstruct P {{ {fields} }}\npub fn main() -> u8 needs {{ std.sys.Stdio }} fails {{ std.sys.IoError }} {{\n    let a: u64 = {H}(P {{ {a} }})\n    let b: u64 = {H}(P {{ {b} }})\n    std.sys.Stdio.write_out(\"${{a}} ${{b}}\\n\")?\n    0\n}}\n"
def enum(body,vals):
    return f"@derive(std.Hash)\nenum E {{ {body} }}\npub fn main() -> u8 needs {{ std.sys.Stdio }} fails {{ std.sys.IoError }} {{\n"+"".join(f"    std.sys.Stdio.write_out(\"${{{H}({v})}}\")?\n" for v in vals)+"    0\n}\n"
# An Option and a list of the record itself: tests/with_std/gaps/accept/derive_hash_*.
PROGRAMS={
"hash_one":struct("x: u64","x: 1","x: 18446744073709551615"),
"hash_empty":"@derive(std.Hash)\nstruct P {}\npub fn main() -> u8 needs { std.sys.Stdio } fails { std.sys.IoError } { std.sys.Stdio.write_out(\"${std.Hash.hash(P {})}\")?\n 0 }\n",
"hash_scalars":struct("a: u8, b: u16, c: u32, d: i64, e: bool, f: i8","a: 255, b: 7, c: 9, d: -3, e: true, f: -128","a: 0, b: 7, c: 9, d: 3, e: false, f: 127"),
"hash_text":struct("name: str, n: u64",'name: "abc", n: 1','name: "", n: 1'),
"hash_nested":struct("q: Q, n: u32","q: Q { z: 5 }, n: 1","q: Q { z: 6 }, n: 1","@derive(std.Hash)\nstruct Q { z: u64 }\n"),
"hash_vec":struct("v: Vec<u64>","v: [1, 2, 3]","v: []"),
"hash_enum_plain":enum("A, B, C",["E.A","E.B","E.C"]),
"hash_enum_one":enum("A",["E.A"]),
"hash_enum_named":enum("A { x: u64, y: u32 }, B { s: str }, C",["E.A { x: 1, y: 2 }","E.A { x: 2, y: 1 }",'E.B { s: "q" }',"E.C"]),
"hash_enum_tuple":enum("A(u64, u32), B(str), C",["E.A(1, 2)","E.A(2, 1)",'E.B("q")',"E.C"]),
"hash_no_impl":"struct Q { z: u64 }\n@derive(std.Hash)\nstruct P { q: Q }\npub fn main() -> u8 needs { std.sys.Stdio } fails { std.sys.IoError } { std.sys.Stdio.write_out(\"${std.Hash.hash(P { q: Q { z: 1 } })}\")?\n 0 }\n",
"default_struct":"@derive(std.Default)\nstruct P { a: u64, b: bool, c: str }\npub fn main() -> u8 needs { std.sys.Stdio } fails { std.sys.IoError } { let p: P = std.Default.default()\n std.sys.Stdio.write_out(\"${p.a} ${p.b} [${p.c}]\")?\n 0 }\n",
"default_enum":"@derive(std.Default)\nenum E { A, @std.Default(default) B, C }\npub fn main() -> u8 { let e: E = std.Default.default()\n match e { .A => 1, .B => 2, .C => 3 } }\n",
}

if __name__ == "__main__":
    real.PROGRAMS = PROGRAMS
    real.main()
