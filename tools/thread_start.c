// Linux x86-64 only. The child never enters libc and has no parent stack frame.
#include <linux/sched.h>
#include <linux/futex.h>
#include <asm/unistd.h>
#include <stddef.h>
#include <stdint.h>

typedef unsigned long Word;
typedef struct {
    Word limit;
    Word cursor;
    Word self;
    void (*entry)(void);
    int tid;
    int error;
    unsigned mxcsr;
    Word state[256];
    unsigned char tls[1024];
} Worker;

enum {
    Page = 4096, Stack = 8 << 20, Alt = 64 << 10,
    StackEnd = Page + Page + Stack,
    AltBase = StackEnd + Page, ArenaBase = AltBase + Alt + Page,
    Overhead = ArenaBase + Page
};
_Static_assert(sizeof(Worker) <= Page, "control page overflow");

static inline long linux_call(long nr, Word a, Word b, Word c, Word d, Word e, Word f) {
    register Word r10 __asm__("r10") = d;
    register Word r8 __asm__("r8") = e;
    register Word r9 __asm__("r9") = f;
    __asm__ volatile("syscall" : "+a"(nr) : "D"(a), "S"(b), "d"(c),
                     "r"(r10), "r"(r8), "r"(r9) : "memory","cc","rcx","r11");
    return nr;
}

// The kernel installs FS and the new stack before entering this branch.
// The child may already have exited when the parent next runs.
static __attribute__((noinline)) long launch(Worker *w) {
    Word top = (Word)w + StackEnd;
    Word flags = CLONE_VM | CLONE_FS | CLONE_FILES | CLONE_SIGHAND |
                 CLONE_THREAD | CLONE_SYSVSEM | CLONE_SETTLS |
                 CLONE_PARENT_SETTID | CLONE_CHILD_CLEARTID;
    long result = __NR_clone;
    register Word r10 __asm__("r10") = (Word)&w->tid;
    register Word r8 __asm__("r8") = (Word)w;
    __asm__ volatile(
        "syscall\n"
        "test %%rax,%%rax\n"
        "jnz 1f\n"
        "cld\n"
        "fninit\n"
        "ldmxcsr %%fs:%c[mx]\n"
        "mov %%fs:%c[cursor],%%r15\n"
        "mov %%fs:%c[self],%%rdi\n"
        "call worker_enter\n"
        "ud2\n"
        "1:\n"
        : "+a"(result)
        : "D"(flags), "S"(top), "d"(&w->tid), "r"(r10), "r"(r8),
          [mx]"i"(offsetof(Worker,mxcsr)), [cursor]"i"(offsetof(Worker,cursor)),
          [self]"i"(offsetof(Worker,self))
        : "rcx","r11","memory","cc");
    return result;
}

static __attribute__((used,noreturn)) void worker_enter(Worker *w) {
    struct { Word base, flags, size; } alt = {(Word)w + AltBase,0,Alt};
    long rc = linux_call(__NR_sigaltstack,(Word)&alt,0,0,0,0,0);
    if (rc < 0) w->error = -rc;
    else w->entry();
    linux_call(__NR_exit,0,0,0,0,0,0);
    __builtin_unreachable();
}

// One outstanding worker, owned and joined by the creating thread. A worker
// cannot transfer a pointer into this mapping to its caller.
// Only the measurement harness requests payload pages. A scalar worker
// starts with its cursor at the guard and cannot allocate.
static int start_worker(Worker **handle, void (*entry)(void), Word arena) {
    if (arena > (16UL << 30) || arena % Page) return 11;
    Word span = Overhead + arena;
    if (*handle || !entry) return 22;
    long raw = linux_call(__NR_mmap,0,span,3,0x4022,-1,0);
    if (raw < 0) return 11;
    Worker *w = (Worker *)raw;
    if (linux_call(__NR_mprotect,raw+Page,Page,0,0,0,0) ||
        linux_call(__NR_mprotect,raw+StackEnd,Page,0,0,0,0) ||
        linux_call(__NR_mprotect,raw+AltBase+Alt,Page,0,0,0,0) ||
        linux_call(__NR_mprotect,raw+span-Page,Page,0,0,0,0)) {
        linux_call(__NR_munmap,raw,span,0,0,0,0);
        return 11;
    }
    w->self = raw;
    w->entry = entry;
    w->cursor = raw + ArenaBase;
    w->limit = w->cursor + arena;
    w->state[5] = w->state[15] = ~0UL;
    w->mxcsr = 0x1f80;
    long tid = launch(w);
    if (tid < 0) {
        linux_call(__NR_munmap,raw,span,0,0,0,0);
        return tid == -12 ? 11 : -tid;
    }
    *handle = w;
    return 0;
}

static int join_worker(Worker **handle) {
    Worker *w = *handle;
    if (!w) return 3;
    for (;;) {
        int tid = __atomic_load_n(&w->tid,__ATOMIC_ACQUIRE);
        if (!tid) break;
        // clear_child_tid wakes a shared futex, not FUTEX_WAIT_PRIVATE.
        long rc = linux_call(__NR_futex,(Word)&w->tid,FUTEX_WAIT,tid,0,0,0);
        if (rc < 0 && rc != -4 && rc != -11) return -rc;
    }
    int error = w->error;
    *handle = 0;
    linux_call(__NR_munmap,(Word)w,w->limit - (Word)w + Page,0,0,0,0);
    return error;
}

#ifdef GENERATED_THREAD
// The threaded image extends its zero-filled segment down by one page.
// Only the creator writes handle and capacity. Only fatal is shared.
typedef struct {
    Worker main;
    Worker *handle;
    Word capacity;
    void (*entry)(void);
    int fatal;
} Control;
_Static_assert(sizeof(Control)<=Page,"main control page overflow");
#define control ((Control *)0x0fffe000UL)
#define api __attribute__((force_align_arg_pointer))

api __attribute__((noreturn)) void fatal_thread(const char *message, Word size) {
    if (__atomic_exchange_n(&control->fatal,1,__ATOMIC_ACQ_REL)) {
        for (;;) __asm__ volatile("pause");
    }
    while (size) {
        long n = linux_call(__NR_write,2,(Word)message,size,0,0,0);
        if (n == -4) continue;
        if (n <= 0) break;
        message += n;
        size -= n;
    }
    linux_call(__NR_exit_group,101,0,0,0,0,0);
    __builtin_unreachable();
}

api int init_thread(void (*entry)(void), Word cursor) {
    Word *limit = (Word *)0x10000008UL;
    Worker *w = &control->main;
    if (cursor != 0x10000018UL) control->capacity = *limit - cursor;
    w->self = (Word)w;
    w->limit = *limit;
    w->cursor = cursor;
    w->state[5] = w->state[15] = ~0UL;
    control->entry = entry;
    return linux_call(__NR_arch_prctl,0x1002,(Word)w,0,0,0,0) ? 11 : 0;
}

api int spawn_thread(void) {
    if (!control->capacity) return 11;
    return start_worker(&control->handle,control->entry,0);
}
api int await_thread(void) {
    return join_worker(&control->handle);
}
#endif
