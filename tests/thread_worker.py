"""Stage A uses a private library and a fixed compute-only worker entry."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import os
import resource
import subprocess as sp
import tempfile

LIB = '''namespace std.rt.worker;
priv fn begin() -> u64 = @intrinsic("worker_start");
priv fn wait_for_end() -> u64 = @intrinsic("worker_join");
pub fn start() -> u64 { begin() }
pub fn join() -> u64 { wait_for_end() }
pub fn indirect() -> u64 { start() }
'''
START = 'assert(std.rt.worker.indirect() == 0)\n'
JOIN = 'assert(std.rt.worker.join() == 0)\n'
NORMAL = START + JOIN
COMPUTE = '''fn sum(n: u64) -> u64 {
    let s = 0u64
    for i in 0u64..n { s += i }
    s
}
fn compute() -> u64 { assert(sum(1000) == 499500)
42 }'''
GOOD = (42, b'', b'')
TRAP = (101, b'', b'blood trap: assertion_failed\n')


DIVIDE = (101, b'', b'blood trap: division_by_zero\n')


def run_case(root, gpu, name, worker, body, expect, prefix='', repeats=1):
    directory = root / name
    directory.mkdir()
    lib = directory / 'lib'
    lib.mkdir()
    (lib / 'worker.blood').write_text(LIB + worker + '\n')
    src = directory / 'main.blood'
    src.write_text(prefix + 'pub fn main() -> u8 {\n' + body + '\n42\n}\n')
    exe = directory / 'out'
    p = sp.run(['bench/gpu.sh', 'check', 'timeout', '90', gpu, '--std', lib, exe, src],
               capture_output=True)
    if expect is None:
        if name.startswith('binding_'):
            assert b'worker requires exactly one compute() -> u64' in p.stderr, p
        assert p.returncode == 1 and not exe.exists(), (name, p)
        print(name, 'refused', p.stderr.strip())
        return
    assert p.returncode == 0, (name, p)

    def check(_, command=(exe,)):
        # A piped core handler can delay waitpid even with a zero core limit.
        result = sp.run(command, capture_output=True, timeout=30 if name == 'overflow' else 5)
        actual = result.returncode, result.stdout, result.stderr
        assert actual in (expect if isinstance(expect, set) else {expect}), (name, actual)

    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(check, range(repeats)))
    print(name, 'passed', repeats, os.getloadavg(), flush=True)
    if name in ('normal', 'early', 'race', 'repeat'):
        cpus = sorted(os.sched_getaffinity(0))[:2]
        assert len(cpus) == 2
        command = ['taskset', '-c', ','.join(map(str, cpus)), exe]
        count = max(8, repeats)
        with ThreadPoolExecutor(max_workers=8) as pool:
            list(pool.map(lambda i: check(i, command), range(count)))
        print(name, 'pinned', cpus, count, 'passed', os.getloadavg(), flush=True)



def server_orders(root, gpu, baseline):
    lib = root / 'library'
    lib.mkdir()
    (lib / 'worker.blood').write_text(LIB + COMPUTE +
        '\n@budget(max_heap_allocs: 0)\npub fn limited() -> u64 { 42 }\n')
    programs = {
        'ordinary': 'pub fn main() -> u8 { 42 }',
        'worker': 'pub fn main() -> u8 {\n' + NORMAL + '42\n}',
        'refused': 'pub fn main() -> u8 {\n' + NORMAL +
                   'assert(std.rt.worker.limited() == 42)\n42\n}',
    }
    for name, code in programs.items():
        (root / (name + '.blood')).write_text(code + '\n')
    images = {}
    if baseline:
        ref = root / 'baseline'
        sp.run(['bench/gpu.sh', 'check', 'timeout', '90', baseline, '--std', lib, ref,
                root / 'ordinary.blood'], check=True)
        images['ordinary'] = ref.read_bytes()
    for turn, (a, b) in enumerate([('ordinary', 'worker'), ('worker', 'ordinary')]):
        order = [a, b, a, 'refused', b, a]
        targets = [root / f'output-{turn}-{i}' for i in range(len(order))]
        requests = ''.join(f"{exe}\t{root / (name + '.blood')}\n"
                           for exe, name in zip(targets, order))
        p = sp.run(['bench/gpu.sh', 'check', 'timeout', '90', gpu, '--std', lib, '--server'],
                   input=requests, capture_output=True, text=True, check=True)
        assert p.stdout.split() == ['0', '0', '0', '1', '0', '0'], p
        for name, exe in zip(order, targets):
            if name == 'refused':
                assert not exe.exists()
                continue
            image = exe.read_bytes()
            assert images.setdefault(name, image) == image, (turn, name)
            result = sp.run([exe], capture_output=True, timeout=5)
            assert (result.returncode, result.stdout, result.stderr) == GOOD, result
    print('both server orders and recovery passed', flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--gpu', default='build/blood-gpu')
    parser.add_argument('--runs', type=int, default=1)
    parser.add_argument('--baseline', help='compiler for the ordinary ELF comparison')
    parser.add_argument('--server-only', action='store_true')
    args = parser.parse_args()
    if args.runs < 1:
        parser.error('--runs must be positive')
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    with tempfile.TemporaryDirectory() as tmp:
        if args.server_only:
            server_orders(Path(tmp), args.gpu, args.baseline)
            return
        def case(name, worker, body=NORMAL, expect=GOOD, prefix='', runs=args.runs):
            run_case(Path(tmp), args.gpu, name, worker, body, expect, prefix, runs)
        entry = 'fn compute() -> u64 { 42 }\n'
        case('binding_missing', '', NORMAL, None)
        case('binding_duplicate', entry + entry, NORMAL, None)
        case('binding_wrong_type', 'fn compute(x: u64) -> u64 { x }', NORMAL, None)
        case('normal', COMPUTE)
        case('shared', 'pub ' + COMPUTE,
             'let a: [u64; 1024] = [42u64; 1024]\n' + START +
             'assert(std.rt.worker.sum(1000) == 499500)\n' + JOIN +
             'assert(a[0] == 42 && a[1023] == 42)\n')
        case('early', COMPUTE, START + 'let n = 0u64\nfor i in 0u64..100000u64 { n += i }\nassert(n == 4999950000)\n' + JOIN)
        case('repeat', COMPUTE, 'for i in 0u64..1000u64 {\n' + NORMAL + '}\n', runs=1)
        case('duplicate', COMPUTE, START + 'assert(std.rt.worker.start() == 22)\n' + JOIN +
             'assert(std.rt.worker.join() == 3)\n')
        trap = 'fn compute() -> u64 { assert(false)\n42 }'
        case('trap', trap, NORMAL, TRAP)
        divide = 'fn hide(n: u64) -> u64 { n }\n'
        case('divide', divide + 'fn compute() -> u64 { 1u64 / hide(0) }', NORMAL, DIVIDE)
        case('race', trap, START + 'let x = 1u64 / hide(0)\nassert(x == 1)\n' + JOIN,
             {TRAP, DIVIDE}, divide)
        case('overflow', '''fn recurse(n: u64) -> u64 {
            if n == 0 { 0 } else { 1 + recurse(n - 1) }
        }
        fn compute() -> u64 { recurse(1000000) }''', NORMAL, (-11, b'', b''))
        for key in ['max_heap_allocs', 'max_buffer_copies']:
            attr = '@budget(' + key + ': 1)\n'
            case(key, COMPUTE, NORMAL, None, attr)
            case('library_' + key, attr + COMPUTE, NORMAL, None)
        case('allocating', 'fn compute() -> u64 { let a = [1u64, 2u64]\na[0] }', NORMAL, None)
        case('transitive', 'fn unsafe_leaf() -> u64 { let a = [3u64, 4u64]\na[0] }\n'
             'fn compute() -> u64 { unsafe_leaf() }', NORMAL, None)
        case('nested', 'fn compute() -> u64 { start() }', NORMAL, None)
        server_orders(Path(tmp), args.gpu, args.baseline)


if __name__ == '__main__':
    main()
