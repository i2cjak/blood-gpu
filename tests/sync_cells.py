"""bench/gpu.sh check python3 tests/sync_cells.py [--gpu BIN] [--full]

Exercise the word slot and deferred write-back separately from the lock runtime.
Blood always uses the real std. --full also requires the full GPU std to run it.
"""
import argparse
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

# Single-threaded storage fixture only. Keep the intrinsic calls and move out /
# write-back pattern of std/sync/mutex.blood without lockdep and scheduler calls.
SLOT = r'''
namespace std.sync;
@interior_mut
priv struct MutexSlot<T> { value: T }
priv fn mutex_slot_addr<T: ?Discard>(slot: MutexSlot<T>) -> u64 = @intrinsic("atomic_addr");
pub fn std.rt.cell_load_at<T: ?Discard>(addr: u64) -> T = @intrinsic("cell_load_at");
pub fn std.rt.cell_store_at<T: ?Discard>(addr: u64, move val: T) = @intrinsic("cell_store_at");
pub linear struct Mutex<T> { priv slot: MutexSlot<T> }
pub fn Mutex.new<T: ?Discard>(move value: T) -> Mutex<T> {
    Mutex<T> { slot: MutexSlot<T> { value } }
}
pub fn Mutex.into_inner<T: ?Discard>(move m: Mutex<T>) -> T {
    let Mutex { slot } = move m
    slot.value
}
@inline
pub fn Mutex.with<T: ?Discard, R: ?Discard>(m: view Mutex<T>, body: (mut T) -> R from { body } fails E) -> R fails E {
    let va = mutex_slot_addr<T>(m.slot)
    let val: T = std.rt.cell_load_at<T>(va)
    defer std.rt.cell_store_at<T>(va, move val)
    body(mut val)?
}
'''

PROGRAM = r'''
@derive(Copy)
struct Pair { x: u64, y: u64 }
fn put(m: view std.sync.Mutex<Pair>, x: u64) {
    m.with(|mut p: Pair| { p = Pair { x, y: 5 } })
}
pub fn main() -> u8 {
    let a = std.sync.Mutex.new<u8>(7u8)
    let b = std.sync.Mutex.new<u16>(8u16)
    let c = std.sync.Mutex.new<u32>(9u32)
    let d = std.sync.Mutex.new<u64>(10u64)
    let e = std.sync.Mutex.new<str>("a")
    let p = std.sync.Mutex.new<Pair>(Pair { x: 0, y: 1 })
    for i in 0u64..42u64 { put(p, i + 1) }
    let other = Pair { x: 17, y: 19 }
    a.with(|mut v: u8| { v = 255u8 })
    b.with(|mut v: u16| { v = 65534u16 })
    c.with(|mut v: u32| { v = 123456u32 })
    d.with(|mut v: u64| { v = 10000000000u64 })
    e.with(|mut v: str| { v = "hello" })
    let aa = a.into_inner()
    let bb = b.into_inner()
    let cc = c.into_inner()
    let dd = d.into_inner()
    let ee = e.into_inner()
    let pp = p.into_inner()
    if aa == 255 && bb == 65534 && cc == 123456 && dd == 10000000000 && ee == "hello" && pp.x == 42 && pp.y == 5 && other.y == 19 { 42 } else { 1 }
}
'''

# These addresses have no proved word-sized slot. Only compile the requests.
REJECT = [
    'fn raw<T: ?Discard>(p: u64) -> T { std.rt.cell_load_at<T>(p) }',
    'fn raw<T: ?Discard>(p: u64, move v: T) { std.rt.cell_store_at<T>(p, move v) }',
]


def check(gpu, lib, root, main):
    exe = root / 'program'
    exe.unlink(missing_ok=True)
    requests = [f'{exe}\t{main}\n']
    for i, negative in enumerate(REJECT):
        src = root / f'raw{i}.blood'
        src.write_text(negative + '\npub fn main() -> u8 { 42 }\n')
        requests.append(f'{root / str(i)}\t{src}\n')
    run = subprocess.run([gpu, '--std', lib, '--server'], input=''.join(requests),
                         capture_output=True, text=True, timeout=120, check=True)
    codes = re.findall(r'^\d+$', run.stdout, re.M)
    assert codes == ['0', '1', '1'], (codes, run.stderr[:500])
    got = V.observe(exe)
    assert got == (42, b'', b''), got
    print(f'{lib.name}: six payloads, 42 updates across calls, two unproved addresses rejected')


def wipe_tail(gpu, root):
    # Inspect the original word allocation, including bytes hidden by truncate.
    lib = root / 'std'
    shutil.copytree(ROOT / 'ref/blood/std', lib)
    with (lib / 'crypto/secret.blood').open('a') as out:
        out.write("""
pub fn check_wiped(mut v: Vec<u8>) {
 let header = crypto_vec_addr(v)
 let data = rt_load_u64(header, 0u64)
 let cap = rt_load_u64(header, 16u64)
 assert cap >= 19u64
 assert rt_load_u64(data, 144u64) == 18u64
 crypto_volatile_zero_vec_u8(mut v)
 assert rt_load_u64(header, 0u64) == data
 assert rt_load_u64(header, 8u64) == 0u64
 assert rt_load_u64(header, 16u64) == cap
 for i in 0u64..cap { assert rt_load_u64(data, i * 8u64) == 0u64 }
}
""")
    source = root / 'wipe.blood'
    control = (ROOT / 'tests/with_std/wipe_vec.blood').read_text()
    assert 'std.crypto.Wipe.wipe_in_place' in control
    source.write_text(control.replace('std.crypto.Wipe.wipe_in_place', 'std.rt.check_wiped'))
    exe = root / 'wipe'
    subprocess.run([gpu, '--std', lib, exe, source], check=True, timeout=120)
    got = V.observe(exe)
    assert got == (42, b'', b''), got
    print('Vec wipe: same allocation, zero length, all capacity words cleared')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--gpu', type=Path, default=V.DEFAULT_GPU)
    parser.add_argument('--full', action='store_true')
    args = parser.parse_args()
    gpu = V.resolve_cli_path(args.gpu)
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        root = Path(tmp).resolve()
        folder = root / 'oracle'
        source, = V.package(folder, {'main.blood': PROGRAM.encode()})
        for mode in ('dev', 'release'):
            result = V.run(V.oracle(mode=mode), folder, False)
            assert not result.returncode, result.stderr
            assert V.observe(folder / ('cpu_' + mode)) == (42, b'', b'')
        lib = root / 'slot'
        lib.mkdir()
        (lib / 'mutex.blood').write_text(SLOT)
        check(gpu, lib, root, source)
        if args.full:
            check(gpu, ROOT / 'ref/blood/std', root, source)
            wipe_tail(gpu, root)


if __name__ == '__main__':
    main()
