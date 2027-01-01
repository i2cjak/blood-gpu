"""windowsOnly() in src/lower_intrinsic.cuh turns std's addresses for calls into Windows into a trap. Every way to
them must test for the system first. raw_sources.py runs this on the library.
"""
import re

HEAD = re.compile(r'^(?:@\w+(?:\([^)]*\))? )*(?:pub |priv )?fn ([\w.]+)')
GUARD = re.compile(r'is \.Windows|is std\.os\.Os\.Windows|os\.windows\(\)|target_os\(\) [!=]= 2')
ADDRESS = re.compile(r'intrinsic\("(?:atomic_addr|rt_slice_ptr|rt_slice_from_parts)"')
# Nothing in std calls these without a test, and they are about to call into Windows, which is refused for Linux.
TOPS = {'std.sys.win_stat', 'rt_win_parse_cmdline', 'rt_win_parse_cmdline_at'}


def functions(lib):
    declared, bodies = [], []
    for file in lib.rglob('*.blood'):
        if file.stem.endswith('_tests'):
            continue
        lines, i = file.read_text().split('\n'), 0
        while i < len(lines):
            head = HEAD.match(lines[i])
            if head and ADDRESS.search(lines[i]):
                if head[1].startswith('win') and head[1] != 'winp_slice_u8_ptr':
                    declared.append(head[1])
            elif head and 'intrinsic(' not in lines[i]:
                j = i
                while j < len(lines) and not lines[j].startswith('}') and not (j == i and lines[j].rstrip().endswith('}')):
                    j += 1
                text = '\n'.join(re.sub(r'//.*', '', x) for x in lines[i:j + 1])
                bodies.append((head[1], text[head.end():]))
                i = j
            i += 1
    return declared, bodies


def check(lib):
    declared, bodies = functions(lib)
    assert len(declared) >= 20, declared
    seen, work, tops = set(), list(declared), set()
    while work:
        name = work.pop()
        call = re.compile(r'(?<![\w.])(?:std\.(?:\w+\.)*)?' + re.escape(name) + r'\(')
        called = False
        for caller, text in bodies:
            use = None if caller == name else call.search(text)
            if use is None:
                continue
            called = True
            test = GUARD.search(text)
            if (test is None or test.start() > use.start()) and caller not in seen:
                seen.add(caller)
                work.append(caller)
        if not called and name not in declared:
            tops.add(name)
    assert tops == TOPS, f'Review windowsOnly(): reached without a test for Windows from {sorted(tops ^ TOPS)}'
