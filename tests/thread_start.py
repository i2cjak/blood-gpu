"""Exercise the Linux thread entry without a libc or a compiler frontend."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import resource
import signal
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = r'''
#include "thread_start.c"
static void check(void) {
    Worker *w;
    __asm__ volatile("mov %%fs:%c1,%0":"=r"(w):"i"(offsetof(Worker,self)));
    unsigned mx;
    unsigned short cw;
    Word flags, cursor;
    __asm__ volatile("stmxcsr %0; fnstcw %1; pushfq; pop %2; mov %%r15,%3"
                     :"=m"(mx),"=m"(cw),"=r"(flags),"=r"(cursor));
    struct { Word base, flags, size; } alt = {0};
    if (linux_call(__NR_sigaltstack,0,(Word)&alt,0,0,0,0) ||
        alt.base != (Word)w + AltBase || alt.size != Alt ||
        mx != 0x1f80 || cw != 0x37f || (flags & 1024) || w->cursor != cursor ||
        w->limit != cursor || w->state[5]!=~0UL || w->state[15]!=~0UL || w->tls[1])
        w->error=22;
    w->tls[1] = 42;
}
static __attribute__((noinline)) Word deep(Word n) {
    volatile Word a[128];
    a[0] = n;
    return n ? deep(n-1) + a[0] : 1;
}
static void overflow(void) {
    if (deep(1000000)) __builtin_trap();
}
static void trap(void) {
    static const char msg[] = "blood trap: assertion_failed\n";
    linux_call(__NR_write,2,(Word)msg,sizeof(msg)-1,0,0,0);
    linux_call(__NR_exit_group,101,0,0,0,0,0);
    __builtin_unreachable();
}
__attribute__((force_align_arg_pointer)) void _start(void) {
    int rc = 0;
    linux_call(__NR_prctl,4,0,0,0,0,0); // PR_SET_DUMPABLE: avoid system crash collectors
    Worker *w = 0;
    unsigned mx=0x7f80;
    unsigned short cw=0xf7f;
    __asm__ volatile("ldmxcsr %0; fldcw %1"::"m"(mx),"m"(cw));
    for (int i=0;i<COUNT;i++) {
        rc=start_worker(&w, ENTRY, 0);
        if(rc)break;
        if(EARLY)while(__atomic_load_n(&w->tid,__ATOMIC_ACQUIRE))__asm__ volatile("pause");
        rc=join_worker(&w);
        if(rc)break;
        if(w || join_worker(&w)!=3){rc=23;break;}
    }
    linux_call(__NR_exit_group,rc,0,0,0,0,0);
    __builtin_unreachable();
}
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runs', type=int, default=1000)
    args = parser.parse_args()
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    with tempfile.TemporaryDirectory() as tmp, ThreadPoolExecutor(4) as pool:
        for entry, early, count, code, err in [
                ('check', 0, 1, 0, b''), ('check', 1, 1, 0, b''),
                ('check', 0, 1000, 0, b''), ('overflow', 0, 1, -signal.SIGSEGV, b''),
                ('trap', 0, 1, 101, b'blood trap: assertion_failed\n')]:
            exe = Path(tmp) / 'probe'
            subprocess.run(['gcc', '-static', '-nostdlib', '-Os', '-fno-stack-protector',
                            '-ffixed-r15', '-mno-red-zone', '-I', ROOT / 'tools',
                            f'-DENTRY={entry}', f'-DEARLY={early}', f'-DCOUNT={count}',
                            '-o', exe, '-x', 'c', '-'], input=SOURCE.encode(), check=True)

            def run(i):
                p = subprocess.run([exe], capture_output=True, timeout=10)
                got = p.returncode, p.stdout, p.stderr
                assert got == (code, b'', err), (entry, early, count, i, got)

            runs = args.runs if count == 1 else 1
            list(pool.map(run, range(runs)))
            print(entry, 'early' if early else 'join', runs, 'x', count, 'passed')


if __name__ == '__main__':
    main()
