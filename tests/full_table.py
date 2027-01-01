"""Check type interning at capacity, including retained collision chains."""
import argparse
import re
from pathlib import Path
import subprocess as sp
import tempfile

TYPES = Path(__file__).resolve().parents[1] / 'src/types.cuh'
SLOTS = int(re.search(r'MinTypeSlots=(\d+)', TYPES.read_text())[1])
ORIGINAL = 1 << 12  # Retain the original wrong-value example unchanged.
FULL = 'arena or nesting limit at byte 0\n'
BAD = 'struct Broken{x:Missing}\n'
MISSING = f'type mismatch at byte {BAD.index("Missing")}\n'
MAIN = 'pub fn main()->u8{42}\n'


def records(lengths):
    # Keep even the largest request under the first table growth threshold.
    fields = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ'
    lines = []
    for i in range(0, len(lengths), len(fields)):
        parts = [f'{name}:[u8;{n}]' for name, n in zip(fields, lengths[i:])]
        lines.append(f'struct Row{i}{{' + ','.join(parts) + '}\n')
    result = ''.join(lines)
    assert len(result) + len(MAIN) < (16 * SLOTS)
    return result


def requests(gpu, flags, root, cases, repeat):
    inputs = []
    for label, source, error in cases:
        src = root / (label + '.blood')
        src.write_text(source)
        inputs.append((src, error))
    runs = [(root / f'{src.stem}-{i}', src, err)
            for i in range(repeat) for src, err in inputs]
    proc = sp.run([gpu, *flags, '--server'], text=True, capture_output=True,
                  input=''.join(f'{out}\t{src}\n' for out, src, _ in runs), timeout=180)
    assert proc.returncode == 0, proc
    assert proc.stdout == ''.join('1\n' if err else '0\n' for _, _, err in runs), proc
    assert proc.stderr == ''.join(err for _, _, err in runs), proc.stderr
    reference = {}
    for out, src, err in runs:
        if err:
            assert not out.exists(), out
            continue
        image = out.read_bytes()
        if src not in reference:
            result = sp.run([out], capture_output=True, timeout=5)
            assert (result.returncode, result.stdout, result.stderr) == (42, b'', b''), result
            reference[src] = image
        assert image == reference[src], out
        out.unlink()
    print(len(runs), 'requests passed', [src.stem for src, _ in inputs], flush=True)


def home(kind, a, b=0, slots=SLOTS):
    key = (kind << 58) | (a << 29) | b
    return ((key * 0x9E3779B97F4A7C15) >> 32) & (slots - 1)


def bucket(n, slots=SLOTS):
    return home(2, 3, n, slots)  # ArrayOf, Byte


def home_lengths(slots):
    homes = {}
    for n in range(10000, 2000000):
        if slots != ORIGINAL and n in (16384, 32768, 65536):
            continue  # Also used by the retained standard library.
        homes.setdefault(bucket(n, slots), n)
        if len(homes) == slots:
            return homes
    raise AssertionError('incomplete coverage')


def copy_cases(homes):
    slots = len(homes)

    def key(kind, a, b=0):
        return home(kind, a, b, slots)

    # Generic bodies use Inner<T>. Copying a concrete Outer<u8> in main
    # needs one additional entry for Inner<u8>. No library beyond prelude.
    source = """@derive(Copy) struct Inner<T> { n:u8 }
@derive(Copy) struct Outer<T> { inner:Inner<T> }
fn create<T>(n:u8)->Outer<T> { Outer<T>{inner:Inner<T>{n:n}} }
fn change<T>(mut b:Outer<T>) { b.inner.n=7 }
fn read<T>(b:Outer<T>)->u8 { b.inner.n }
pub fn main()->u8 {
 let a:Outer<u8> = create<u8>(42);
 let b=a;
 change(mut b);
 read(a)
}
"""
    cons, instance, composite = 4, 9, (1 << 26) + slots  # retained prelude slots
    inner, outer = 33 + 14, 33 + 15  # Named + first two declarations
    param, byte = key(cons, 8), key(cons, 3)
    occupied = {param, byte, key(instance, inner, composite + param),
                key(instance, outer, composite + param),
                key(instance, outer, composite + byte)}
    field = key(instance, inner, composite + byte)
    assert len(occupied) == 5 and field not in occupied
    lengths = [n for k, n in homes.items() if k not in occupied]
    return [('copy_fit', source + records([n for n in lengths if n != homes[field]]), ''),
            ('copy_full', source + records(lengths), '')]


def distinct(depth):
    # Two different arguments per level force the Copy walk to intern
    # exponentially many types from a small source.
    lines = ['fn one<T: std.Copy>() -> u8 { 42 }',
             '@derive(Copy) struct L<T> { x: T }']
    prev = 'L'
    for i in range(depth):
        fields = [f'{name}: Option<{prev}<(T, {ty})>>' for name, ty in [('a', 'u8'), ('b', 'u16')]]
        prev = f'S{i}'
        lines.append('@derive(Copy) struct ' + prev + '<T> { ' + ', '.join(fields) + ' }')
    lines.append('pub fn main() -> u8 { one<' + prev + '<u64>>() }')
    return '\n'.join(lines) + '\n'


def unused_tuples():
    # Known accept gaps on 7ebb2e4, each about 54 KB. The first refusal
    # is at 4094 distinct array types. Two Cons nodes and one TupleOf
    # need three more slots even if the tuple is discarded. The request
    # retry must also recover the original examples with all 4096 occupied.
    lengths = list(home_lengths(ORIGINAL).values())
    for label, tail in [
        ('discard', 'pub fn main()->u8{let _=(1u64,2u8);42}'),
        ('unused', 'pub fn main()->u8{let z=(1u64,2u8);42}'),
        ('sample', 'struct Sample{x:u64} pub fn main()->u8{let z=(Sample{x:1u64},2u8);42}'),
    ]:
        for n in (ORIGINAL - 3, ORIGINAL - 2, ORIGINAL):
            yield f'{label}{n}', records(lengths[:n]) + tail + '\n', FULL if n > ORIGINAL - 3 else ''


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--gpu', type=Path, default=Path('build/blood-gpu'))
    parser.add_argument('--repeat', type=int, default=50)
    parser.add_argument('--before-retry', type=Path, help='also verify the three known gaps on 7ebb2e4')
    args = parser.parse_args()
    gpu = args.gpu.resolve()
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        if args.before_retry:
            requests(args.before_retry.resolve(), [], root, list(unused_tuples()), 1)
        requests(gpu, [], root, [(name, src, '') for name, src, _ in unused_tuples()], 1)
        lengths = list(range(40000, 40000 + SLOTS + 1))
        cases = [(f'rows{n}', records(lengths[:n]) + MAIN, '')
                 for n in (SLOTS - 1, SLOTS + 1, SLOTS)]
        # Fill every home slot exactly once. A new tuple then runs out
        # of room in lowering, after every signature has succeeded.
        homes = home_lengths(SLOTS)
        packed = records(list(homes.values()))
        cases.extend([
            ('packed', packed + MAIN, ''),
            ('tuple', packed + 'struct Sample{x:u64} pub fn main()->u8{let z=(Sample{x:1u64},2u8);42}\n', ''),
            ('bad', BAD + MAIN, MISSING),
            ('competing', BAD + records(lengths) + MAIN, MISSING),
            ('recovered', MAIN, '')])
        for flags in ([], ['--std', 'ref/blood/std']):
            requests(gpu, flags, root, cases, args.repeat)
        # A growing argument never repeats. The final refusal must not
        # leave the next request in the same server with a larger minimum.
        growing = """@derive(Copy)
struct G<T> { x: Option<G<(T, u8)>> }
fn one<T: std.Copy>() -> u8 { 42 }
pub fn main() -> u8 { one<G<u8>>() }
"""
        requests(gpu, [], root, [
            ('distinct10', distinct(10), ''),
            ('growing', growing, FULL),
            ('bad', BAD + MAIN, MISSING),
            ('recovered', MAIN, '')], min(args.repeat, 3))
        copies = copy_cases(homes)
        if SLOTS > ORIGINAL:
            for label, source, _ in copy_cases(home_lengths(ORIGINAL)):
                copies.append(('original_' + label, source, ''))
        requests(gpu, [], root, copies, args.repeat)
        lib = root / 'lib'
        lib.mkdir()
        kept = lib / 'kept.blood'
        chain = [n for n in range(100000, 100000 + 300 * SLOTS) if bucket(n) == SLOTS - 1][:270]
        assert len(chain) == 270
        kept.write_text(records(chain).replace('Row', 'Saved'))
        # Every retained id must be reused, or the exact-fit request overflows.
        requests(gpu, ['--std', lib], root, [
            ('reuse', records(lengths[:-1] + chain) + MAIN, ''),
            ('extra', records(lengths + chain) + MAIN, ''),
            # Grow the allocation, then shrink the logical table on reuse.
            ('larger', records(lengths + chain) + MAIN + ' ' * (16 * SLOTS), ''),
            ('again', records(lengths + chain) + MAIN, '')], args.repeat)
        kept.write_text(records(lengths))
        result = sp.run([gpu, '--std', lib, '--server'], input='', text=True,
                        capture_output=True, timeout=30)
        assert (result.returncode, result.stdout, result.stderr) == (
            2, '', 'the library does not load: ' + FULL), result
        print('oversized library rejected')


if __name__ == '__main__':
    main()
