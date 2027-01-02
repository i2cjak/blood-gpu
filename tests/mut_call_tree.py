"""Field writes at the last leaf of a call tree. Run with bench/gpu.sh check python3 tests/mut_call_tree.py GPU."""
from pathlib import Path
import subprocess
import sys
import tempfile


def tree(n, conflict):
    parts = ["struct Ast { nodes: Vec<u64>, depth: u64 }\n"]
    for i in range(n):
        body = "\n".join(f"f{j}(mut a)" for j in (2*i+1, 2*i+2) if j < n)
        if not body:
            body = "a.nodes.push(0)" if conflict and i == n-1 else "a.depth += 1"
        parts.append(f"fn f{i}(mut a: Ast) {{ {body} }}\n")
    return "".join(parts) + """fn read(mut a: Ast, v: Vec<u64>) -> u64 {
    f0(mut a)
    v[0]
}
pub fn main() -> u8 {
    let a = Ast { nodes: [42], depth: 0 }
    read(mut a, a.nodes).to_u8()
}
"""


def repeated(case):
    """Eight calls through the same 300 functions. Only the last may conflict.
    Blood dev and release give 24 for same and param_ok, live_view for the rest.
    """
    src = ['enum Node { Lit { value: str }, No }',
           'struct Ast { nodes: Vec<Node>, seen: u64, other: Vec<Node> }']
    for i in range(300):
        tail = f'if n > {i} {{ n += f{i+1}(mut a, n) }}' if i < 299 else 'a.other.push(.No)'
        src.append(f'fn f{i}(mut a: Ast, x: u64) -> u64 {{\n    let n = x % 7\n' +
                   '    n = (n * 3 + x) % 1009 + 1\n' * 20 + f'    {tail}\n    n\n}}')
    src.append('''fn use_it(mut a: Ast, v: str) -> u64 { f0(mut a, 2) % 2 + v.len() }
fn change(mut a: Ast, v: str) -> u64 { a.nodes.push(.No)
    v.len() }
fn run(mut a: Ast, at: u64) -> u64 {
    let n: u64 = 0''')
    for i in range(8):
        field = 'other' if i == 7 and case == 'field' else 'nodes'
        callee = 'change' if i == 7 and case == 'callee' else 'use_it'
        src.append(f'''    match a.{field}[at] {{
        .Lit {{ value }} => n += {callee}(mut a, value),
        .No => n += 1,
    }}''')
    src.append('''    n
}
pub fn main() -> u8 {
    let a = Ast { nodes: [Node.Lit { value: "ab" }], seen: 0, other: [Node.Lit { value: "cd" }] }
    (run(mut a, 0) % 200).to_u8()
}''')
    text = '\n'.join(src) + '\n'
    if case.startswith('param'):
        text = text.replace('fn use_it(mut a: Ast, v: str) -> u64 {',
                            'fn use_it(mut a: Ast, mut b: Ast, v: str) -> u64 { b.nodes.push(.No)\n')
        text = text.replace('let n: u64 = 0', 'let n: u64 = 0\n    let b = Ast { nodes: [], seen: 0, other: [] }')
        text = text.replace('use_it(mut a, value)', 'use_it(mut a, mut b, value)')
        if case == 'param_bad':
            text = 'use_it(mut b, mut a, value)'.join(text.rsplit('use_it(mut a, mut b, value)', 1))
    return text


def run(gpu, root):
    requests, expected, good = [], [], []
    for n in (3, 310):
        for conflict in (True, False):
            out = root / f"tree{n}_{conflict}"
            src = out.with_suffix(".blood")
            src.write_text(tree(n, conflict))
            requests.append(f"{out}\t{src}\n")
            expected.append("1" if conflict else "0")
            if not conflict:
                good.append((out, 42))
    # Exhaustion used to refuse all five at call three, before any conflict.
    conflicts = []
    message = "value changed while a view of it is live"
    for case in ('same', 'field', 'callee', 'param_ok', 'param_bad'):
        out = root / case
        src = out.with_suffix(".blood")
        src.write_text(repeated(case))
        requests.append(f"{out}\t{src}\n")
        ok = case in ('same', 'param_ok')
        expected.append("0" if ok else "1")
        if ok:
            good.append((out, 24))
        else:
            offset = src.read_bytes().rindex(b"value)")
            conflicts.append(f"{message} at byte {offset}")
    result = subprocess.run([gpu, "--std", "ref/blood/std", "--server"], input="".join(requests),
                            text=True, capture_output=True, timeout=180, check=True)
    assert result.stdout.split() == expected, (result.stdout, result.stderr)
    assert result.stderr.count("argument aliases a place the call changes") == 2, result.stderr
    assert [line for line in result.stderr.splitlines() if message in line] == conflicts, result.stderr
    for out, code in good:
        assert subprocess.run([out], timeout=5).returncode == code, out


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as work:
        run(sys.argv[1], Path(work))
    print("mut call tree 9/9")
