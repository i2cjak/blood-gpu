"""Print a Blood benchmark with repeated indexed arguments. All cases return 42."""
import argparse


def program(kind, count):
    if kind == 'loop':
        return f'''fn main() -> u8 {{
 let pairs = [(1u64, 2u64); {count}]
 let total: u64 = 0
 for e in pairs {{ total += e.0 + e.1 }}
 if total == {count * 3} {{ 42 }} else {{ 0 }}
}}
'''
    call = 'f(mut s, s.v[i])' if kind == 'write' else 'read(s.v[i])'
    # Before the first mutation the two fields total 84. Each later call
    # sees two ones. The read-only control sees 84 every time.
    expected = 84 + (count - 1) * (2 if kind == 'write' else 84)
    return '''@derive(Copy)
struct F { x: u64, t: (u64,u64) }
struct S { v: Vec<F> }
fn read(a: F) -> u64 { a.x + a.t.0 }
fn set(mut s: S, a: F) -> u64 {
 s.v[2].x = 1
 s.v[2].t.0 = 1
 a.x + a.t.0
}
fn many(f: (mut S, F) -> u64) -> u64 {
 let s = S { v: [F { x: x, t: (x,x) } for x in 40u64..45] }
 let i: u64 = 2
 let total: u64 = 0
''' + f' total += {call}\n' * count + ''' total
}
fn main() -> u8 { if many(set) == EXPECT { 42 } else { 0 } }
'''.replace('EXPECT', str(expected))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('kind', choices=['read', 'write', 'loop'])
    parser.add_argument('--count', type=int, default=1024)
    args = parser.parse_args()
    if args.count < 1:
        parser.error('count must be positive')
    print(program(args.kind, args.count), end='')
