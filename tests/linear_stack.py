"""Measure generic payload traversal and check recovery in a resident compiler.

Prepare a disposable copy with --prepare build/meter, compile that copy with
the same NVCC and flags as the normal executable, then supply its binary via
--meter alongside --gpu and --baseline. The meter writes peaks only at the
two worker stack checks. Its optional extra reserve affects only those checks.
"""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def prepare(folder):
    def edit(name, changes):
        target = folder / "src" / name
        text = target.read_text()
        for old, new in changes:
            if text.count(old) != 1:
                raise ValueError(f"expected one {old!r} in {name}")
            text = text.replace(old, new)
        target.write_text(text)

    shutil.copytree(ROOT / "src", folder / "src")
    shutil.copy(ROOT / "Makefile", folder)
    edit("own.cuh", [
        ("struct Owner:Job{", "__device__ unsigned peakStack[4];\nstruct Owner:Job{"),
        ("lowStack()||far(level,open)", "lowStack(0)||far(level,open)"),
        ("r->error||lowStack()", "r->error||lowStack(1)"),
        ("D bool lowStack(){", """D bool lowStack(int which=-1){
 if(which>=0)atomicMax(peakStack+which,stackTop-unsigned(stackAt()));"""),
        ("<=StackBytes-StackReserve)return false;", """<=StackBytes-StackReserve-peakStack[3])return false;
 atomicExch(peakStack+2,1u);"""),
    ])
    edit("compiler.cu", [("try{return compile(args);}", r'''try{
 unsigned counters[4]={};
 if(auto s=getenv("EXTRA_OWN_RESERVE"))counters[3]=atoi(s);
 GPU(cudaMemcpyToSymbol(peakStack,counters,sizeof counters));
 int code=compile(args);
 GPU(cudaMemcpyFromSymbol(counters,peakStack,sizeof counters));
 std::cerr<<"peak "<<counters[0]<<" "<<counters[1]<<" "<<counters[2]<<"\n";
 return code;}''')])


def source(parts, opt, fields, stored, *, sibling=True, leaf_depth=38):
    def wrap(ty, n):
        return "Option<" * n + ty + ">" * n

    # Spread the outer references over separate declaration groups.
    lines = [f'struct Leaf<T> {{ x: {wrap("T", stored)} }}']
    for i in range(32):
        lines.append(f"enum E{i} {{ Empty }}")
        lines.extend(f"struct Pad{i}_{k} {{}}" for k in range(31))
    arms = [f"A{i}(" + ", ".join(f"E{j}" for j in range(i, i + 8)) + ")" for i in range(0, 32, 8)]
    lines.append("enum Wide { " + ", ".join(arms) + ", Last(D0) }")
    lines.extend(f"struct Fill{k} {{}}" for k in range(32))
    # The last instance forces learn to descend into the field of Leaf
    # while the nested payloadField calls are still live.
    suffix = ", E0" if sibling else ""
    for i in range(fields):
        inner = f"D{i+1}{suffix}" if i + 1 < fields else wrap("Leaf<u64>", leaf_depth)
        lines.append(f"enum D{i} {{ N({inner}) }}")
    inner = wrap("Wide", opt)
    for i in range(parts):
        lines.append(f"linear enum P{i} {{ N({inner}), Off }}")
        inner = f"P{i}"
    pattern = ".N(" * parts + "_" + ")" * parts
    lines.append(f"fn probe(move x: {inner}) -> Option<{inner}> {{ match move x {{ "
                 f"{pattern} => .None, rest => .Some(move rest) }} }}")
    lines.append("pub fn main() -> u8 { 7 }")
    return "\n".join(lines) + "\n"


def run(binary, folder, programs, meter=False, extra=0):
    request = []
    for i, code in enumerate(programs):
        src = folder / f"{i}.blood"
        src.write_text(code)
        out = folder / str(i)
        out.unlink(missing_ok=True)
        request.append(f"{out}\t{src}\n")
    proc = subprocess.run([binary, "--server"], input="".join(request), text=True,
                          capture_output=True, timeout=45,
                          env=dict(os.environ, EXTRA_OWN_RESERVE=str(extra)))
    if proc.returncode or "out of memory" in proc.stderr or "bad_alloc" in proc.stderr:
        raise RuntimeError(f"{binary} server exit {proc.returncode}: {proc.stderr[-1000:]}")
    diagnostics = iter(proc.stderr.splitlines())
    result = []
    for i, reply in enumerate(proc.stdout.splitlines()):
        out = folder / str(i)
        if reply == "1":
            msg = next(diagnostics, "")
            if not re.fullmatch("arena or nesting limit at byte [0-9]+", msg) or out.exists():
                raise ValueError(f"unexpected refusal {i}: {msg}")
        elif reply == "0":
            p = subprocess.run([out], timeout=5, capture_output=True)
            if p.returncode != 7 or p.stdout or p.stderr:
                raise ValueError(f"wrong output for {i}: {p}")
            msg = "ok"
        else:
            raise ValueError(f"bad reply {reply}")
        if meter:
            line = next(diagnostics, "")
            match = re.fullmatch(r"peak (\d+) (\d+) ([01])", line)
            if not match:
                raise ValueError(f"missing stack report: {line}")
            result.append((msg, *map(int, match.groups())))
        else:
            result.append(msg)
    if len(result) != len(programs) or list(diagnostics):
        raise ValueError(f"incomplete replies: {proc}")
    return result


def check(args, folder):
    # This source reaches the parser's match limit before the normal
    # payload reserve. Force a crossing between adjacent generic depths.
    small = source(25, 39, 70, 38)
    deep = source(25, 39, 70, 39)
    limit = source(30, 39, 70, 39)
    over = source(32, 39, 70, 39) # refused at a depth that may be larger than that of the baseline
    recovery = "pub fn main() -> u8 { 7 }"
    # Both field orders must survive a broad dependency graph, even beyond
    # the former recursive cutoff. A short cycle also has to terminate.
    reverse = re.sub(r"N\((D\d+), E0\)", r"N(E0, \1)", deep)
    cycle = deep.replace("D1, E0", "D0, E0", 1)
    probes = [small, deep, limit, over, recovery, reverse, cycle, source(25, 39, 500, 39)]
    baseline = run(args.baseline, folder, probes)
    if baseline[:3] != ["ok"] * 3 or baseline[3] == "ok" or any(r != "ok" for r in baseline[4:]):
        raise ValueError(f"baseline boundary changed: {baseline}")
    actual = run(args.gpu, folder, probes)
    kind = lambda reply: reply.split(" at byte")[0]
    if actual[:3] + actual[4:] != baseline[:3] + baseline[4:] or kind(actual[3]) != kind(baseline[3]):
        raise ValueError(f"candidate {actual} differs from baseline {baseline}")
    # A linear leaf at the very end must still be found in either order.
    for code in [deep, reverse]:
        src, out = folder / "drop.blood", folder / "drop"
        src.write_text("linear " + code)
        proc = subprocess.run([args.gpu, out, src], capture_output=True, text=True, timeout=15)
        if proc.returncode != 1 or "linear value not consumed" not in proc.stderr or out.exists():
            raise ValueError(f"missed late linear payload: {proc}")
    peaks = run(args.meter, folder, probes, True)
    if [p[0] for p in peaks] != actual or any(p[3] for p in peaks):
        raise ValueError(f"unexpected metered boundary: {peaks}")
    lower, upper = peaks[:2]
    if not 0 < lower[2] < lower[1] < upper[1] or upper[2] != lower[2]:
        raise ValueError(f"missing nested stack samples: {peaks}")
    constants = (ROOT / "src/common.cuh").read_text()
    size, reserve = map(int, re.search(r"StackBytes=(\d+),StackReserve=(\d+)", constants).groups())
    extra = size - reserve - lower[1]
    if extra <= 0:
        raise ValueError(f"no room for extra reserve: {extra}")
    print(f"normal limit, 30 accepted, 32 refused on both builds. Peak {upper[1]} B below entry")
    normal = size - args.entry - max(max(p[1:3]) for p in peaks)
    print(f"normal reserve, smallest sampled free stack {normal} B including {args.entry} B entry frame")
    smallest = size
    for _ in range(20):
        replies = run(args.meter, folder, [small, deep, recovery], True, extra)
        ok, rejected, recovered = replies
        if (ok != lower or rejected[0] != f"arena or nesting limit at byte {deep.index('D69 {')}"
                or rejected[3] != 1 or rejected[1] <= lower[1] or recovered[0] != "ok"):
            raise ValueError(f"unexpected stack boundary: {replies}")
        smallest = min(smallest, size - args.entry - max(rejected[1:3]))
    print(f"extra reserve {extra} B, 20/20 limit errors at generic depth 39 and recovery exits 7. "
          f"Smallest sampled free stack {smallest} B including {args.entry} B entry frame")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prepare", type=Path)
    parser.add_argument("--meter", type=Path)
    parser.add_argument("--gpu", type=Path)
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--entry", type=int, help="entry frame bytes in the instrumented ptxas log")
    args = parser.parse_args()
    if args.prepare:
        prepare(args.prepare)
    elif not all([args.gpu, args.meter, args.baseline, args.entry]):
        parser.error("supply --prepare or all four comparison arguments")
    else:
        with tempfile.TemporaryDirectory(dir=ROOT / "build") as temp:
            check(args, Path(temp))
