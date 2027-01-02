#!/usr/bin/env python3
"""Random functions for the ownership flow pass: two compilers must give the same verdict, message and byte.

A function with more than 64 moves and borrows is not walked as a whole (Owner::plan in src/own.cuh), and a
range that is too narrow would accept what Blood refuses. The generator follows which locals are alive, so
most programs are valid, and gives about half of them one error, often far from the declaration.

  random_flow.py OLD NEW [--first I] [--count N] [--seed S] [--sample N]   (run it under bench/gpu.sh check)

Every difference is put to Blood, as are --sample programs on which both agree. A difference passes where NEW
has Blood's verdict and, if it refuses, names Blood's line or the same error at the place where it shows (see
same_error). Where Blood's own lowering fails it has no verdict; such programs are counted apart.
--print I writes program I.
"""
import argparse, collections, json, random, re, subprocess as sp, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from check import ROOT, ask

PRELUDE = """struct R { s: str, n: u64 }
struct S { a: R, b: R }
fn mk(n: u64) -> R { R { s: "x", n: n } }
fn mks(n: u64) -> S { S { a: mk(n), b: mk(n) } }
fn eat(move r: R) -> u64 { r.n }
fn eats(move r: S) -> u64 { r.a.n }
fn look(r: R) -> u64 { r.n }
fn looks(r: S) -> u64 { r.a.n }
fn poke(mut r: R) { r.n = 1 }
fn pokes(mut r: S) { r.a.n = 1 }
fn run(g: (u64) -> u64) -> u64 { g(1u64) }
fn opt(c: u64) -> Option<R> { if c > 1u64 { .Some(mk(c)) } else { .None } }
fn main() -> u8 { 0u8 }
"""
MAKE, EAT, LOOK, POKE = (dict(R=r, S=s) for r, s in (("mk", "mks"), ("eat", "eats"), ("look", "looks"), ("poke", "pokes")))


class Local:
    def __init__(self, name, ty, kind, loop, lenders=()):
        self.name, self.ty, self.kind, self.loop, self.lenders = name, ty, kind, loop, lenders
        self.gone, self.parts, self.valid, self.used, self.lost, self.mixed, self.pins = False, frozenset(), True, False, False, False, 0

    def state(self):
        # Not used and lost: for those Blood does not ask which way control went.
        return self.gone, self.parts, self.valid, self.mixed

    def restore(self, state):
        self.gone, self.parts, self.valid, self.mixed = state

    # mixed: some ways here took a part and others did not. Blood fails on an assignment to that part.
    @property
    def whole(self):
        return not self.gone and not self.parts and self.valid


class Program:
    def __init__(self, key, many):
        self.r = r = random.Random(key)
        self.many, self.out, self.locals, self.loop, self.names = many, [], [], 0, 0
        self.left = self.size = r.randint(250, 800) if many else r.randint(14, 60)
        self.error = r.choice(("use", "use", "use", "lent", "again", "loop", "part", "defer", "mut")) if r.random() < .55 else None
        self.when = r.randint(0, self.size * 3 // 4)  # the error comes when this few statements are left
        self.injected = None
        self.closure = 0
        self.brief = r.random() < .6  # most locals are used soon after their declaration, or at any distance
        params, before, after = [], "", ""
        for i in range(r.randint(1, 5)):
            kind, ty = r.choice(("move", "mut", "read")), r.choice("RS")
            self.locals.append(Local(f"p{i}", ty, kind, 0))
            params.append(f"{'' if kind == 'read' else kind + ' '}p{i}: {ty}")
        if r.random() < .3:
            v = r.choice(self.locals)
            before = f" requires {v.name}.{'n' if v.ty == 'R' else 'a.n'} > 0"
        if r.random() < .3:
            v = r.choice(self.locals)
            v.pins += 1
            after = f" ensures {{ x => x >= {v.name}.{'n' if v.ty == 'R' else 'a.n'} }}"
        self.block(self.size, True)
        self.settle(self.locals)
        self.text = (PRELUDE + f"fn f({', '.join(params)}, c: u64) -> u64{before}{after} {{\nlet t = 0u64\n"
                     + "\n".join(self.out) + "\nt }\n")

    def say(self, line):
        self.out.append(line)
        named = set(re.findall(r"\b[vp]\d+\b", line))
        for q in self.locals:
            q.used |= any(o.name in named for o in q.lenders)

    def pick(self, test):
        """A local by that test: one of the newest, one of the oldest or any."""
        found = [v for v in self.locals if not v.lost and test(v)]
        if not found:
            return None
        if self.brief and self.r.random() < .93:
            return self.r.choice(found[-4:])
        return self.r.choice(found[:4] if self.r.random() < .5 else found)

    def fresh(self):
        self.names += 1
        return f"v{self.names}"

    def declare(self, local):
        for v in self.locals:
            if v.name == local.name:
                v.name = None  # shadowed
        self.locals.append(local)

    def movable(self, v):
        return (v.name and v.whole and v.kind != "view" and v.kind != "read" and not v.pins and v.loop == self.loop
                and (v.kind != "hold" or not v.used and all(o.whole and o.kind in ("own", "move") and not o.pins and o.loop == self.loop for o in v.lenders)))

    def end_views(self, v):
        for q in self.locals:
            if v in q.lenders:
                q.valid = False

    def lent(self, v):
        return any(v in q.lenders and q.valid and not q.gone for q in self.locals)

    def move(self, v):
        for o in (v, *v.lenders):
            self.end_views(o)
            o.gone = True
        for o in v.lenders:
            o.lost = True  # Blood lets nobody name it again, not even to give it a new value

    def settle(self, which):
        """A mut parameter is whole when the function ends."""
        for v in which:
            if v.kind == "mut" and v.name and (v.gone or v.parts):
                if self.error == "mut" and not self.injected:
                    self.injected = "mut"
                    continue
                self.say(f"{v.name} = {MAKE[v.ty]}(c)")
                v.gone, v.parts, v.mixed = False, frozenset(), False

    def inject(self):
        kind = self.error
        if kind == "use":
            v = self.pick(lambda v: v.name and v.gone and v.kind != "mut")
            if v:
                self.say(self.r.choice((f"t = {LOOK[v.ty]}({v.name})", f"t = {EAT[v.ty]}(move {v.name})", f"{POKE[v.ty]}(mut {v.name})")))
        elif kind == "part":
            v = self.pick(lambda v: v.name and v.parts and not v.gone)
            if v:
                self.say(self.r.choice((f"t = look({v.name}.{min(v.parts)})", f"t = looks({v.name})")))
        elif kind == "lent":
            q = self.pick(lambda q: q.name and q.kind == "view" and q.valid and all(o.name and o.whole and o.kind in ("own", "move", "mut") for o in q.lenders))
            v = q and self.r.choice(q.lenders)
            if v:
                self.say(self.r.choice((f"{POKE[v.ty]}(mut {v.name})", f"{v.name} = {MAKE[v.ty]}(c)")) if v.loop != self.loop or v.kind == "mut" or self.r.random() < .5
                         else f"t = {EAT[v.ty]}(move {v.name}); {v.name} = {MAKE[v.ty]}(c)")
                for _ in range(self.r.choice((0, 1, 5))):
                    self.say(f"t = t + {self.r.randint(1, 9)}u64")
                self.say(f"t = {LOOK[q.ty]}({q.name})")
                self.end_views(v)
        elif kind == "again":
            # Outside of loops and closures, naming the owner again ends its views.
            q = self.pick(lambda q: q.name and q.kind == "view" and q.valid and len(q.lenders) == 1 and q.lenders[0].name and q.lenders[0].whole and q.lenders[0].kind in ("own", "move"))
            v = q and q.lenders[0]
            if v:
                self.say(f"let {self.fresh()} = {v.name}")
                self.say(f"t = {LOOK[q.ty]}({q.name})")
                self.end_views(v)
        elif kind == "defer":
            v = self.pick(lambda v: v.name and v.whole and v.kind in ("own", "move") and v.pins and v.loop == self.loop)
            if v:
                self.say(f"t = {EAT[v.ty]}(move {v.name})")
                self.move(v)
        elif kind == "loop":
            v = self.loop and self.pick(lambda v: v.name and v.whole and v.kind in ("own", "move") and not v.pins and v.loop < self.loop)
            if v:
                self.say(f"if t > {self.r.randint(1, 9)}u64 {{ t = {EAT[v.ty]}(move {v.name}) }}")
                self.move(v)
        else:
            return
        if v:
            self.injected = kind

    def arms(self, heads, tail="}"):
        """Alternatives from the same state. What any of them took is gone after them."""
        r, before, ends = self.r, [(v, v.state()) for v in self.locals], []
        names = [(v, v.name) for v in self.locals]
        share = r.choice((1, 2, 3, 6)) if self.loop or not self.many or r.random() < .93 else 150
        for at, (head, bound) in enumerate(heads):
            for v, state in before:
                v.restore(state)
            for v, name in names:
                v.name = name
            self.say(head)
            known = len(self.locals)
            if bound:
                self.declare(Local(bound, "R", "own", self.loop))
            # Blood does not look at what follows when every arm leaves.
            leaves = self.block(share, False, bool(ends) or at + 1 < len(heads))
            del self.locals[known:]
            if not leaves:
                ends.append([v.state() for v, _ in before])
        self.say(tail)
        for v, name in names:
            v.name = name
        for i, (v, state) in enumerate(before):
            got = [e[i] for e in ends] or [state]
            v.restore((any(g[0] for g in got), frozenset().union(*(g[1] for g in got)), all(g[2] for g in got),
                       any(g[3] or g[1] != got[0][1] for g in got)))

    def block(self, count, top, leave=True):
        """Statements in a scope of their own. True when it leaves by return or break."""
        r, known, names = self.r, len(self.locals), [(v, v.name) for v in self.locals]
        pinned, leaves = [], False
        while count > 0 and (top or self.left > 0):
            count -= 1
            self.left -= 1
            if self.error and self.error != "mut" and not self.injected and self.left <= self.when:
                self.inject()
            self.statement(pinned, top)
        if leave and not top and not self.closure and r.random() < .12:
            # Leaving allows what a loop would otherwise do twice.
            inside = self.loop and r.random() < .6
            v = self.pick(lambda v: v.name and v.whole and v.kind in ("own", "move") and not v.pins and v.loop <= self.loop)
            if v and not inside:
                self.say(f"t = {EAT[v.ty]}(move {v.name})")
            mended = [(v, v.state()) for v in self.locals]
            if not inside:
                self.settle(self.locals)
            self.say("break" if inside else "return t")
            for v, state in mended:
                v.restore(state)
            leaves = True
        for v in pinned:
            v.pins -= 1
        del self.locals[known:]
        for v, name in names:
            v.name = name
        return leaves

    def statement(self, pinned, top):
        r = self.r
        x = r.random()
        alive = lambda v: v.name and v.whole
        if x < .20:
            ty = r.choice("RRS")
            name = r.choice([v.name for v in self.locals if v.name and v.kind != "mut" and not v.pins] or ["v0"]) if not self.closure and r.random() < .12 else self.fresh()
            self.say(f"let {name} = {MAKE[ty]}(c)")
            self.declare(Local(name, ty, "own", self.loop))
        elif x < .32:
            if v := self.pick(alive):
                self.say(f"t = t + {LOOK[v.ty]}({v.name})")
                v.used |= self.closure > 0
        elif x < .44:
            if v := self.pick(self.movable):
                self.say(f"t = {EAT[v.ty]}(move {v.name})")
                self.move(v)
        elif x < .52:
            # One branch takes it, and the other may look at it.
            if v := self.pick(self.movable):
                other = r.choice(("", f" else {{ t = {LOOK[v.ty]}({v.name}) }}"))
                self.say(f"if t > {r.randint(1, 9)}u64 {{ t = {EAT[v.ty]}(move {v.name}) }}{other}")
                self.move(v)
        elif x < .58:
            if v := self.pick(lambda v: v.name and v.ty == "S" and v.kind in ("own", "move", "mut") and not v.gone and len(v.parts) < 2 and not v.pins and v.loop == self.loop):
                part = r.choice([p for p in "ab" if p not in v.parts])
                self.say(f"t = eat(move {v.name}.{part})")
                self.end_views(v)
                v.parts |= {part}
        elif x < .65:
            if v := self.pick(lambda v: v.name and v.kind in ("own", "move", "mut") and (v.gone or v.parts) and v.loop == self.loop):
                self.end_views(v)
                if v.parts and not v.gone and not v.mixed and r.random() < .6:
                    part = min(v.parts)
                    self.say(f"{v.name}.{part} = mk(c)")
                    v.parts -= {part}
                else:
                    self.say(f"{v.name} = {MAKE[v.ty]}(c)")
                    v.gone, v.parts, v.mixed = False, frozenset(), False
            elif v := self.pick(lambda v: v.name and len(v.parts) == 1 and not v.gone and not self.closure):
                self.say(f"t = look({v.name}.{'b' if 'a' in v.parts else 'a'})")
        elif x < .70:
            if v := self.pick(lambda v: alive(v) and v.kind in ("own", "move", "mut") and not v.pins and (v.loop == self.loop or not self.lent(v))):
                self.say(f"{POKE[v.ty]}(mut {v.name})")
                self.end_views(v)
        elif x < .80:
            if v := self.pick(lambda v: alive(v) and v.kind in ("own", "move", "mut", "read") and (v.loop == self.loop or not self.lent(v))):
                kind, name = r.choice(("view", "view", "hold")), self.fresh()
                self.say(f"let {name}{': view ' + v.ty if kind == 'view' else ''} = {v.name}")
                self.end_views(v)
                self.declare(Local(name, v.ty, kind, self.loop, (v,)))
        elif x < .81:
            v, w = (self.pick(lambda v: alive(v) and v.kind == "own" and v.loop == self.loop and not self.lent(v)) for _ in range(2))
            if v and w and v is not w and v.ty == w.ty:
                name = self.fresh()
                self.say(f"let {name}: view {v.ty} = if t > 3u64 {{ {v.name} }} else {{ {w.name} }}")
                self.declare(Local(name, v.ty, "view", self.loop, (v, w)))
        elif x < .83:
            if not self.closure and (v := self.pick(lambda v: alive(v) and v.kind in ("own", "move", "read") and not v.pins)):
                self.say(f"defer {{ {LOOK[v.ty]}({v.name}); }}")
                v.pins += 1
                pinned.append(v)
        elif self.left < 3:
            return
        elif x < .90:
            self.branch()
        elif x < .97:
            self.repeat()
        elif not self.closure:
            if v := self.pick(alive):
                self.say(f"t = run(|x| {{ let y = mk(x)")
                self.inner("closure", lambda: self.say(f"x + {LOOK[v.ty]}({v.name}) }})"))
                v.used = True  # a closure captured it

    def branch(self):
        r = self.r
        if r.random() < .7:
            between = [(f"}} else if t > {r.randint(1, 9)}u64 {{", None)] if r.random() < .5 else []
            self.arms([(f"if c > {r.randint(1, 9)}u64 {{", None), *between, ("} else {", None)])
        else:
            name = self.fresh()
            self.arms([(f"match opt(c) {{ .Some({name}) => {{", name), ("}, .None => {", None)], "} }")

    def inner(self, kind, end):
        """A body that may run again: nothing from outside is taken in it."""
        self.loop += 1
        self.closure += kind == "closure"
        self.block(self.r.choice((1, 2, 4, 8)) if self.loop > 1 or not self.many or self.r.random() < .85 else 200, False)
        self.closure -= kind == "closure"
        self.loop -= 1
        end()

    def repeat(self):
        r, states = self.r, [(v, v.state()) for v in self.locals]
        kind = r.choice(("for", "while", "loop"))
        self.say(f"for {self.fresh()} in 0u64..c {{" if kind == "for" else "while t < 9u64 {" if kind == "while" else "loop {\nif t > 9u64 { break }")
        self.inner(kind, lambda: self.say("}"))
        for v, (gone, parts, valid, mixed) in states:
            v.restore((gone or v.gone, parts | v.parts, valid and v.valid, mixed or v.mixed or parts != v.parts))


def blood(source):
    """Blood's rule, or accept, the lines it names, the offending one first, and the locals it names."""
    code, said = ask(source)
    if code == 0:
        return "accept", [], []
    rule = re.search(r"(?:rejected|unsupported) (\w+)", said)[1]
    if "BIR ownership rule UseUninit" in said:
        rule = "lowering"  # its own lowering gave up. That says nothing about the program
    return rule, [int(x) for x in re.findall(r"main\.blood:(\d+)", said)], re.findall(r"`(\w+)`", said.split("\n")[0])


KINDS = {"live_view": "value changed while a view of it is live", "use_after_move": "use of a moved value", "mut_place_empty": "mut parameter left moved-out"}
LEAVES = re.compile(r"\s*(\}|return\b|break\b|continue\b|loop\b|while\b|for\b)")


def same_error(source, said, line, rule, names, first):
    """Whether an error reported at another line than Blood's is the same one. Blood points at the statement
    that spoils the value or at the defer, we at where it shows: the next use, or where control leaves.
    A closure that moves what it captured is refused at its own line, `first`; we name the use inside."""
    if rule == "closure" and said.startswith(KINDS["use_after_move"]):
        rows, open_ = source.split("\n")[first - 1:line], 0
        for row in rows[:-1]:
            open_ += row.count("{") - row.count("}")
        return "|x|" in rows[0] and open_ > 0
    if not said.startswith(KINDS.get(rule, "?")):
        return False
    if rule == "mut_place_empty":
        return True  # at the exit there, at the name of the function here
    text = source.split("\n")[line - 1]
    return bool(LEAVES.match(text)) or any(re.search(rf"\b{n}\b", text) for n in names)


CRASHED = "no answer"


def answers(binary, folder, count, first=0):
    """What the compiler says about each program. One that crashes it gets no answer, and a new server goes on."""
    start = lambda: sp.Popen([binary, "--server"], text=True, stdin=sp.PIPE, stdout=sp.PIPE, stderr=sp.STDOUT)
    server = start()
    out, crashes = [], 0
    for i in range(count):
        server.stdin.write(f"{folder}/{Path(binary).name}.out\t{folder}/{i}.blood\n")
        server.stdin.flush()
        said, heard = [], ""
        while not (line := server.stdout.readline()).strip().isdigit():
            if not line:
                break
            heard = line.strip()
            if m := re.search(r"(\S[^:]*?) at (?:byte|token) \d+.*", line):
                said.append(m.group(0).strip())
        if not line:
            crashes += 1
            print(f"CRASH program {first + i}: {Path(binary).name} ended with {server.wait()}, last said {heard!r}", flush=True)
            if crashes == 20:
                sys.exit(f"{binary} crashed 20 times")
            out.append(CRASHED)
            server = start()
            continue
        out.append("accept" if line.strip() == "0" else " ".join(said) or "refused")
    server.stdin.close()
    server.wait()
    return out


def main():
    a = argparse.ArgumentParser()
    a.add_argument("old", nargs="?")
    a.add_argument("new", nargs="?")
    a.add_argument("--count", type=int, default=6000)
    a.add_argument("--first", type=int, default=0, help="number of the first program, to run in parts")
    a.add_argument("--seed", type=int, default=20261230)
    a.add_argument("--sample", type=int, default=100)
    a.add_argument("--save", help="write what NEW says to this file; OLD may be such a file")
    a.add_argument("--count-only", action="store_true", help="do not ask Blood")
    a.add_argument("--print", type=int, dest="show")
    a = a.parse_args()
    make = lambda i: Program(f"{a.seed}-{i}", i % 6 != 0)  # every sixth has few items
    if a.show is not None:
        return print(make(a.show).text, end="")
    with tempfile.TemporaryDirectory(dir=ROOT / ".local/tmp") as folder:
        programs = [make(a.first + i) for i in range(a.count)]
        for i, p in enumerate(programs):
            Path(folder, f"{i}.blood").write_text(p.text)
        # One after the other: a slot of bench/gpu.sh has room for one compiler.
        old, new = map(lambda b: json.loads(Path(b).read_text()) if b.endswith(".json") else answers(b, folder, a.count, a.first), (a.old, a.new))
    if a.save:
        Path(a.save).write_text(json.dumps(new))
    kinds = collections.Counter(re.sub(r" at .*", "", x) for x in new)
    print(f"{a.count} programs from {a.first}, seed {a.seed}, {sum(p.injected is not None for p in programs)} with an error put in; new says {dict(kinds.most_common())}")
    # Without an answer there is nothing to compare. The run fails if NEW gave none.
    crashed = [i for i in range(a.count) if CRASHED in (old[i], new[i])]
    lost = sum(new[i] == CRASHED for i in crashed)
    differ = [i for i in range(a.count) if old[i] != new[i] and i not in crashed]
    if a.count_only:
        print(f"{len(differ)} differences", collections.Counter((old[i] == "accept", new[i] == "accept") for i in differ).most_common())
        print(f"{len(crashed)} without an answer, {lost} of them from NEW")
        sys.exit(lost > 0)
    rng = random.Random(a.seed + a.first)
    same = sorted(rng.sample([i for i in range(a.count) if old[i] == new[i] and i not in crashed], min(a.sample, a.count - len(differ) - len(crashed))))
    with ThreadPoolExecutor(6) as pool:
        said = dict(zip(differ + same, pool.map(lambda i: blood(programs[i].text), differ + same)))
    bad = unsure = 0
    for i in differ:
        rule, lines, names = said[i]
        line = lambda x: programs[i].text.encode()[:int(re.search(r"\d+", x)[0])].count(b"\n") + 1 if x != "accept" else None
        if rule == "lowering":
            unsure += 1
            print(f"?    program {a.first + i}: old {old[i]!r}, new {new[i]!r}, Blood failed in its lowering")
            continue
        right = (new[i] == "accept") == (rule == "accept")
        if right and old[i] != "accept" != new[i]:
            right = line(new[i]) == lines[0] or same_error(programs[i].text, new[i], line(new[i]), rule, names, lines[0])
        bad += not right
        print(f"{'ok  ' if right else 'FAIL'} program {a.first + i}: old {old[i]!r} line {line(old[i])}, new {new[i]!r} line {line(new[i])}, Blood {rule} {lines[:1]}")
    off = [i for i in same if (new[i] == "accept") != (said[i][0] == "accept")]
    for i in off[:20]:
        print(f"both differ from Blood on program {a.first + i}: {new[i]!r}, Blood {said[i][0]} {said[i][1][:1]}, put in: {programs[i].injected}")
    print(f"{len(differ)} differences, {bad} not explained, {unsure} where Blood failed in its lowering; {len(same) - len(off)}/{len(same)} of a sample agree with Blood; {len(crashed)} without an answer, {lost} of them from NEW")
    sys.exit(bad > 0 or lost > 0)


if __name__ == "__main__":
    main()
