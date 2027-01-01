"""Random matches over nested enums, records, tuples, bools, numbers and text, with guards.

Each match is run with every value of its type. The verdict (complete, a case missing, an arm that is
never reached) and the result are predicted here by trying each arm on each value; with --oracle the
prediction is checked against Blood too. A wrong "complete" would be a silent wrong value.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import itertools
from pathlib import Path
import random
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as v

NUM = {"u64": [1, 2, 3, 9], "i64": [-1, 1, 9], "u8": [1, 2, 9]}  # 9 stands for every number no pattern names
TEXT = ['"a"', '"b"', '"zz"']


class Program:
    def __init__(self, rng):
        self.r, self.decls, self.guard, self.names = rng, [], False, 0

    def type(self, depth):
        """A type is (name, constructors); a constructor is (spelling, value spelling, labels, parts)."""
        r = self.r
        leaf = depth == 0 or r.random() < .2
        kind = r.choice(["bool", "bool", "num", "text", "open"] if leaf else ["enum", "enum", "option", "tuple", "record", "generic"])
        if kind == "bool":
            return "bool", [(s, s, None, []) for s in ("true", "false")]
        if kind == "num":
            name = r.choice(list(NUM))
            return name, [(str(n), str(n), "literal", []) for n in NUM[name]]
        if kind == "text":
            return "str", [(s, s, "literal", []) for s in TEXT]
        if kind == "open":  # a type parameter of the function
            return "K", [("", "5", "open", [])]
        self.names += 1
        n = self.names
        if kind == "option":
            t = self.type(depth - 1)
            return f"Option<{t[0]}>", [(".Some", ".Some", None, [t]), (".None", ".None", None, [])]
        if kind == "generic":
            t = self.type(depth - 1)
            self.decls.append(f"enum G{n}<A> {{ One(A), Two(bool, A), No }}")
            b = "bool", [(s, s, None, []) for s in ("true", "false")]
            return f"G{n}<{t[0]}>", [(".One", ".One", None, [t]), (".Two", ".Two", None, [b, t]), (".No", ".No", None, [])]
        if kind == "tuple":
            parts = [self.type(depth - 1) for _ in range(r.choice([2, 2, 3]))]
            return "(" + ", ".join(p[0] for p in parts) + ")", [("", "", None, parts)]
        def fields(parts):
            return ", ".join(f"f{i}: {p[0]}" for i, p in enumerate(parts))
        # A type parameter cannot be named by a plain declaration, so these are generic over it.
        if kind == "record":
            parts = [self.type(depth - 1) for _ in range(r.choice([1, 2]))]
            g = "<K>" if any("K" in p[0] for p in parts) else ""
            self.decls.append(f"struct S{n}{g} {{ {fields(parts)} }}")
            return f"S{n}{g}", [(f"S{n}", f"S{n}", "fields", parts)]
        cons, text = [], []
        for i in range(r.choice([2, 3])):
            parts = [self.type(depth - 1) for _ in range(r.choice([0, 1, 1, 2]))]
            labels = "fields" if parts and r.random() < .3 else None
            cons.append((f".V{i}", f".V{i}", labels, parts))
            text.append(f"V{i}" + (f" {{ {fields(parts)} }}" if labels else f"({', '.join(p[0] for p in parts)})" if parts else ""))
        g = "<K>" if any("K" in p[0] for c in cons for p in c[3]) else ""
        self.decls.append(f"enum E{n}{g} {{ {', '.join(text)} }}")
        return f"E{n}{g}", cons

    # A pattern is None (takes all), ("or", [patterns]) or (constructor, [patterns]).
    def split(self, t):
        """Patterns that together take every value of t once."""
        if t[1][0][2] == "open":
            return [None]
        if t[1][0][2] == "literal":
            used = self.r.sample(range(len(t[1]) - 1), self.r.randint(1, len(t[1]) - 1))
            return [(i, []) for i in used] + [None]
        return [(i, [None] * len(c[3])) for i, c in enumerate(t[1])]

    def refine(self, p, t):
        """The pattern p cut at one random place that takes everything, or None when there is none."""
        if p is None:
            s = self.split(t)
            return s if len(s) > 1 or s[0] is not None else None
        i, sub = p
        parts = t[1][i][3]
        for k in self.r.sample(range(len(parts)), len(parts)):
            cut = self.refine(sub[k], parts[k])
            if cut:
                return [(i, sub[:k] + [c] + sub[k + 1:]) for c in cut]
        return None

    def widen(self, p):
        """The pattern p with one part, or all of it, replaced by one that takes everything."""
        if p is None or p[0] == "or" or not p[1] or self.r.random() < .2:
            return p if p and p[0] != "or" and self.r.random() < .5 else None
        k = self.r.randrange(len(p[1]))
        return p[0], p[1][:k] + [self.widen(p[1][k])] + p[1][k + 1:]

    def show(self, p, t):
        r = self.r
        if p is None:
            return "_"
        if p[0] == "or":
            return " | ".join(self.show(q, t) for q in p[1])
        name, _, labels, parts = t[1][p[0]]
        if labels == "literal":
            if name == "2" and r.random() < .4:
                return {"u64": "LIM", "u8": "LOW"}[t[0]]
            return hex(int(name)) if name.isdigit() and r.random() < .2 else name
        subs = [self.show(q, u) for q, u in zip(p[1], parts)]
        if labels == "fields":
            named = [f"f{i}: {s}" for i, s in enumerate(subs) if s != "_" or r.random() < .5]
            if r.random() < .3:
                r.shuffle(named)
            return f"{name} {{ {', '.join(named + ['..'] * (len(named) < len(subs)))} }}"
        return name + (f"({', '.join(subs)})" if subs else "")

    def values(self, t):
        out = []
        for i, (_, name, labels, parts) in enumerate(t[1]):
            for subs in itertools.product(*(self.values(p) for p in parts)):
                text = [s for s, _ in subs]
                if labels == "fields":
                    body = " { " + ", ".join(f"f{k}: {s}" for k, s in enumerate(text)) + " }"
                else:
                    body = f"({', '.join(text)})" if text else ""
                out.append((name + body, (i, [w for _, w in subs])))
        return out

    def takes(self, p, w):
        if p is None:
            return True
        if p[0] == "or":
            return any(self.takes(q, w) for q in p[1])
        return p[0] == w[0] and all(self.takes(q, x) for q, x in zip(p[1], w[1]))


def count(t):
    n = 0
    for c in t[1]:
        k = 1
        for p in c[3]:
            k *= count(p)
        n += k
    return n


def program(seed):
    rng = random.Random(seed)
    while True:
        p = Program(rng)
        t = p.type(rng.choice([1, 2, 2, 3]))
        if 3 <= count(t) <= 40 and t[1][0][2] not in ("literal", "open"):
            break
    arms = [None]
    for _ in range(rng.randint(1, 7)):
        i = rng.randrange(len(arms))
        cut = p.refine(arms[i], t)
        if cut and len(arms) + len(cut) <= 24:
            arms[i:i + 1] = cut
    # Alternatives, some of them inside a payload.
    for _ in range(rng.choice([0, 0, 1, 2])):
        if len(arms) > 2:
            i = rng.randrange(len(arms) - 1)
            a, b = arms[i], arms[i + 1]
            if a is None or b is None:
                continue
            flat = lambda q: q[1] if q[0] == "or" else [q]
            if a[0] == b[0] != "or" and len(a[1]) == 1 and None not in (a[1][0], b[1][0]):
                merged = (a[0], [("or", flat(a[1][0]) + flat(b[1][0]))])
            else:
                merged = ("or", flat(a) + flat(b))
            arms[i:i + 2] = [merged]
    arms = [[a, None] for a in arms]
    act = rng.random()
    if act < .3 and len(arms) > 1:
        del arms[rng.randrange(len(arms))]  # a case is missing
    elif act < .4:
        arms.insert(rng.randrange(len(arms) + 1), [rng.choice(arms)[0], None])  # an arm twice
    elif act < .6:
        arms.append([None, None])
        for _ in range(rng.randint(1, 2)):
            if len(arms) > 2:
                del arms[rng.randrange(len(arms) - 1)]
    if rng.random() < .3:
        rng.shuffle(arms)
    if rng.random() < .35:
        k = rng.randrange(len(arms))
        p.guard = True
        if rng.random() < .6:
            arms.insert(k, [arms[k][0], "g"])  # a guard before the same arm without one
        else:
            arms[k][1] = "g"
        # More guards, some on an arm that is broader than its neighbours: it takes values and lets them through.
        for _ in range(rng.choice([0, 1, 2, 3])):
            k = rng.randrange(len(arms))
            arms.insert(k, [p.widen(arms[rng.randrange(k, len(arms))][0]), rng.choice(["g", "g", "!g"])])
    values = p.values(t)
    full = all(any(g is None and p.takes(a, w) for a, g in arms) for _, w in values)
    idle = any(all(not p.takes(a, w) or any(h is None and p.takes(b, w) for b, h in arms[:i]) for _, w in values)
               for i, (a, g) in enumerate(arms))
    body = ", ".join(f"{p.show(a, t)}{f' if {g}' if g else ''} => {i + 1}" for i, (a, g) in enumerate(arms))
    form = rng.choice(["tail", "let", "arg", "closure"])
    match = f"match v {{ {body} }}"
    if form == "let":
        match = f"let r: u64 = {match}\n    r"
    elif form == "arg":
        match = f"same({match})"
    elif form == "closure":
        match = f"call(1, |n: u64| -> u64 {{ n - n + {match} }})"
    generic = "<K>" if re.search(r"\bK\b", t[0]) else ""
    lines = ["const LIM: u64 = 2", "const LOW: u8 = 2", "fn same(n: u64) -> u64 { n }",
             "fn call(n: u64, c: u64 -> u64) -> u64 { c(n) }"] + p.decls
    lines += [f"fn f{generic}(v: {t[0]}, g: bool) -> u64 {{\n    {match}\n}}", "fn main() -> u8 {", "    let h: u64 = 7"]
    h, concrete = 7, re.sub(r"\bK\b", "u64", t[0])
    for i, (text, w) in enumerate(values):
        lines.append(f"    let v{i}: {concrete} = {text}")
        for g in (True, False) if p.guard else (True,):
            lines.append(f"    h = (h * 31 + f(v{i}, {str(g).lower()})) % 251")
            got = next((k + 1 for k, (a, c) in enumerate(arms) if (not c or g == (c == 'g')) and p.takes(a, w)), 0)
            h = (h * 31 + got) % 251
    lines += ["    h.to_u8()", "}"]
    program.stats = sum(1 for _, g in arms if g), any(
        g and p.takes(a, w) and p.takes(b, w) for i, (a, g) in enumerate(arms) for b, _ in arms[i + 1:] for _, w in values)
    return "\n".join(lines) + "\n", "missing" if not full else "idle" if idle else (h, b"", b""), h


def blood(text):
    with tempfile.TemporaryDirectory(dir=v.BUILD) as d:
        d = Path(d)
        v.package(d, {"m.blood": text.encode()})
        c = v.run(v.oracle(db="s", mode="dev"), d, False)
        return v.observe(d / "cpu_dev") if not c.returncode else c.stderr.decode().split("\n")[0][:240]


def main():
    q = argparse.ArgumentParser()
    q.add_argument("--n", type=int, default=400)
    q.add_argument("--seed", type=int, default=1)
    q.add_argument("--oracle", action="store_true", help="ask Blood too")
    q.add_argument("--gpu", type=Path, default=v.BUILD / "blood-gpu")
    q.add_argument("--no-gpu", action="store_true")
    q.add_argument("--jobs", type=int, default=8)
    a = q.parse_args()
    cases = {s: program(s) for s in range(a.seed, a.seed + a.n)}
    bad = 0
    known = 0
    kinds = {k: sum(w == k for _, w, _ in cases.values()) for k in ("missing", "idle")}
    def wrong(s, who, got):
        nonlocal bad
        bad += 1
        if bad <= 12:
            print(f"seed {s}: {who} {got}, expected {cases[s][1]}")
            (v.BUILD / f"match_random_{s}.blood").write_text(cases[s][0])
    if a.oracle:
        with ThreadPoolExecutor(a.jobs) as pool:
            for s, got in zip(cases, pool.map(lambda c: blood(c[0]), cases.values())):
                want = cases[s][1]
                sort = "missing" if "non_exhaustive" in str(got) or "not exhaustive" in str(got) else "idle" if "unreachable_match_arm" in str(got) else got
                if sort != want:
                    wrong(s, "Blood", got)
    if not a.no_gpu:
        with tempfile.TemporaryDirectory(dir=v.BUILD) as d:
            d = Path(d)
            for s, c in cases.items():
                (d / f"{s}.blood").write_text(c[0])
            lines = "".join(f"{d / str(s)}\t{d / str(s)}.blood\n" for s in cases)
            p = subprocess.run([str(a.gpu.resolve()), "--server"], input=lines, capture_output=True, text=True, timeout=600)
            codes = re.findall(r"^[012]$", p.stdout, re.M)
            if len(codes) != len(cases):
                sys.exit(f"the compiler answered {len(codes)} of {len(cases)} programs: {p.stderr[-300:]}")
            for (s, (_, want, h)), code in zip(cases.items(), codes):
                got = v.observe(d / str(s)) if code == "0" else "refused"
                if want == "idle":  # known gap: accepted where the plain checks already prove the match
                    known += got != "refused"
                    if got not in ("refused", (h, b"", b"")):
                        wrong(s, "compiler", got)
                elif got != ("refused" if want == "missing" else want):
                    wrong(s, "compiler", got)
    good = len(cases) - sum(kinds.values())
    print(f"random matches: {len(cases)} ({good} complete, {kinds['missing']} with a missing case, {kinds['idle']} with an idle arm, "
          f"{known} of those accepted), {bad} wrong")
    return bool(bad)


if __name__ == "__main__":
    sys.exit(main())
