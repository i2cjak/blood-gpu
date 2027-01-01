"""Measure Linux worker mappings at synchronized points, without a GPU."""
from pathlib import Path
from select import select
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = r'''
#include "thread_start.c"
static void point(char c) {
    if (linux_call(__NR_write,1,(Word)&c,1,0,0,0)!=1 ||
        linux_call(__NR_read,0,(Word)&c,1,0,0,0)!=1)
        linux_call(__NR_exit_group,2,0,0,0,0,0);
}
static void touch(void) {
    Worker *w;
    __asm__ volatile("mov %%fs:%c1,%0":"=r"(w):"i"(offsetof(Worker,self)));
    if (w->limit - w->cursor != CAP) { w->error=22; return; }
    point('0');
    Word at = 0;
    for (Word mb=1;mb<=64 && (mb<<20)<=CAP;mb*=8) {
        for (; at<(mb<<20);at+=Page)
            *(volatile char *)(w->cursor + at) = 1;
        point('T');
    }
    *(volatile char *)(w->limit-1) = 2;
    point('L');
}
__attribute__((force_align_arg_pointer)) void _start(void) {
    Worker *w=0;
    point('B');
    int rc=start_worker(&w,touch,CAP);
    if (!rc) rc=join_worker(&w);
    if (!rc) point('J');
    linux_call(__NR_exit_group,rc,0,0,0,0,0);
    __builtin_unreachable();
}
'''


def measure(exe, mb):
    subprocess.run(['gcc', '-static', '-nostdlib', '-Os', '-ffixed-r15',
                    '-fno-stack-protector', '-mno-red-zone', '-I', ROOT / 'tools',
                    f'-DCAP=({mb}UL<<20)', '-o', exe, '-x', 'c', '-'],
                   input=SOURCE.encode(), check=True)
    p = subprocess.Popen([exe], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    try:
        proc = Path('/proc') / str(p.pid)
        samples = []
        for event in b'B0' + b'T' * sum(n <= mb for n in (1, 8, 64)) + b'LJ':
            assert select([p.stdout], [], [], 5)[0], 'worker stalled'
            assert p.stdout.read(1) == bytes([event]), event
            size = next(int(row.split()[1]) for row in (proc / 'status').read_text().splitlines()
                        if row.startswith('VmSize:'))
            rss = next(int(row.split()[1]) for row in (proc / 'smaps_rollup').read_text().splitlines()
                       if row.startswith('Rss:'))
            samples.append((size, rss))
            p.stdin.write(b'.')
            p.stdin.flush()
        assert p.wait(timeout=5) == 0
        base, resident = samples[0]
        assert samples[1][0] - base == mb * 1024 + 8276
        assert samples[-1][0] == base
        print(mb, 'MiB, virtual delta KiB', samples[1][0] - base,
              'RSS deltas KiB', [r - resident for _, r in samples[1:]])
    finally:
        if p.poll() is None:
            p.kill()
            p.wait()


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as tmp:
        for size in (1, 32, 256, 1024, 8192):
            measure(Path(tmp) / 'probe', size)
