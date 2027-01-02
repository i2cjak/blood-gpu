#!/usr/bin/env python3
"""Find device reads and writes outside a buffer.

Builds a compiler whose device buffers each have their own mapping with unmapped pages on both sides,
so that a stray access faults instead of reading a neighbour. Data is put once at the start of its
mapping (finds accesses before a buffer) and once at its end (finds accesses behind it).
As a self-test, a second compiler with less padding around the tokens must fault on `defer`.
  make guard      or: python3 tests/guard.py NVCC FLAGS..
"""
import json, os, select, shutil, subprocess as sp, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor
from itertools import chain, islice
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
os.chdir(ROOT)
sys.path[:0] = [str(ROOT), str(ROOT / "bench"), str(ROOT / "tests/ownership")]
import verify
from bench import run as bench
from gate import features
from random_flow import Program
from totality_long import shapes
from refused_nesting import LIMIT, USES, nested

SIDES = {"start": "before", "end": "behind"}
BUFFER = r'''struct Buffer{
 static constexpr size_t Page=2u<<20;
 void*data=nullptr;size_t cap=0,real=0;CUdeviceptr va=0;CUmemGenericAllocationHandle mem=0;
 static void ok(CUresult r,int line){if(r){fprintf(stderr,"guard: driver error %d at step %d\n",(int)r,line);_exit(3);}}
 template<typename T> static size_t bytes(size_t n){return (std::max<size_t>(n*sizeof(T),16)+15)&~size_t(15);}
 void drop(){if(data){ok(cuMemUnmap(va+Page,real),1);ok(cuMemRelease(mem),2);ok(cuMemAddressFree(va,real+2*Page),3);}}
 // Exactly n elements here too, where the compiler reserves more.
 template<typename T> T*grow(size_t n,size_t keep){
 if(!keep||bytes<T>(n)==cap)return get<T>(n);
 Buffer next;next.get<T>(n);
 if(cudaMemcpy(next.data,data,std::min(n,keep)*sizeof(T),cudaMemcpyDeviceToDevice)||cudaDeviceSynchronize()){
 fprintf(stderr,"fault after stage %s\n",profile.at);_exit(2);}
 drop();*this=next;return (T*)data;}
 template<typename T> T*get(size_t n){
 size_t want=bytes<T>(n);
 if(want!=cap){
 if(cudaDeviceSynchronize()){fprintf(stderr,"fault after stage %s\n",profile.at);_exit(2);}
 drop();
 data=nullptr;cap=0;real=(want+Page-1)/Page*Page;
 CUmemAllocationProp p={};p.type=CU_MEM_ALLOCATION_TYPE_PINNED;p.location.type=CU_MEM_LOCATION_TYPE_DEVICE;
 CUresult e=cuMemCreate(&mem,real,&p,0);
 if(e==CUDA_ERROR_OUT_OF_MEMORY)throw std::bad_alloc();
 ok(e,4);ok(cuMemAddressReserve(&va,real+2*Page,0,0,0),5);ok(cuMemMap(va+Page,real,0,mem,0),6);
 CUmemAccessDesc a={};a.location=p.location;a.flags=CU_MEM_ACCESS_FLAGS_PROT_READWRITE;ok(cuMemSetAccess(va+Page,real,&a,1),7);
 data=(char*)(va+Page)+(getenv("BLOOD_GUARD")[0]=='e'?real-want:0);cap=want;}
 return (T*)data;}
};
'''
MARK = r''' void mark(const char*name){
 if(cudaDeviceSynchronize()){fprintf(stderr,"fault in stage %s\n",name);_exit(2);}
 at=name;
'''


def replace(file, old, new, end=None):
    """Replace old, or everything from old up to end. The text must be there exactly once."""
    text = file.read_text()
    if text.count(old) != 1 or (end and end not in text.split(old)[1]):
        sys.exit(f"guard: {file.name} has changed, update tests/guard.py: {old!r}")
    head, tail = text.split(old)
    file.write_text(head + new + (tail[tail.index(end):] if end else tail))


def build(folder, nvcc, flags, padded):
    shutil.copytree(ROOT / "src", folder / "src")
    common = folder / "src/common.cuh"
    replace(common, "struct Buffer{", BUFFER, end="// The frontend is done with its scratch")
    replace(common, " void mark(const char*name){\n", MARK)
    # The load of a library frees buffers it needs no more.
    replace(folder / "src/kept.cuh", "GPU(cudaFree(b->data));", "b->drop();")
    replace(common, "#pragma once\n", "#pragma once\n#include <algorithm>\n#include <cuda.h>\n#include <unistd.h>\n")
    replace(common, "struct Profile{\n", 'struct Profile{\n const char*at="start";\n')
    if not padded:
        replace(common, "constexpr int Before=4,", "constexpr int Before=2,")
        replace(folder / "src/lower_fail.cuh", "static_assert(Deferred>=-Before);\n", "")

    def compiled(name):
        out = folder / f"{name}.o"
        r = sp.run([nvcc, *flags, "-c", folder / f"src/{name}.cu", "-o", out], capture_output=True, text=True)
        return out, r.returncode and r.stdout + r.stderr

    with ThreadPoolExecutor(3) as pool:
        parts = list(pool.map(compiled, ("front", "compiler", "deriver")))
    for _, error in parts:
        if error:
            sys.exit(f"guard: the build failed, nothing was tested\n{error}")
    exe = folder / "blood-gpu"
    r = sp.run([nvcc, *flags, *(o for o, _ in parts), "-o", exe, "-lcuda"], capture_output=True, text=True)
    if r.returncode:
        sys.exit(f"guard: the link failed, nothing was tested\n{r.stdout}{r.stderr}")
    return exe


def programs():
    """Names and sources of everything the small suites compile, each feature block, and large programs."""
    for name, files, _, _ in [*verify.cases(), *verify.gaps()]:
        yield name, {f.name: f.read_bytes() for f in files}
    forms = ROOT / "tests/forms"
    for f in [*sorted(forms.glob("*.blood")), *sorted(forms.glob("reject/*.blood"))]:
        yield f"forms/{f.stem}", {f.name: f.read_bytes()}
    for d in [*sorted(forms.glob("multi/*/")), *sorted(forms.glob("multi_reject/*/"))]:
        yield f"forms/{d.name}", {f.name: f.read_bytes() for f in sorted(d.glob("*.blood"))}
    rich = bench.generate_rich(32, 32)
    for name, source in features():
        yield f"feature {name}", {"main.blood": b"pub fn main() -> u8 { 3 }\n", "feature.blood": source}
        yield f"feature {name} in rich-1024", {**rich, "feature.blood": source}
    yield "rich-2048", bench.generate_rich(64, 32)
    yield "tree-8192", bench.generate_tree(13, 32)[0]
    for name, source in shapes():
        yield f"totality {name}", {"main.blood": source}
    yield from deep("eq", "ord", "short eq", "short ord")


CRASHED = (5, 15, 68, 109, 113, 141)  # numbers in random_flow.py whose programs once made own read a mask as a type


def long_functions(count=50, lines=480):
    """Long functions with many moves, views and deferred actions: own walks them in groups, and twice where the first
    walk leaves a doubt. Nothing else here has such a function. The numbers are those of random_flow.py --print."""
    text = lambda i: Program(f"20261230-{i}", i % 6 != 0).text  # every sixth has few items
    long = islice((i for i in range(10000) if i % 6 and text(i).count("\n") >= lines), count)
    for i in sorted({*long, *CRASHED}):
        yield f"random_flow {i}", {"main.blood": text(i)}


VIEWS = """struct R { s: str, n: u64 }
fn mk(n: u64) -> R { R { s: "x", n: n } }
fn eat(move r: R) -> u64 { r.n }
fn look(r: R) -> u64 { r.n }
fn calm(mut r: R) -> u64 { r.n }
fn unit(u: ()) { }
pub fn main() -> u8 { if f(1u64) == 77u64 { 1u8 } else { 0u8 } }
fn f(c: u64) -> u64 {
let t = 0u64
"""


def deferred_uses():
    """A deferred action keeps what it uses as a mask of up to 64 items in its own node. calm() leaves its mut parameter
    alone, which only the second walk of own finds out, and that one must not take the mask for anything else."""
    views = "".join(f"let a{i} = mk(c)\nlet b{i}: view R = a{i}\nt = t + look(a{i}) + look(b{i})\n" for i in range(56))
    action = "defer { look(w); }"
    for name, place, end in (("statement", action, ""), ("in an argument", f"unit({{ {action} }})", ""),
                             ("refused", action, "let q = mk(c)\nt = t + eat(move q) + look(q)\n")):
        yield f"defer after 56 views, {name}", {"main.blood": f"{VIEWS}{views}let w = mk(c)\nlet x: view R = w\n{place}\n"
            f"let z = mk(c)\nlet y: view R = z\nt = t + calm(mut z) + look(y) + look(x)\n{end}t }}\n"}


def deep(*operations):
    """Derived operations of nested types, up to and past the first size that is refused. After a refusal the
    worker still runs to its end, and it may not look at anything outside its buffers either."""
    for name in operations:
        for levels in range(2, 41, 2 if name in ("eq", "ord", "show") else 1):
            yield f"nested {name} {levels}", {"main.blood": nested(levels, *USES[name])}


LIBRARY = verify.library()


def library_programs():
    """Programs that need the real std, which the server compiles and keeps before the first of them."""
    for f in sorted((ROOT / "tests/with_std").glob("*.blood")):
        yield f"with_std/{f.stem}", {f.name: f.read_bytes()}
    yield from deep(*USES)


def check(exe, side, only, library=""):
    """Compile the programs. Prints a list of [name, what went wrong] as JSON."""
    bad, count, server = [], 0, None
    with tempfile.TemporaryDirectory(dir=exe.parent) as tmp:
        log = Path(tmp, "log")
        # The self-test counts faults of the padding, so it leaves out the long functions.
        listed = library_programs() if library else programs() if only else chain(programs(), deferred_uses(), long_functions())
        for i, (name, sources) in enumerate(listed):
            data = {k: v if isinstance(v, bytes) else v.encode() for k, v in sources.items()}
            if only and not any(only.encode() in v for v in data.values()):
                continue
            count += 1
            folder = Path(tmp, str(i))
            files = []
            for k, v in data.items():
                if k.endswith(".blood") and k != "package.blood":
                    (folder / k).parent.mkdir(parents=True, exist_ok=True)
                    (folder / k).write_bytes(v)
                    files.append(folder / k)
            if server is None:
                server = sp.Popen([exe, *(["--std", library] if library else []), "--server"], text=True, stdin=sp.PIPE, stdout=sp.PIPE,
                                  stderr=open(log, "w"), env={**os.environ, "BLOOD_GUARD": side})
            seen = log.stat().st_size
            server.stdin.write("\t".join(map(str, [folder / "gpu", *files])) + "\n")
            server.stdin.flush()
            answer = server.stdout.readline() if select.select([server.stdout], [], [], 30)[0] else "hang"
            said = log.read_text()[seen:].strip().splitlines()
            if answer in ("", "hang"):
                server.kill()
                server.wait()
                server = None
                bad.append([name, said[-1] if said and not answer else "no answer within 30 s"])
            elif "out of memory" in said:
                bad.append([name, "not tested: out of device memory"])
            elif library and answer.strip() != "0" and not (name.startswith("nested ") and said and LIMIT in said[-1]):
                bad.append([name, f"not compiled: {said[-1] if said else answer.strip()}"])
        if server:
            server.kill()
            server.wait()
    print(json.dumps([count, bad]))


def main():
    if sys.argv[1] == "--run":
        return check(Path(sys.argv[2]), *sys.argv[3:])
    nvcc, *flags = sys.argv[1:]
    start = time.monotonic()
    (ROOT / "build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT / "build", prefix="guard-") as tmp, ThreadPoolExecutor(3) as pool:
        exes = [pool.submit(build, Path(tmp, d), nvcc, flags, d == "padded") for d in ("padded", "unpadded")]
        padded, unpadded = [e.result() for e in exes]
        print(f"guard: built in {time.monotonic() - start:.0f} s", flush=True)

        def run(exe, side, only="", library=""):
            r = sp.run(["bench/gpu.sh", "check", sys.executable, __file__, "--run", exe, side, only, library],
                       capture_output=True, text=True)
            if r.returncode:
                sys.exit(f"guard: the test run failed\n{r.stderr}")
            return json.loads(r.stdout)

        runs = {side: pool.submit(run, padded, side) for side in SIDES}
        kept = {side: pool.submit(run, padded, side, "", LIBRARY) for side in SIDES}
        self_test = pool.submit(run, unpadded, "start", "defer")
        failed = False
        for side, where in SIDES.items():
            count, bad = runs[side].result()
            failed |= bool(bad) or not count
            print(f"guard, accesses {where} a buffer: {count - len(bad)}/{count} programs without a fault")
            for name, why in bad:
                print(f"  {name}: {why}")
        for side, where in SIDES.items():
            count, bad = kept[side].result()
            failed |= bool(bad) or not count
            print(f"guard with std loaded, accesses {where} a buffer: {count - len(bad)}/{count} programs without a fault")
            for name, why in bad:
                print(f"  {name}: {why}")
        count, bad = self_test.result()
        found = sum(why.startswith("fault") for _, why in bad)
        failed |= not found
        print(f"guard, self-test with less padding: {found}/{count} programs with `defer` fault"
              + ("" if found else ", but at least one must"))
    print(f"guard: {'FAIL' if failed else 'PASS'} in {time.monotonic() - start:.0f} s")
    return failed


if __name__ == "__main__":
    sys.exit(main())
