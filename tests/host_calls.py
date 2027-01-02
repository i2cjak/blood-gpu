"""bench/gpu.sh check python3 tests/host_calls.py --gpu build/blood-gpu

getloadavg, execv, posix_fadvise, getaddrinfo, std.sys.pool_carrier_limit and the heap counters of std.perf. Each program runs as built by Blood
and by us and has to end alike, and a program that calls none of them holds none of their code.
tools/gen_process.py --check --test compares the same functions with glibc, without a GPU.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import os
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V
sys.path.insert(0, str(V.ROOT / 'tools'))
import packages as P

ADVISE = '''extern service C {
    fn open(path: std.ffi.CStr, flags: i32, ...mode: u32) -> i32 = "open"
    fn pipe(mut fds: Pair) -> i32 = "pipe"
    fn advise(fd: i32, offset: i64, len: i64, advice: i32) -> i32 = "posix_fadvise"
}
@repr(C) struct Pair { a: i32, b: i32 }
pub fn main() -> u8 {
    provide { C } {
        let fd = C.open(c"/etc/passwd", 0, 0)
        for advice: i32 in 0..6 { if C.advise(fd, 0, 100, advice) != 0 { return 1 } }
        if C.advise(-1, 0, 0, 0) != 9 || C.advise(1000, 0, 0, 0) != 9 { return 2 }
        if C.advise(fd, 0, 0, 77) != 22 || C.advise(fd, 0, -1, 0) != 22 { return 3 }
        let p = Pair { a: 0, b: 0 }
        if C.pipe(mut p) != 0 || C.advise(p.a, 0, 0, 0) != 29 { return 4 }
        42
    }
}
'''
ADVISE_STD = '''fn hint(path: str, offset: u64) -> i32 needs { std.sys.Fs } {
    try {
        let file = std.sys.Fs.open(path, std.sys.OpenHow.Read)?
        defer std.sys.close_quiet(move file)
        std.sys.advise_file(file.borrow(), offset, 0, .Sequential)?
        0
    } catch { std.sys.IoError { .. } => 1 }
}
pub fn main() -> u8 {
    provide { std.sys.SystemFs } {
        if hint("/etc/passwd", 0) != 0 { return 1 }
        if hint("/etc/passwd", 0xffff_ffff_ffff_ffff) != 1 { return 2 }
        42
    }
}
'''
EXEC = '''extern service C {
    fn fork() -> i32 = "fork"
    fn waitpid(pid: i32, mut status: Status, options: i32) -> i32 = "waitpid"
    fn execv(path: std.ffi.CStr, @ptr argv: [u64]) -> i32 = "execv"
    fn leave(code: i32) = "_exit"
}
@repr(C) struct Status { word: i32 }
fn run(path: std.ffi.CStr, args: [u64]) -> i32 needs { C } {
    let s = Status { word: 0 }
    let pid = C.fork()
    if pid == 0 { C.leave(if C.execv(path, args) == -1 { 99 } else { 98 }) }
    if C.waitpid(pid, mut s, 0) != pid { return -1 }
    s.word >> 8
}
pub fn main() -> u8 {
    provide { C } {
        let sh = c"sh"; let dash = c"-c"; let text = c"exit $$HOST_CALLS"
        let args: [u64; 4] = [sh.as_ptr(), dash.as_ptr(), text.as_ptr(), 0]
        if run(c"/bin/sh", args) != 37 { return 1 }
        if run(c"sh", args) != 99 || run(c"/no/such", args) != 99 || run(c"/tmp", args) != 99 { return 2 }
        42
    }
}
'''
# Without leave to sample there is no trace, but the program still runs. So it writes down what it got.
EXEC_STD = '''pub fn main() -> u8 {
    provide { std.sys.SystemProcess } {
        let _ = std.perf.PerfSampler.sample_exec("/bin/sh", ["-c", "echo $$0,$$1,$$#,$$HOST_CALLS >seen", "a b", ""], 99, 8)
        42
    }
}
'''
LOAD = '''extern service C { fn load(mut out: Load, n: i32) -> i32 = "getloadavg" }
@repr(C) struct Load { a: f64, b: f64, c: f64 }
fn fine(x: f64) -> bool { x >= 0.0 && x < 100000.0 && x * 65536.0 == (x * 65536.0).floor() }
pub fn main() -> u8 {
    provide { C } {
        let l = Load { a: -1.0, b: -1.0, c: -1.0 }
        if C.load(mut l, 0) != 0 || l.a != -1.0 { return 1 }
        if C.load(mut l, 1) != 1 || !fine(l.a) || l.b != -1.0 { return 2 }
        if C.load(mut l, 9) != 3 || !fine(l.a) || !fine(l.b) || !fine(l.c) { return 3 }
        42
    }
}
'''
LOAD_STD = '''pub fn main() -> u8 needs { std.os.Libc } {
    match std.perf.host_loadavg_1m() { .Some(x) => if x >= 0.0 { 42 } else { 1 }, .None => 2 }
}
'''
# Blood answers with the size of its pool. Ours is 1, as Tasks.carrier_limit() of PoolTasks.
LIMIT = '''pub fn main() -> u8 needs { std.os.Libc } {
    let n = std.sys.pool_carrier_limit()
    if n == 1 { 41 } else if n > 1 { 42 } else { 1 }
}
'''
# It prints what each name resolves to. Under INSIDE nobody listens at the name server, so an unknown name fails.
RESOLVE = '''fn show(name: str) needs { std.sys.Dns, std.sys.Stdio } {
    try {
        for a in std.sys.Dns.resolve(name)? { std.sys.Stdio.eprintln("${name} -> ${a}") }
    } catch {
        e => std.sys.Stdio.eprintln("${name}: ${e}"),
    }
}
pub fn main() -> u8 {
    provide { std.sys.Dns.Live, std.sys.SystemStdio } {
        for name in ["127.0.0.1", "127.1", "::1", "2001:DB8::0:5", "::ffff:1.2.3.4", "fe80::1%1", "fe80::1%none", "localhost",
            "LOCALHOST", "two", "Two.Example", "six", "unknown.example", "1.2.3.256", "", "a b"] { show(name) }
    }
    42
}
'''
RESOLVE_C = '''extern service C {
    fn find(node: std.ffi.CStr, service: std.ffi.CStr, hints: Info, mut list: Option<std.ffi.Ptr<Info>>) -> i32 = "getaddrinfo"
    fn release(list: std.ffi.Ptr<Info>) = "freeaddrinfo"
}
@derive(Copy) @repr(C) struct Info { flags: i32, family: i32, kind: i32, protocol: i32, size: u32, pad: u32, at: u64, name: u64, next: u64 }
fn ask(node: std.ffi.CStr, service: std.ffi.CStr, flags: i32, family: i32, kind: i32) -> i32 needs { C } {
    let list: Option<std.ffi.Ptr<Info>> = Option.None
    let code = C.find(node, service, Info { flags, family, kind, protocol: 0, size: 0, pad: 0, at: 0, name: 0, next: 0 }, mut list)
    if code == 0 {
        let Option.Some(head) = list else { return 99 }
        C.release(head)
    }
    code
}
pub fn main() -> u8 {
    provide { C } {
        if ask(c"127.0.0.1", c"80", 0, 0, 1) != 0 || ask(c"two", c"80", 0, 2, 0) != 0 { return 1 }
        if ask(c"two", c"80", 4, 0, 1) != -2 { return 2 }
        if ask(c"127.0.0.1", c"x", 1024, 0, 1) != -2 { return 3 }
        if ask(c"127.0.0.1", c"80", 0, 99, 1) != -6 || ask(c"127.0.0.1", c"80", 0, 0, 77) != -7 { return 4 }
        if ask(c"127.0.0.1", c"80", 1 << 20, 0, 1) != -1 { return 5 }
        42
    }
}
'''
# A handler takes memory of its own, which counts too, and the counters of the interrupted code go on.
COUNTERS = '''extern service C {
    @c_symbol("count_signal")
    fn handler() -> std.ffi.CFn<fn(i32)>
    fn signal(n: i32, to: u64) -> u64 = "signal"
    fn raise(n: i32) -> i32 = "raise"
}
@c_fn("count_signal") pub fn on_signal(_n: i32) {
    let v: Vec<u64> = Vec.new()
    for i in 0u64..1000u64 { v.push(i) }
}
pub fn main() -> u8 {
    provide { C } {
        if C.signal(10, std.ffi.CFn.raw(C.handler())) != 0 { return 1 }
        for _ in 0..3 {
            let a = std.perf.heap_allocs()
            let b = std.perf.heap_bytes()
            if C.raise(10) != 0 { return 2 }
            let more = std.perf.heap_bytes() - b
            if std.perf.heap_allocs() <= a || more < 8000 || more > 1000000 { return 3 }
        }
        42
    }
}
'''
HOST = 'pub fn main() -> u8 { provide { std.sys.Host } { 42 } }\n'
HOST_CLOCK = 'pub fn main() -> u8 { provide { std.sys.Host } { if std.sys.Clock.now() > 0 { 42 } else { 1 } } }\n'
HOSTS = '127.0.0.1 localhost\n::1 localhost\n10.0.0.2 two two.example # a comment\n10.0.0.2 two\n2001:db8::7 two\n2001:db8::6 six\n'
# The answers of getaddrinfo come from files of our own, and no packet can leave.
INSIDE = ['bwrap', '--ro-bind', '/', '/', '--dev', '/dev', '--proc', '/proc', '--die-with-parent', '--unshare-net']
RESOLVING = {'resolve', 'getaddrinfo'}
PROGRAMS = {'resolve': RESOLVE, 'getaddrinfo': RESOLVE_C, 'provide Host': HOST, 'provide Host and use the clock': HOST_CLOCK, 'posix_fadvise': ADVISE, 'advise_file': ADVISE_STD, 'execv': EXEC, 'sample_exec': EXEC_STD,
            'getloadavg': LOAD, 'host_loadavg_1m': LOAD_STD, 'pool_carrier_limit': LIMIT, 'heap counters': COUNTERS}

# Known gap, in docs/parity.md: to provide Host brings getaddrinfo along, though nothing calls it.
CARRIES = {'provide Host', 'provide Host and use the clock'}


def routines():
    """The machine code of each routine, by its name in C."""
    import re
    text = (V.ROOT / 'src/x86_process.cuh').read_text()
    data = bytes(map(int, re.findall(r'\d+', text.split('ProcessBlobs[')[1].split('{', 1)[1])))
    return {n: data[int(a):int(a) + int(b)] for a, b, n in re.findall(r'\{(\d+),(\d+),\d+\}, // (\w+)', text)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--gpu', type=Path, default=V.DEFAULT_GPU)
    parser.add_argument('--oracle', action='store_true', help='only Blood, without a GPU')
    args = parser.parse_args()
    wrong = []
    env = dict(os.environ, HOST_CALLS='37')
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        root = Path(tmp)
        files = list(INSIDE)
        for name, text in (('hosts', HOSTS), ('nsswitch.conf', 'hosts: files dns\n'), ('resolv.conf', 'nameserver 127.0.0.1\n')):
            (root / name).write_text(text)
            files += ['--ro-bind', str(root / name), str(Path('/etc', name).resolve())]

        def ends(program):
            """How the program ends, what it printed and what its child wrote."""
            seen = program.parent / 'seen'
            seen.unlink(missing_ok=True)
            done = subprocess.run([*(files if program.parent.name in RESOLVING else []), str(program)], cwd=program.parent, env=env, capture_output=True, text=True, timeout=20)
            return done.returncode, done.stderr + (seen.read_text() if seen.exists() else '')

        def blood(name):
            sources = V.package(root / name, {'main.blood': PROGRAMS[name].encode()})
            built = V.run(V.oracle(), root / name, False)
            if built.returncode:
                sys.exit(f'Blood refuses {name}: {built.stderr.decode()}')
            return sources, ends(root / name / 'cpu_dev')

        with ThreadPoolExecutor(4) as pool:
            want = dict(zip(PROGRAMS, pool.map(blood, PROGRAMS)))
        if args.oracle:
            for n, (_, (code, text)) in want.items():
                print(n, code, text.strip())
            return any(c[0] != 42 for _, c in want.values())
        server = P.start_server(args.gpu.resolve(), P.REF_BLOOD / 'std')
        mine = {}
        for name, (sources, blood_ends) in want.items():
            out = root / name / 'ours'
            rc, notes = P.run_req(server, str(out), sources)
            got = ends(out) if rc == 0 else notes[:2]
            mine[name] = out.read_bytes() if rc == 0 else b''
            if got != ((41, '') if name == 'pool_carrier_limit' else blood_ends) or blood_ends[0] != 42:
                wrong.append(f'{name}: Blood {blood_ends}, ours {got}')
        server.stdin.close()
        code = routines()
        for name, other in (('execv', 'sample_exec'), ('getloadavg', 'host_loadavg_1m'), ('getaddrinfo', 'resolve')):
            holds = {n for n, b in mine.items() if code[name] in b}
            if name == 'getaddrinfo':
                if CARRIES <= holds:
                    holds -= CARRIES
                    print(f'known gap: {name} lies in the images of {sorted(CARRIES)}, which never call it')
                else:
                    wrong.append(f'gap closed in {sorted(CARRIES - holds)}: take it out of CARRIES and docs/parity.md')
            if not {name} <= holds <= {name, other}:
                wrong.append(f'{name} lies in the images of {sorted(holds)}')
        # The code that counts: inc qword [HeapCounts], in the image that asks and in no other.
        holds = {n for n, b in mine.items() if bytes.fromhex('48ff0425d8f7ff0f') in b}
        if holds != {'heap counters'}:
            wrong.append(f'the heap is counted in the images of {sorted(holds)}')
    print(*wrong, sep='\n')
    print(f'{len(PROGRAMS)} programs, {len(wrong)} wrong')
    return bool(wrong)


if __name__ == '__main__':
    sys.exit(main())
