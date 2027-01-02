"""bench/gpu.sh check python3 tests/deriver_attrs.py [--gpu build/blood-gpu] [--blood-only]
Attributes, doc comments and field defaults as a deriver reads them, and std derivers that use them.
Built by Blood --dev and --release and by the GPU with --std; the results must be equal.
"""
import deriver_real as real


def shown(body, field='@T(key: "k") x: u64', before="", attrs="key: str = \"\", on: bool = false, n: i64 = 0", extra="", header=""):
    """val returns the text that body builds in t from the target's first field f."""
    return f"""{extra}
struct TAttrs {{ {attrs} }}
fn derive_t(s: std.meta.Schema) -> std.meta.DerivePlan {{
    let b = std.meta.builder(s)
    let t: str = ""
    match std.meta.def_info(s, s.target).shape {{
        std.meta.DefShape.Struct {{ linear: _, fields }} => {{
            let f = fields[0]
{body}
        }}
        _ => {{ t = "other" }}
    }}
    let e = std.meta.str_lit(mut b, t)
    std.meta.emit_one(b, "val", std.meta.OverflowMode.Default, e)
}}
@deriver(derive_t, attrs: TAttrs)
trait T {{ fn val(x: Self) -> str; }}
trait Other {{}}
{before}
{header}
@derive(T)
struct S {{
    {field}
}}
pub fn main() -> u8 {{ let got = T.val(S {{ x: 1 }}); let n: u64 = 7; for c in std.bytes.of_str(got) {{ n = (n * 31 + c.to_u64()) % 251 }}; n.to_u8() }}
"""


ARGS = """            for a in f.attrs {
                let v = match a.value {
                    std.meta.AttrValue.Bool { value } => if value { "yes" } else { "no" },
                    std.meta.AttrValue.Int { value } => "${value}",
                    std.meta.AttrValue.Str { value } => value.clone(),
                    std.meta.AttrValue.Variant { name } => "v:${name}",
                    _ => "def",
                }
                t = "${t}${a.key}=${v};"
            }"""
DEFAULT = """            t = match f.default {
                std.meta.Default.Required => "required",
                std.meta.Default.Computed => "computed",
                std.meta.Default.Literal { value } => match value {
                    std.meta.Literal.U64 { value: n } => "u64 ${n}",
                    std.meta.Literal.Bool { value: y } => if y { "yes" } else { "no" },
                    std.meta.Literal.Str { value: z } => "str ${z}",
                    _ => "more",
                },
            }"""
DOC = '            t = "${f.doc}|"'

PROGRAMS = {
    "text": shown(ARGS),
    "three": shown(ARGS, '@T(key: "a b", on: true, n: 12) x: u64'),
    "lines": shown(ARGS, '@T(\n        n: -3\n        key: "q",\n    )\n    x: u64'),
    "bare_name": shown(ARGS, "@T(on) x: u64"),
    "escapes": shown(ARGS, '@T(key: "a\\"b\\n") x: u64'),
    "none": shown(ARGS, "x: u64"),
    "pub_field": shown(ARGS, '@T(key: "k") pub x: u64'),
    "unknown_key": shown(ARGS, '@T(nope: "k") x: u64'),
    "wrong_type": shown(ARGS, "@T(key: 3) x: u64"),
    "header": shown("""            for a in std.meta.def_attrs(s, s.target) { t = "${t}${a.key};" }""", "x: u64", header='@T(key: "k")'),
    "default_none": shown(DEFAULT, "x: u64"),
    "default_number": shown(DEFAULT, "x: u64 = 1_200"),
    "default_call": shown(DEFAULT, "x: u64 = one()", extra="fn one() -> u64 { 1 }"),
    "default_text": shown(DEFAULT, 'x: u64, y: u64 = 2'),
    "doc_none": shown(DOC, "x: u64"),
    "doc_line": shown(DOC, "/// One line.\n    x: u64"),
    "doc_lines": shown(DOC, "/// One line.\n    ///   and two\n    ///\n    @T(on: true)\n    x: u64"),
    "doc_not": shown(DOC, "// plain\n    x: u64"),
    "name_text": """@derive(std.Name)
enum Color { @std.Name(text: "rouge") Red, Green }
pub fn main() -> u8 { if std.Name.name(Color.Red) == "rouge" && std.Name.name(Color.Green) == "green" { 42 } else { 1 } }
""",
    "from_name_text": """@derive(std.FromName)
enum Color { @std.Name(text: "rouge") Red, Green }
pub fn main() -> u8 {
    let a: std.Option<Color> = std.FromName.from_name<Color>("rouge")
    let c: std.Option<Color> = std.FromName.from_name<Color>("red")
    if a is std.Option.Some { value: _ } && c is std.Option.None { 42 } else { 1 }
}
""",
    "from_name_twice": """@derive(std.FromName)
enum Color { @std.Name(text: "green") Red, Green }
pub fn main() -> u8 { 0 }
""",
}

if __name__ == "__main__":
    real.PROGRAMS = PROGRAMS
    real.main()
