"""bench/gpu.sh time python3 tests/deriver_budget.py [--gpu build/blood-gpu]
What derives may cost: real commands beside an endless derive build, and which derives get a result
depends on the source alone. For that, the test looks for the program at the very edge of the limit, where
one more turn of a loop changes the verdict. The edge must be the same in a server, alone with a library,
alone with the library's files as part of the program, and with a comment on top that moves the whole text
by a length that is no multiple of 8. Both sides are then compiled 20 times, alone and in a server that has
other requests in between.
"""
import argparse
import hashlib
import subprocess as sp
import tempfile
from pathlib import Path

import deriver_types
from deriver_real import ROOT, STD

MAIN = "pub fn main() -> u8 { 0 }\n"
TOGETHER = "exceeded the step limit of all derives together"
ENDLESS = """fn derive_endless(s: std.meta.Schema) -> std.meta.DerivePlan {
    let n: u64 = 0
    while true { n = n + 1 }
    std.meta.DerivePlan.Refuse { field: "", reason: "never" }
}
@deriver(derive_endless)
trait Endless { fn val(x: Self) -> u64; }
@derive(Endless)
struct Lost { x: u64 }
"""


def edge(turns):
    """Sixteen derives that refuse in the first round. Eight do the most work, all the same. Then one that is used."""
    spin = "".join(f"""fn derive_{t}(s: std.meta.Schema) -> std.meta.DerivePlan {{
    let n: u64 = 0
    while n < {k} {{ n = n + 1 }}
    std.meta.DerivePlan.Refuse {{ field: "", reason: "done" }}
}}
@deriver(derive_{t})
trait {t} {{ fn val(x: Self) -> u64; }}
""" for t, k in (("Most", turns), ("Less", turns // 2)))
    types = "".join(f"@derive({'Less' if k % 2 else 'Most'})\nstruct S{k} {{ x: u64 }}\n" for k in range(16))
    used = "@derive(std.EnumTag)\nenum E { A, B }\npub fn main() -> u8 { std.EnumTag.tag(E.B).to_u8() - 1 }\n"
    return spin + types + used


COMMENT = "// moved along\n"
assert len(COMMENT) % 8
FILES = sorted(f for f in Path(STD).rglob("*.blood")
               if f.name not in ("package.blood", "workspace.blood") and "_tests" not in f.name and "_fixture" not in f.name)


class Server:
    def __init__(self, binary, folder):
        self.out, self.err = folder / "server.out", (folder / "server.err").open("w+")
        self.p = sp.Popen([binary, "--std", STD, "--server"], stdin=sp.PIPE, stdout=sp.PIPE, stderr=self.err, text=True)

    def ask(self, source):
        self.out.unlink(missing_ok=True)
        at = self.err.seek(0, 2)
        self.p.stdin.write(f"{self.out}\t{source}\n")
        self.p.stdin.flush()
        code = int(self.p.stdout.readline())
        self.err.seek(at)
        return answer(code, self.err.read(), self.out)


def answer(code, err, out):
    return code, err.strip(), hashlib.sha256(out.read_bytes()).hexdigest()[:16] if not code else ""


def alone(binary, source, out):
    out.unlink(missing_ok=True)
    r = sp.run([binary, "--std", STD, out, source], capture_output=True, text=True, timeout=60)
    return answer(r.returncode, r.stderr, out)


def with_files(binary, source, out):
    """Without --std: what the program needs of the library is compiled with it."""
    r = sp.run([binary, out, source, *FILES], capture_output=True, text=True, timeout=60)
    return answer(r.returncode, r.stderr, out)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", type=Path, default=ROOT / "build" / "blood-gpu")
    binary = ap.parse_args().gpu.resolve()
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        tmp = Path(tmp)

        def write(name, text):
            (tmp / name).write_text(text)
            return tmp / name

        bdev = deriver_types.declarations("apps/bdev")
        commands = [n for n, (x, _) in bdev.items() if "cli.Command" in deriver_types.derives(x)]
        assert len(commands) == 12, commands
        real = write("real.blood", deriver_types.closure("apps/bdev", commands) + ENDLESS + MAIN)
        server, bad = Server(binary, tmp), []

        def report(name, good, text=""):
            print("PASS" if good else "FAIL", name, text, flush=True)
            bad.extend([] if good else [name])

        got = server.ask(real)
        report("12_commands_and_an_endless_one", got[0] == 0, got[1])

        def search(ask, head=""):
            """The most turns that build, or why there is no edge."""
            low, high = 1, 2_000_000  # builds, is refused
            first, last = (ask(write("end.blood", head + edge(k))) for k in (low, high))
            if first[0] or not last[0] or TOGETHER not in last[1]:
                return str((first, last))
            while high - low > 1:
                mid = (low + high) // 2
                low, high = (low, mid) if ask(write("mid.blood", head + edge(mid)))[0] else (mid, high)
            return low

        out = tmp / "search.out"
        edges = {"server": search(server.ask), "alone": search(lambda f: alone(binary, f, out)),
                 "no_library_kept": search(lambda f: with_files(binary, f, out)),
                 "comment_on_top": search(server.ask, COMMENT)}
        low = edges["server"]
        found = isinstance(low, int)
        # Known difference, in older builds without these derivers too: std's files given as sources are not
        # read, std/asserts.blood alone is enough. Once it is fixed, all four have to agree.
        unread = "((1, 'unbalanced delimiter at byte 34030', ''), (1, 'unbalanced delimiter at byte 34042', ''))"
        known = edges.pop("no_library_kept")
        report("same_edge_in_the_other_three_cases", found and len(set(edges.values())) == 1, str(edges))
        report("no_library_kept_is_unread", known == unread, str(known))
        if found:
            high = low + 1
            sides = write("low.blood", edge(low)), write("high.blood", edge(high))
            others = [real, write("endless.blood", ENDLESS + MAIN), write("none.blood", MAIN),
                      write("broken.blood", "fn f( {"), write("one.blood", edge(1))]
            served, single = [set(), set()], [set(), set()]
            for k in range(20):
                for side in (0, 1):
                    served[side].add(server.ask(sides[side]))
                    server.ask(others[(2 * k + side) % len(others)])
                    single[side].add(alone(binary, sides[side], tmp / "single.out"))
            for side, name in enumerate(("last_that_builds", "first_refused")):
                same = len(served[side]) == len(single[side]) == 1 and served[side] == single[side]
                code, err, _ = next(iter(served[side]))
                right = code == 0 if side == 0 else code != 0 and TOGETHER in err
                report(f"{name}_20_times_alone_and_served", same and right, f"{(low, high)[side]} turns {err}" if same else str((served[side], single[side])))
        server.p.stdin.close()
        server.p.wait(20)
    raise SystemExit(bool(bad))


if __name__ == "__main__":
    main()
