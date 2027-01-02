"""bench/gpu.sh check python3 tests/c_temps.py [--gpu BIN]   (--oracle: only Blood, no GPU)

What a system call gets as a copy is given back when it returns, and a name inside a large buffer is copied
alone. Each program runs in a folder of its own. Exit code, output and the files left must be those of Blood's
dev and release builds, and the peak memory must stay below the limit beside the program.
"""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

HEAD = 'fn say(s: str) needs { std.sys.Stdio } { let _ = try std.sys.Stdio.write_out("$s\\n") }\n'
NAMES_C = ["signal", "read", "write", "eventfd", "dup2", "syscall", "ct_ring"]
PACKAGE = 'Package { name: "demo", ffi: Ffi { symbols: [' + ", ".join(f'"{n}"' for n in NAMES_C) + '] } }\n'
LAYERS = "provide { std.sys.SystemFs, std.sys.SystemStdio, std.os.Libc }"
# The buffer is `gone\0keep\0sub\0\0last\0`, or the same behind 200,000 bytes.
NAMES = """
fn code(d: std.os.DirFd, b: std.bytes.Bytes, off: u64, len: u64) -> i32 needs { std.os.Libc } {
    try { d.unlink_at_in(b, off, len, 0i32)?; 0i32 } catch { std.os.Errno { code } => code }
}
fn names(d: std.os.DirFd, pad: u64) needs { std.os.Libc, std.sys.Stdio } {
    let b: std.bytes.Bytes = std.bytes.Bytes.new()
    for _ in 0..pad { b.push_byte(120u8) }
    for w in ["gone", "keep", "sub", "", "last"] { b.push_str(w); b.push_byte(0u8) }
    say("first ${code(d, b, pad, 4)} again ${code(d, b, pad, 4)}")
    say("nul inside ${code(d, b, pad, 9)} no nul after ${code(d, b, pad, 3)}")
    say("directory ${code(d, b, pad + 10, 3)} empty ${code(d, b, pad + 14, 0)}")
    say("end ${code(d, b, pad + 15, 4)} past ${code(d, b, pad + 15, 5)} far ${code(d, b, pad + 99, 1)}")
    let sub = try { let s = d.open_dir_at_in(b, pad + 10, 3)?; std.os.DirFd.close_quiet(move s); "opened" } catch { std.os.Errno { code } => "failed $code" }
    say(sub)
    let codes: Vec<i32> = []
    for _ in 0..600 { codes.push(code(d, b, pad, 4)) }
    say("${codes.len()} last ${codes[599]}")
}
fn work() -> u8 needs { std.sys.Fs, std.sys.Stdio, std.os.Libc } {
    let d = try { std.os.DirFd.open_dir(".")? } catch { std.os.Errno { .. } => return 1 }
    names(d, PAD)
    std.os.DirFd.close_quiet(move d)
    42
}
"""
# The texts read before must survive every later read and its release.
READS = """
fn work() -> u8 needs { std.sys.Fs, std.sys.Stdio, std.os.Libc } {
    let buf: std.bytes.Bytes = std.bytes.Bytes.with_capacity(4096)
    let kept: Vec<str> = []
    let sum: u64 = 0
    for i in 0..ROUNDS {
        buf.clear()
        try { std.sys.Fs.read_into("text", mut buf)? } catch { std.sys.IoError { .. } => return 1 }
        sum = sum + buf.len() + buf.byte(i % buf.len()).to_u64()
        if i % 50 == 0 { kept.push("$i ${std.text.from_utf8_lossy(buf.view_of()).len()} $sum") }
    }
    for k in kept { say(k) }
    say("$sum")
    42
}
"""
LISTS = """
fn work() -> u8 needs { std.sys.Fs, std.sys.Stdio, std.os.Libc } {
    let n: u64 = 0
    let first: str = ""
    for i in 0..ROUNDS {
        let all = try { std.sys.Fs.list("many")? } catch { std.sys.IoError { .. } => return 1 }
        n = n + all.len()
        if i == 0 { first = "${all.len()}" }
        match (try std.sys.Fs.read("gone/$i")) { .Ok(_) => return 2, .Err(e) => { if i % 100 == 0 { say("${e.path} ${e.kind}") } } }
    }
    say("$first $n")
    42
}
"""
# What a handler makes travels through the kernel: a pipe at 51 for its text and a counter at 52, which the program
# waits for. So the handler needs no address of the program.
SIGNAL = """
@repr(C) @derive(Copy)
struct Every { again: i64, again_us: i64, first: i64, first_us: i64 }
extern service C {
    fn handle(sig: i32, to: u64) -> u64 = "signal";
    fn timer(nr: i64, ...which: i64, every: Every, old: u64) -> i64 = "syscall";
    fn pipe(nr: i64, ...mut fds: u64) -> i64 = "syscall";
    fn event(start: u32, flags: i32) -> i32 = "eventfd";
    fn dup2(from: i32, to: i32) -> i32 = "dup2";
    fn read(fd: i32, mut to: [u8]) -> i64 = "read";
    fn write(fd: i32, from: [u8]) -> i64 = "write";
    @c_symbol("ct_ring")
    fn ring() -> std.ffi.CFn<fn(i32)>;
}
@c_fn("ct_ring")
pub fn ct_ring(sig: i32) {
    provide { C } {
        let all: std.bytes.Bytes = std.bytes.Bytes.new()
        for i in 0..40 { all.push_str("word $i of signal $sig; ") }
        if sig == 14 { let _ = C.write(51, all.view_of()) }
        let _ = C.write(52, [1u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8])
    }
}
fn noise(n: u64) -> u64 {
    let sum: u64 = 0
    for i in 0..n { let t = "noise $i and $n"; sum = sum + t.len() }
    sum
}
fn start() -> i32 needs { C } {
    let fds: u64 = 0
    if C.pipe(22, mut fds) != 0 { return -1 }
    if C.dup2((fds >> 32).to_i32(), 51) != 51 || C.dup2(C.event(0, 0), 52) != 52 { return -1 }
    (fds & 0xffffffff).to_i32()
}
"""
# The handler runs while the program waits in read(), which then has something to read. Three signals, and the texts
# that the program made between the calls have to stay.
HANDLER = SIGNAL + """
fn work() -> u8 needs { std.sys.Fs, std.sys.Stdio, std.os.Libc, C } {
    let from: i32 = start()
    let _ = C.handle(14, std.ffi.CFn.raw(C.ring()))
    let kept: Vec<str> = []
    for round in 0..3 {
        let _ = C.timer(38, 0, Every { again: 0, again_us: 0, first: 0, first_us: 60000 }, 0)
        let buf: [u8; 5000] = [7u8; 5000]
        let got: i64 = C.read(from, mut buf)
        kept.push("$round: $got ${noise(2000)}")
        kept.push(std.text.from_utf8_lossy(buf[0..got.to_u64()]))
        kept.push("${noise(2000)} ${buf[4999]}")
    }
    for k in kept { say(k) }
    42
}
"""
# A handler each millisecond, in the middle of passes that release what they made. Each pass checks its own text, and
# every 1,000th stays. SIGVTALRM, 26: it leaves no text in the pipe.
INSIDE = SIGNAL + """
fn work() -> u8 needs { std.sys.Fs, std.sys.Stdio, std.os.Libc, C } {
    if start() < 0 { return 1 }
    let _ = C.handle(26, std.ffi.CFn.raw(C.ring()))
    let _ = C.timer(38, 1, Every { again: 0, again_us: 1000, first: 0, first_us: 1000 }, 0)
    let kept: Vec<str> = []
    let wrong: u64 = 0
    let round: u64 = 0
    let seen: u64 = 0
    loop {
        if round >= 20000 && seen >= 50 { break }
        let sum: u64 = 0
        for i in 0..20 {
            let text: str = "pass $round part $i"
            let again: str = "pass $round part $i"
            if text != again { wrong = wrong + 1 }
            sum = sum + text.len()
        }
        if round < 20000 && round % 1000 == 0 { kept.push("$round has $sum") }
        if round >= 20000 && round % 1000 == 0 {
            let n: [u8; 8] = [0u8; 8]
            let _ = C.write(52, [1u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8])
            let _ = C.read(52, mut n)
            seen = seen + n[0].to_u64() + n[1].to_u64() * 256 - 1
        }
        round = round + 1
    }
    let _ = C.timer(38, 1, Every { again: 0, again_us: 0, first: 0, first_us: 0 }, 0)
    for k in kept { say(k) }
    say("wrong $wrong")
    42
}
"""
# The kernel keeps the address of this list and reads it at the end of the thread. write() shows what is there later.
KEPT = """
@repr(C) @derive(Copy)
struct Robust { next: u64, offset: i64, pending: u64 }
extern service C {
    fn robust(nr: i64, ...mut head: Robust, len: u64) -> i64 = "syscall";
    fn robust_of(nr: i64, ...pid: i64, mut head: u64, mut len: u64) -> i64 = "syscall";
    fn pipe(nr: i64, ...mut fds: u64) -> i64 = "syscall";
    fn put(nr: i64, ...fd: i64, at: u64, len: u64) -> i64 = "syscall";
    fn read(fd: i32, mut to: [u8]) -> i64 = "read";
}
fn noise(n: u64) -> u64 {
    let sum: u64 = 0
    for i in 0..n { let t = "noise $i and $n"; sum = sum + t.len() }
    sum
}
fn work() -> u8 needs { std.sys.Fs, std.sys.Stdio, std.os.Libc, C } {
    let head: Robust = Robust { next: 0, offset: -32, pending: 0 }
    say("${C.robust(273, mut head, 24)}")
    say("${noise(3000)}")
    let at: u64 = 0
    let len: u64 = 0
    say("${C.robust_of(274, 0, mut at, mut len)} $len")
    let fds: u64 = 0
    if C.pipe(22, mut fds) != 0 { return 1 }
    say("${C.put(1, (fds >> 32).to_i64(), at, len)}")
    let b: [u8; 24] = [7u8; 24]
    say("${C.read((fds & 0xffffffff).to_i32(), mut b)}")
    for x in b { say("$x") }
    42
}
"""
# Which calls give the copy back. Each fails at once: the first argument is -1. set_tid_address (218) returns an id.
NUMBERS = """
extern service C {
    fn call(nr: i64, ...a: i64, @ptr b: [u8], c: i64, d: i64) -> i64 = "syscall";
    fn control(nr: i64, ...fd: i64, request: i64, @ptr b: [u8]) -> i64 = "syscall";
}
fn work() -> u8 needs { std.sys.Fs, std.sys.Stdio, std.os.Libc, C } {
    let b: [u8; 60000] = [9u8; 60000]
    let calls: Vec<(i64, i64, i64)> = [CALLS]
    for (nr, c, d) in calls {
        let low: i64 = 0
        for _ in 0..60 {
            let got: i64 = C.call(nr, -1, b, c, d)
            if got < low { low = got }
        }
        say("$nr $low")
    }
    let low: i64 = 0
    for _ in 0..60 {
        let got: i64 = C.control(16, -1, REQUEST, b)
        if got < low { low = got }
    }
    say("$low")
    42
}
"""
ZERO_COPY = 0x4000000
KEEP = [(n, 0, 0) for n in (56, 157, 158, 209, 218, 273, 278, 334, 427, 435, 600)] + [(44, 0, ZERO_COPY), (46, ZERO_COPY, 0), (307, 0, ZERO_COPY)]
GIVE = [(n, 0, 0) for n in (0, 1, 44, 46, 307, 20, 217, 332)] + [(44, ZERO_COPY, 0), (46, 0, ZERO_COPY), (307, ZERO_COPY, 0)]
number = lambda calls, request: NUMBERS.replace("CALLS", ", ".join(map(str, calls))).replace("REQUEST", str(request))
CASES = {
    "names": (NAMES.replace("PAD", "0"), 40),
    "names_far": (NAMES.replace("PAD", "200000"), 60),
    "reads": (READS.replace("ROUNDS", "1500"), 20),
    # 75 MB are std's own read buffers (32,768 bytes, a word each, 300 times): this loop stores into first, so it
    # releases nothing. With the copies for the kernel it was 101 MB.
    "lists": (LISTS.replace("ROUNDS", "300"), 90),
    "handler": (HANDLER, 40),
    "handler_inside": (INSIDE, 60),
    "kept": (KEPT, 40),
    # 15 kinds of calls, 60 times 60,000 bytes each: 51 MB that have to stay
    "numbers_keep": (number(KEEP, 0x550A), 80, 51),
    "numbers_give": (number(GIVE, 0x5413), 20),
}


def source(body):
    layers = LAYERS.replace("}", ", C }") if "service C" in body else LAYERS
    return HEAD + body + "pub fn main() -> u8 { " + layers + " { work() } }\n"


def observe(exe, folder):
    """-> (exit code, stdout, stderr, files left), peak memory in MB. GNU time starts it: a child of Python is charged with Python's own."""
    folder.mkdir()
    for name in ("gone", "keep", "last"):
        (folder / name).write_text(name)
    (folder / "sub").mkdir()
    (folder / "text").write_text("some text é\n" * 3000)
    (folder / "many").mkdir()
    for i in range(200):
        (folder / "many" / f"name_{i:03}").write_text("")
    note = folder.with_suffix(".peak")
    r = subprocess.run(["/usr/bin/time", "-q", "-f", "%M", "-o", note, exe], cwd=folder, capture_output=True, timeout=60)
    left = sorted(p.name for p in folder.iterdir())
    return (r.returncode, r.stdout, r.stderr, left), int(note.read_text().split()[-1]) / 1024


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--gpu", type=Path, default=ROOT / "build/blood-gpu")
    p.add_argument("--oracle", action="store_true")
    p.add_argument("--only", nargs="*")
    a = p.parse_args()
    bad = 0
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as t:
        t = Path(t)
        for name, (body, limit, *least) in CASES.items():
            if a.only and name not in a.only:
                continue
            want = []
            for mode in ("dev", "release"):
                box = t / f"{name}_{mode}"
                box.mkdir()
                V.package(box, {"main.blood": source(body).encode()})
                (box / "package.blood").write_text(PACKAGE)
                built = V.run(V.oracle(db="store", mode=mode), box, False)
                if built.returncode:
                    sys.exit(f"{name}: Blood --{mode} refuses it: {built.stderr.decode(errors='replace')[:600]}")
                want.append(observe(box / f"cpu_{mode}", t / f"{name}_{mode}_run"))
            if want[0][0] != want[1][0]:
                sys.exit(f"{name}: Blood's builds differ {want}")
            if a.oracle:
                print(name, want[0][0][0], want[0][0][1].decode(), want[0][0][3], f"{want[1][1]:.0f} MB")
                continue
            exe = t / f"{name}_ours"
            r = subprocess.run([a.gpu.resolve(), "--std", ROOT / "ref/blood/std", exe, t / f"{name}_dev/main.blood"], capture_output=True, text=True, timeout=120)
            if r.returncode:
                bad += 1
                print(f"{name}: not compiled: {r.stderr[:300]}")
                continue
            got, peak = observe(exe, t / f"{name}_ours_run")
            good = got == want[0][0] and sum(least) <= peak < limit
            bad += not good
            print(f"{name}: {'ok' if good else 'WRONG'}, peak {peak:.0f} MB of {'-'.join(map(str, [*least, limit]))}, Blood {want[1][1]:.0f} MB")
            if got != want[0][0]:
                print("  Blood", want[0][0], "\n  ours ", got)
    sys.exit(bad > 0)


main()
