#!/usr/bin/env python3
"""wipe_growth.py BINARY: no copy of a secret stays in memory when a buffer that has grown is wiped.

Each program fills a buffer, wipes it and waits on stdin, while this script looks through its memory. A program that wipes
nothing is there to show that the search finds a copy. Blood leaves some of its freed blocks as they are, so it is no
reference here: these programs must leave nothing."""
import os, re, subprocess as sp, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(ROOT), str(ROOT / "tools")]
import packages as P  # noqa: E402

PAGE = os.sysconf("SC_PAGE_SIZE")
FRESH = 1 << 55  # the kernel's "soft-dirty" bit, which pages that nobody touched may have too
EMPTY = [memoryview(x.to_bytes(8, "little") * ((1 << 21) // PAGE)).cast("Q") for x in (0, FRESH)]
FILL = " for i in 0u64..%du64 { v.%s((i %% 23 + 200).to_u8()) }\n"
WAIT = """ let _ = try { std.sys.Stdio.write_out("ready\\n")? } catch { _ => return 9u8 }
 let inp = std.bytes.Bytes.new()
 let _ = try { std.sys.Stdio.read_in(mut inp)? } catch { _ => return 8u8 }
"""
NEW = " let v = std.Vec.new<u8>()\n"
WIPE = " v.zeroize()\n"


def main_of(body, before="", code="42"):
    return f"{before}pub fn main() -> u8 needs {{ std.sys.Stdio }} {{\n{body}{WAIT} {code}\n}}\n"


def fill(n, how="push"):
    return FILL % (n, how)


ZEROS = " for _ in 0u64..%du64 { v.push(0u8) }\n"
SUM = """ let w = std.Vec.new<u64>()
 for i in 0u64..1000u64 { w.push(i * 3) }
 let sum = 0u64
 for i in 0u64..1000u64 { sum = sum + w[i] }
"""
CASES = {  # name: (program, whether a copy has to be found)
    "not wiped": (main_of(NEW + fill(24)), True),
    "vec 24": (main_of(NEW + fill(24) + WIPE), False),
    "vec 43": (main_of(NEW + fill(43) + WIPE), False),
    "vec 5000": (main_of(NEW + fill(5000) + WIPE), False),
    "zeros behind it": (main_of(NEW + fill(16) + ZEROS % 5000 + WIPE), False),
    "popped before it grows": (main_of(NEW + fill(64) + " v.truncate(8)\n" + ZEROS % 200 + WIPE), False),
    "cleared, then wiped": (main_of(NEW + fill(43) + " v.clear()\n" + WIPE), False),
    "reserved late": (main_of(NEW + fill(43) + " v.reserve(4000)\n" + WIPE), False),
    "bytes 5000": (main_of(" let v = std.bytes.Bytes.new()\n" + fill(5000, "push_byte") + WIPE), False),
    "Wipe": (main_of(NEW + fill(43) + " std.crypto.Wipe.wipe_in_place(mut v)\n"), False),
    "other buffers keep their items": (main_of(NEW + fill(43) + SUM + WIPE, code="if sum == 1498500 { 42 } else { 1 }"), False),
}
CASES["counted as well"] = (main_of(" let was = std.perf.heap_allocs()\n" + NEW + fill(5000) + WIPE
                                    + " let all = std.perf.heap_allocs() - was\n", code="if all >= 5 { 42 } else { 1 }"), False)
RUNS = [bytes((i + k) % 23 + 200 for i in range(8)) for k in range(23)]
RUNS += [b"".join(bytes([b]) + bytes(7) for b in run) for run in RUNS]  # items are words in a buffer
SECRET = re.compile(b"|".join(map(re.escape, RUNS)))


def used(pages, lo, hi):
    """The parts of a mapping that hold data. The heap reserves 16 GiB and most of it stays untouched."""
    step, start = 1 << 21, None
    for at in range(lo, hi, step):
        pages.seek(at // PAGE * 8)
        state = memoryview(pages.read(min(step, hi - at) // PAGE * 8)).cast("Q")
        if any(state == x[:len(state)] for x in EMPTY):
            if start is not None:
                yield start, at
                start = None
            continue
        for k, page in enumerate(state):
            page >>= 62  # in memory, or swapped out
            if page and start is None:
                start = at + k * PAGE
            if not page and start is not None:
                yield start, at + k * PAGE
                start = None
    if start is not None:
        yield start, hi


def left_over(exe):
    """Groups of 8 secret items in the writable memory of the waiting program, and its exit code."""
    p = sp.Popen([str(exe)], stdin=sp.PIPE, stdout=sp.PIPE)
    try:
        p.stdout.readline()
        found = 0
        with open(f"/proc/{p.pid}/mem", "rb", 0) as mem, open(f"/proc/{p.pid}/pagemap", "rb", 0) as pages:
            for line in open(f"/proc/{p.pid}/maps"):
                span, prot = line.split()[:2]
                lo, hi = (int(x, 16) for x in span.split("-"))
                if not prot.startswith("rw"):
                    continue
                for at, end in used(pages, lo, hi):
                    for part in range(at, end, 1 << 26):  # with a lap, for a copy at the seam
                        mem.seek(part)
                        found += sum(1 for _ in SECRET.finditer(mem.read(min((1 << 26) + 63, end - part))))
    finally:
        p.stdin.close()
    return found, p.wait(10)


def main():
    server = P.start_server(Path(sys.argv[1]).resolve(), P.REF_BLOOD / "std")
    keep = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else None
    bad = 0
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as t:
        t = Path(t).resolve()
        for name, (text, copy) in CASES.items():
            src = t / "main.blood"
            exe = (keep or t) / name.replace(" ", "_").replace(",", "")
            src.write_text(text)
            code, said = P.run_req(server, str(exe), [src])
            if code != 0:
                print("FAIL", name, said[:2])
                bad += 1
                continue
            found, rc = left_over(exe)
            good = rc == 42 and bool(found) == copy
            bad += not good
            print("ok  " if good else "FAIL", name, f"| {found} groups of secret items left, exit {rc}", flush=True)
    server.stdin.close()
    print("PASS" if not bad else f"{bad} of {len(CASES)} failed")
    sys.exit(bool(bad))


if __name__ == "__main__":
    main()
