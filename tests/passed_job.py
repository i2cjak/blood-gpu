"""Run the private Thread.spawn boundary without pthreads. Use bench/gpu.sh check."""
import argparse
from pathlib import Path
import subprocess
import tempfile

# Keep the producer and forwarder in distinct functions. The test backend
# copies the packet before returning, then main relocates it a second time.
RT = """namespace std.rt;
pub fn rt_job_parts_fn(job: () -> ()) -> (u64,u64,u64) = @intrinsic("rt_job_parts");
pub fn cell_load_at<T>(addr: u64) -> T = @intrinsic("cell_load_at");
pub fn cell_store_at<T>(addr: u64, move v: T) = @intrinsic("cell_store_at");
pub fn alloc(n: u64) -> u64 = @intrinsic("rt_alloc");
pub fn get(a: u64, off: u64) -> u64 = @intrinsic("rt_load_u64");
pub fn copy(a: u64, i: u64, b: u64, j: u64, n: u64) = @intrinsic("rt_memcpy");
priv shareable extern service JobSys { fn run(code: u64, env: u64) = "blood_rt_run_job"; }
pub fn run(code: u64, env: u64) { provide { JobSys } { JobSys.run(code, env) } }
pub fn thread_spawn_raw(job: () -> (), dst: u64) -> u64 {
    let p = rt_job_parts_fn(job)
    assert(p.2 == 16)
    copy(dst, 0, p.1, 0, p.2)
    p.0
}
"""
SYS = """namespace std.sys;
pub shareable service Threads default Threads.Live {
    priv fn spawn_raw(job: () -> (), dst: u64) -> u64;
}
pub layer Threads.Live: Threads {
    fn spawn_raw(job: () -> (), dst: u64) -> u64 {
        std.rt.thread_spawn_raw(job, dst)
    }
}
pub struct Thread { code: u64, slot: u64 }
pub fn Thread.spawn<A,T>(move arg: A, dst: u64, entry: (move A) -> T) -> Thread needs { Threads } {
    let slot_addr = std.rt.alloc(8)
    std.rt.cell_store_at<A>(slot_addr, move arg)
    let code = Threads.spawn_raw({ =>
        let a = std.rt.cell_load_at<A>(slot_addr)
        let out = entry(move a)
        std.rt.cell_store_at<T>(slot_addr, move out)
    }, dst)
    Thread { code, slot: slot_addr }
}
"""
MAIN = """fn twice(move x: u64) -> u64 { x * 2 }
fn ap(f: |u64| -> u64) -> u64 { f(1) }
const K: u64 = 2
fn make(dst: u64) -> std.sys.Thread needs { std.sys.Threads } {
    std.sys.Thread.spawn(21u64, dst, ENTRY)
}
pub fn main() -> u8 needs { std.sys.Threads } {
    let a = std.rt.alloc(16)
    let b = std.rt.alloc(16)
    let t = make(a)
    std.rt.copy(b, 0, a, 0, 16)
    assert(std.rt.get(b, 0) == t.slot)
    let k = 40u64
    let seen = 0u64
    let hook = std.rt.rt_job_parts_fn({ => seen = k + 2 })
    assert(hook.2 == 24)
    defer { std.rt.run(hook.0, hook.1)
            assert(seen == 42) }
    std.rt.run(t.code, b)
    std.rt.get(t.slot, 0).to_u8()
}
"""


def cases():
    for name, entry in [('direct', '{ move v => v * 2 }'), ('named', 'twice'),
                        ('constant', '{ move v => v * K }'),
                        ('nested', '{ move v => ap(|x: u64| -> u64 { x + v }) + 20 }')]:
        yield name, MAIN.replace('ENTRY', entry), True
    for name, local, body in [
        ('scalar', 'let k = 2u64', 'v * k'),
        ('borrow', 'let data = [2u64, 3u64]\n let s = data[..]', 'v * s[0]'),
        ('parent', 'let k = 2u64', 'k = v\n k'),
        ('grandparent', 'let k = 2u64', 'ap(|x: u64| -> u64 { x + k }) + v'),
    ]:
        yield name, MAIN.replace('    std.sys.Thread.spawn', '    ' + local + '\n    std.sys.Thread.spawn').replace(
            'ENTRY', '{ move v => ' + body + ' }'), False
    yield 'named_result', MAIN.replace('ENTRY', 'twice').replace(
        '-> u64 { x * 2 }', '-> u8 { (x * 2).to_u8() }'), False
    yield 'named_mode', MAIN.replace('ENTRY', 'twice').replace('twice(move x:', 'twice(x:'), False
    yield 'width', MAIN.replace('21u64', '21u8').replace('ENTRY', '{ move v => v.to_u64() }'), False
    yield 'raw', 'pub fn main() -> u8 { std.rt.thread_spawn_raw({ => () }, 0).to_u8() }', False
    yield 'unknown', MAIN.replace('ENTRY', 'f').replace('fn make(dst: u64)', 'fn make(dst: u64, f: (move u64) -> u64)').replace('make(a)', 'make(a, twice)'), False


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--gpu', default='build/blood-gpu')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir='build') as tmp:
        root = Path(tmp).resolve()
        lib = root / 'lib'
        lib.mkdir()
        (lib / 'rt.blood').write_text(RT)
        (lib / 'sys.blood').write_text(SYS)
        jobs = list(cases())
        requests = ''
        for name, source, _ in jobs:
            src = root / (name + '.blood')
            src.write_text(source)
            requests += f'{root / name}\t{src}\n'
        p = subprocess.run([args.gpu, '--std', lib, '--server'], input=requests, text=True,
                           capture_output=True, timeout=120)
        print(p.stderr)
        answers = p.stdout.splitlines()
        assert p.returncode == 0 and len(answers) == len(jobs), p.stdout
        failures = []
        for code, (name, _, valid) in zip(answers, jobs):
            exe = root / name
            if code == '0':
                result = subprocess.run([exe], capture_output=True, timeout=5)
                got = (result.returncode, result.stdout, result.stderr)
            else:
                assert code == '1' and not exe.exists()
                got = None
            print(name, got)
            if got != ((42, b'', b'') if valid else None):
                failures.append(name)
        assert not failures, failures


if __name__ == '__main__':
    main()
