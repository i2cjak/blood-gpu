"""bench/gpu.sh check python3 tests/deriver_memory.py [--gpu build/blood-gpu] [--blood-only]
What a deriver changes and keeps. A clone of a schema entry is the entry itself until something writes to it, and a
call gives back the memory it made (writes() and release() in src/deriver.cu): neither may show.
Built by Blood --dev and --release and by the GPU with --std; the results must be equal.
"""
import deriver_real as real
from deriver_attrs import shown

FIELD = '@T(key: "k", on: true) x: u64,\n    y: str = ""'
# What the schema says now, read afresh.
SHOW = """
fn show_field(f: std.meta.Field) -> str {
    let t = "${f.name}("
    for a in f.attrs { t = "${t}${a.key}," }
    "${t})"
}
fn show(s: std.meta.Schema) -> str {
    let d = std.meta.def_info(s, s.target)
    let t = "${d.name}:"
    match d.shape {
        std.meta.DefShape.Struct { linear: _, fields } => { for f in fields { t = "${t}${show_field(f)}" } }
        _ => {}
    }
    t
}
fn rename(mut f: std.meta.Field) { f.name = "renamed" }
fn cut(mut a: std.Vec<std.meta.AttrArg>) { a.truncate(0) }
struct Pair { a: u64, b: u64 }
struct Named { text: str, list: std.Vec<str> }
struct Bad { why: str }
struct Leaf { n: u64, tags: std.Vec<str> }
struct Both<T: Clone> { one: T, all: std.Vec<T> }
enum Tree { Empty, One { leaf: Leaf }, Two { left: Leaf, name: str, more: std.Vec<Leaf> } }
struct Deep { tree: Tree, maybe: std.Option<Leaf>, pair: (Leaf, u64), pairs: [Pair; 2], lists: std.Vec<std.Vec<u64>>, both: Both<u64>, plain: Pair }
fn leaf(n: u64) -> Leaf { Leaf { n, tags: ["t${n}"] } }
fn deep() -> Deep {
    Deep {
        tree: Tree.Two { left: leaf(1), name: "two", more: [leaf(2), leaf(3)] },
        maybe: std.Option.Some { value: leaf(4) },
        pair: (leaf(5), 6),
        pairs: [Pair { a: 7, b: 8 }, Pair { a: 9, b: 10 }],
        lists: [[11, 12], [], [13]],
        both: Both { one: 14, all: [15, 16] },
        plain: Pair { a: 17, b: 18 },
    }
}
fn show_leaf(l: Leaf) -> str { let t = "${l.n}"; for x in l.tags { t = "${t}/${x}" }; t }
fn show_deep(d: Deep) -> str {
    let t = match d.tree {
        Tree.Empty => "empty",
        Tree.One { leaf } => show_leaf(leaf),
        Tree.Two { left, name, more } => { let m = "${show_leaf(left)} ${name}"; for l in more { m = "${m} ${show_leaf(l)}" }; m }
    }
    match d.maybe { std.Option.Some { value } => { t = "${t} ${show_leaf(value)}" }, _ => { t = "${t} none" } }
    t = "${t} ${show_leaf(d.pair.0)} ${d.pair.1} ${d.pairs[0].a} ${d.pairs[1].b}"
    for l in d.lists { t = "${t} ["; for n in l { t = "${t}${n}," }; t = "${t}]" }
    "${t} ${d.both.one} ${d.both.all.len()} ${d.plain.a}"
}
struct Held { list: std.Vec<str>, boxed: std.Box<Leaf>, tree: Tree }
fn write_leaf(mut l: Leaf) { l.n = l.n + 100; l.tags.push("w") }
fn write_tree(move t: Tree) -> Tree {
    match move t {
        Tree.One { leaf } => { write_leaf(mut leaf); Tree.One { leaf: move leaf } }
        Tree.Two { .. } => Tree.Empty
        Tree.Empty => Tree.Empty
    }
}
fn show_held(h: Held) -> str {
    let t = ""
    for x in h.list { t = "${t}${x}," }
    let u = match h.tree { Tree.One { leaf } => show_leaf(leaf), _ => "other" }
    "${t} ${show_leaf(h.boxed.view())} ${u}"
}
const WORDS: std.Vec<str> = ["one", "two", "three"]
fn waste(n: u64) -> u64 {
    let v: std.Vec<str> = []
    for i in 0..n { v.push("waste ${i}") }
    v.len()
}
fn flat(n: u64) -> u64 { waste(n) + WORDS.len() }
fn words(n: u64) -> Pair { let k = waste(n); Pair { a: k, b: k + 1 } }
fn text(n: u64) -> str { let k = waste(n); "text ${k}" }
fn same(move x: str) -> str { let _k = waste(3); x }
fn named(n: u64) -> Named { let k = waste(n); Named { text: "named ${k}", list: ["a${k}", "b${k}"] } }
fn fill(mut out: std.Vec<str>, n: u64) -> u64 { for i in 0..n { out.push("item ${i}") }; waste(n) }
fn put(mut out: Named, n: u64) { out.text = "put ${n}"; out.list.push("put ${waste(n)}") }
fn maybe(n: u64) -> std.Option<u64> { if waste(n) > 2 { std.Option.Some { value: n } } else { std.Option.None } }
fn fails_at(n: u64) -> u64 fails { Bad } { if waste(n) > 2 { fail Bad { why: "why ${n}" } }; n }
"""


def deriver(body):
    # The text itself is printed, so a difference can be read.
    return shown(body, FIELD, extra=SHOW).replace("S { x: 1 }", 'S { x: 1, y: "" }').replace("main() -> u8 {", "main() -> u8 needs { std.sys.Stdio } {").replace("let n: u64 = 7;", "std.sys.Stdio.eprintln(got); let n: u64 = 7;")


def changed(change):
    """Changes a clone in place, then shows the clone's part u and the schema."""
    # How many definitions and types a schema lists is a compiler's own business, so only whether it stays so counts.
    return deriver(f"""            let u = ""
            let (defs, types) = (s.defs.len(), s.types.len())
{change}
            t = "${{u}} | ${{show(s)}} ${{s.defs.len() == defs}} ${{s.types.len() == types}}" """)


PROGRAMS = {
    "name": changed("""            let d = std.meta.def_info(s, s.target)
            d.name = "changed"
            u = d.name.clone()"""),
    "entry": changed("""            let d = s.defs[0].clone()
            d.path = "changed"
            u = "${d.path} ${s.defs[0].path == "changed"}" """),
    "list_push": changed("""            let c = fields.clone()
            c.push(f.clone())
            u = "${c.len()} ${fields.len()}" """),
    "list_pop": changed("""            let c = s.defs.clone()
            let last = try { c.pop()? } catch { std.NotFound { .. } => s.defs[0].clone() }
            u = "${s.defs.len() - c.len()} ${last.path}" """),
    "list_set": changed("""            let c = fields.clone()
            c[0] = c[1].clone()
            u = "${show_field(c[0])} ${show_field(fields[0])}" """),
    "nested_name": changed("""            let c = fields.clone()
            c[0].name = "inner"
            u = "${show_field(c[0])} ${show_field(fields[0])}" """),
    "nested_push": changed("""            let c = fields.clone()
            let a = c[0].attrs[0].clone()
            c[0].attrs.push(a)
            u = "${show_field(c[0])} ${show_field(fields[0])}" """),
    "nested_pop": changed("""            let c = fields[0].clone()
            c.attrs.truncate(0)
            u = "${show_field(c)} ${show_field(fields[0])}" """),
    "nested_key": changed("""            let c = fields[0].clone()
            c.attrs[0].key = "other"
            u = "${show_field(c)} ${show_field(fields[0])}" """),
    "mut_argument": changed("""            let c = fields[0].clone()
            rename(mut c)
            cut(mut c.attrs)
            u = show_field(c)"""),
    "consumed": changed("""            for c in fields.clone() { u = "${u}${c.name}" }
            let n: u64 = 0
            for c in s.defs.clone() { n = n + if c.path == "" { 100 } else { 1 } }
            u = "${u} ${n == defs}" """),
    # The run starts again at the first write. Nothing of the first may be left.
    "late": changed("""            let log: std.Vec<str> = []
            for i in 0..50 { log.push("log ${i}") }
            let c = fields[0].clone()
            c.name = "late"
            log.push(c.name.clone())
            u = "${log.len()} ${log[50]} ${WORDS[2]}" """),
    "two_clones": changed("""            let c = fields[0].clone()
            let e = fields[0].clone()
            c.name = "first"
            e.attrs.truncate(0)
            u = "${show_field(c)} ${show_field(e)}" """),
    # Short fixed texts. Each was "true" once.
    "fixed_text": deriver("""            let none: std.Option<u64> = std.Option.None
            let some: std.Option<u64> = std.Option.Some { value: 3 }
            t = "${f.name == "x"} ${f.name == "z"} ${none is std.Option.None} ${some is std.Option.None}" """),
    "keep_flat": deriver("""            let a = flat(40)
            let b = flat(5)
            t = "${a} ${b} ${WORDS[0]} ${WORDS[1]} ${WORDS[2]}" """),
    "keep_words": deriver("""            let a = words(40)
            let b = words(5)
            t = "${a.a} ${a.b} ${b.a} ${b.b}" """),
    "keep_text": deriver("""            let a = text(40)
            let b = text(5)
            let c = same(move a.clone())
            let d = same(move f.name.clone())
            t = "${a} ${b} ${c} ${d} ${waste(9)}" """),
    "keep_record": deriver("""            let a = named(40)
            let b = named(5)
            let k = waste(20)
            t = "${a.text} ${a.list[1]} ${b.text} ${b.list[0]} ${k}" """),
    "keep_mut_list": deriver("""            let out: std.Vec<str> = ["first"]
            let k = fill(mut out, 30)
            let m = waste(60)
            for x in out { t = "${t}${x};" }
            t = "${t}${k} ${m}" """),
    "keep_mut_record": deriver("""            let out = named(3)
            put(mut out, 12)
            let m = waste(60)
            t = "${out.text} ${out.list[0]} ${out.list[2]} ${m}" """),
    "keep_option": deriver("""            let a = maybe(30)
            let b = maybe(1)
            let m = waste(60)
            let x = match a { std.Option.Some { value } => value, _ => 0 }
            t = "${x} ${b is std.Option.None} ${m}" """),
    "keep_error": deriver("""            let a = try { fails_at(1)? } catch { Bad { why: _ } => 100 }
            let b = try { text(fails_at(30)?) } catch { Bad { why } => why }
            let m = waste(60)
            t = "${a} ${b} ${m}" """),
    # Every kind of part, changed in the clone, then in what was cloned.
    "clone_parts": deriver("""            let a = deep()
            let b = a.clone()
            b.pair.0.tags.push("new")
            b.pair.0.n = 50
            b.pairs[0].a = 70
            b.lists[1].push(99)
            b.lists.push([100])
            b.both.all.push(17)
            b.plain.a = 170
            let c = a.clone()
            a.lists[0].push(5)
            a.pairs[1].b = 1
            a.tree = Tree.One { leaf: leaf(60) }
            a.maybe = std.Option.None
            let e = a.clone()
            t = "${show_deep(a)} | ${show_deep(b)} | ${show_deep(c)} | ${show_deep(e)}" """),
    "clone_list": deriver("""            let a: std.Vec<Deep> = [deep(), deep()]
            let b = a.clone()
            b[1].pair.0.tags.push("new")
            b[0].tree = Tree.Empty
            let m = waste(60)
            t = "${show_deep(a[0])} | ${show_deep(a[1])} | ${show_deep(b[0])} | ${show_deep(b[1])} ${m}" """),
    # A record with a list, a box and an enum with a payload: each written through the clone, then through the original.
    "clone_box": deriver("""            let a = Held { list: ["l"], boxed: std.Box.new(leaf(1)), tree: Tree.One { leaf: leaf(2) } }
            let b = a.clone()
            b.list.push("new")
            let in_b = b.boxed.view_of_mut()
            write_leaf(mut in_b[0])
            b.tree = write_tree(move b.tree)
            t = "${show_held(a)} | ${show_held(b)}"
            let c = a.clone()
            a.list[0] = "set"
            a.boxed.set(leaf(7))
            a.tree = write_tree(move a.tree)
            let all: std.Vec<Held> = [a.clone(), c.clone()]
            let in_c = c.boxed.view_of_mut()
            write_leaf(mut in_c[0])
            t = "${t} | ${show_held(a)} | ${show_held(c)} | ${show_held(all[0])} | ${show_held(all[1])}" """),
    # More than the limit of 4 MB in all, little of it at once. Blood has no such limit.
    "much_waste": deriver("""            let n: u64 = 0
            for i in 0..600 { n = n + flat(40 + i % 3) }
            t = "${n}" """),
}

if __name__ == "__main__":
    real.PROGRAMS = PROGRAMS
    real.main()
