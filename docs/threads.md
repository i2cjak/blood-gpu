# Linux threads in a static executable

The x86-64 prototype runs a single computing worker through the private test library in `tests/thread_worker.py`. `std.sys.Thread` and the tasks of std still start none. A program can start threads of its own through an extern service, see the next section. The executable has no dynamic loader and uses Linux system calls directly.

## pthread_create in an extern service of the program

`pthread_create`, `pthread_join` and `pthread_kill` are routines of `tools/gen_process.py`. The thread runs a function marked `@c_fn`, with an 8 MiB stack above a guard page and up to 1 GiB of heap of its own. Attributes are refused with EINVAL. A trap in any thread ends the program.

Generated code finds the heap limit, the heap floor and the state slots at fixed addresses. Each thread has its own copy of those two pages. A request that calls `pthread_create` sets `StartsThreads`, and `Writer::fixed` then writes each access as `fs:[rip+d]` instead of `[address]`, which has the same length. The base of fs is 0 in the main thread and the distance to the copy in another, so the measured offsets stay valid. Only the address of the thread block and the entry of a `@c_fn` function are longer. Other programs keep the plain addresses.

* State slots 241 to 249 hold the thread's ID, its result and where its heap lies. `pthread_self` returns the address of the thread block.
* A program that starts threads may not use `std.perf.heap_allocs`, `heap_bytes` or `buffer_copies`, as their counters are for one thread. The compiler refuses it with code 5 (`gaps/accept/c_thread_perf`).
* The block of process state at `RtBss+3072` and the slots for constants are shared. A constant that a thread builds lies on the heap of that thread, so what a thread used of its heap stays mapped after join, and `pthread_join` gives back the rest. State slot 204 says how far that is. A program that starts many threads which allocate keeps that memory. When a callback ran in the thread (a signal handler), the 17 MiB for callbacks stay too.
* The std functions for threads in `std.rt` are still refused, because the scheduler behind them is not ready for a second thread.
* `tests/thread_blobs.py` runs the routines on the host without a compiler.

## Passing a numeric job

The private test in `tests/passed_job.py` exercises the job handoff independently of OS thread creation. A direct capture-free entry takes and returns a u64. The private spawn wrapper packages the managed slot address and the entry code address as two words. The runtime copies those 16 bytes before returning to the creator. A complemented code address selects an adapter that takes the relocated packet address and creates its own frame. A normal inline unwind hook still uses the frame that created it.

The compiler refuses unproven forwarded callbacks, captured parent locals and other slot types. The runtime owns the slot until the result is collected. Moving the packet does not transfer ownership of a caller stack frame.

## Selecting the runtime before measuring code

The decision belongs to one compilation request. Loading the standard library or seeing a declaration named pthread_create is insufficient.

1. The kept library can bind `worker_start` and `worker_join` only in `std.rt.worker`. Each binding requires exactly one free function named `compute` with signature `() -> u64`. A tagged Address operation keeps the entry in the reference graph. The returned value of the computation is discarded. The caller gets the status of start or join.
2. At library load, `countReferences` marks declarations whose bodies contain tagged addresses. Every request starts with a fresh report. When `followReferences` visits a marked declaration it atomically sets a bit in that report. All application bodies are seeds, so an unused application function that starts a worker counts as reached. An unused library function alone costs no extra launch or report read.
   The host checks the bit in the ordinary report download after GPU publication, or after reachability for `--check`. Program errors take priority. Only a reached binding triggers `selectWorker` and one more report download. For executable requests `finishWorker` runs between those steps. A validation error prevents writing the image and leaves any existing output untouched.
3. A zeroed request word receives the worker ID plus one after validation. The compiler never modifies cached IR. A visited set bounds the walk through direct worker calls, including recursion. The worker accepts scalar arithmetic, stack locals, control flow, checks and direct calls. At most 256 locals per worker function keep the frame adjustment below one guard page. Main may additionally allocate, copy and read records and arrays. Both paths reject indirect calls, raw memory operations, dynamic traps, state operations and budget annotations on reached bodies. Services and closures are outside this subset.
4. Both passes retain ordinary instruction lengths. After publication, `finishWorker` uses IR offsets to pad region saves and rewinds only in functions visited by the worker walk and to replace each tagged address with a call that pushes one result. It checks the existing startup call target before redirecting it to initialization. It checks the four register-immediate opcodes in every trap stub before reusing the message length and address. It appends the runtime and startup stub after checking output capacity, then extends the executable segment. The request word remains zero for ordinary images. The server tests alternate ordinary and threaded requests in both orders and include recovery after a refused request.

## Heap ownership

Main retains its entire heap and its normal storage reuse. Only functions reachable from the scalar worker skip region operations. They allocate nothing, so this is safe even if main calls one while holding heap data. The worker never reads or writes the main heap floor.

Each thread has its own r15 cursor. The current check compares it with an absolute limit in 8 bytes, followed by a 9-byte conditional trap sequence. The table gives encoded sizes for the check alone, excluding cursor updates.

| Design | Fast path | At the limit |
| --- | --- | --- |
| Private contiguous arena per thread | FS-relative compare with disp32, 9 bytes, plus the same 9-byte trap sequence | Trap on exhaustion. A thread cannot borrow unused space from a neighbour. |
| Atomically reserved chunks | Same 9-byte local limit compare plus a 6-byte near conditional branch to a slow path | Reserve another disjoint range with a checked atomic update. An oversized allocation needs its own contiguous range. |

For future workers that allocate, consider private arenas. Enforce the process heap ceiling when reserving them, account for failed creation, and keep published objects alive after join. Decide the arena sizes and document the resulting limits before enabling allocations in workers. The chunk estimate excludes preparation and recovery. Many emitters already saved the old cursor as the object's address before checking the new cursor. A refill must happen **before** any such address is exposed, or restart the entire allocation with the requested size, alignment and live registers preserved. Merely switching r15 after a failed check gives an invalid object. Audit every allocation site and fixed jump length before changing the check.

## Implementation stages

### A. Start and join a computing worker

Reserve a guarded stack and a separate control block, initialize thread-local storage for both main and worker, and enter a small trampoline using clone3 or clone. Set up the child stack alignment, FS base, private cursor and limit before any generated call. Initialize runtime TLS, deadlines and any required alternate signal stack. Distinguish process roots from per-thread slots. Restrict workers to known noncapturing computations with no shared mutable state. Reject unsupported attributes, callbacks and signal configurations before launch.

Use a kernel-published child TID and clear-on-exit word that outlives the stack. Join loops over that word with a shared futex wait, retrying interruptions, changed values and spurious wakes. A worker exits only its own thread. Fatal traps must terminate the process. Reclaim the stack only once the kernel has cleared the word. Check creation failures, resource cleanup, self-join and duplicate joins against the supported library contract. Return pthread-style error numbers for supported failures.

### B. Transfer captures and results

Define which owned values can cross the boundary. Keep the environment alive until worker completion and publish the result before exit. Join must acquire it before reading and transfer ownership exactly once. Test early exits, failed launches, nested work and results that outlive their producing worker.

### C. Share synchronized state

Check atomic reference counts, last-owner cleanup, mutex ordering and channel storage under contention. Prove each channel slot's size, alignment and stride before admitting a payload. A word reserved for a single Shared box gives no guarantee for an array of slots.

### D. Run the task scheduler

Enable the standard worker pool only after startup, parking, waking, cancellation and shutdown agree with the reference implementation. Exercise idle and oversubscribed pools and repeated teardown.

At each stage use a separate change and compare exit status, stdout and stderr with both reference modes. Repeat under load with timeouts, including immediate worker exit before the parent starts waiting. Record failures, memory use and the supported subset before broadening it.

## Stage A address inventory

This audit covers the current static Linux image before adding thread code. The address ranges below are half open. The writable load segment in `src/x86.cuh` starts at `RtBss` and ends after the declaration slots. Its only other load segment, starting at 0x400000, is read-only executable code, literal data and trap messages. The compiler writes those bytes before execution. The running program cannot use them for scratch space.

### Existing writable addresses

| Address or byte range | Writers and purpose | Stage A rule |
| --- | --- | --- |
| 0x0ffff000–0x0ffff800 | `MemStateSet` in `src/x86_mem.cuh` writes word i at `RtBss + 8*i` using the low eight bits of the index. This includes every slot below. | Keep the page for main. Refuse worker state operations unless redirected to a private block. Reject unknown indices and aliases. |
| Slots 0–3, 4–5, 13–15 and 17 | Arena base, watermark, capacity and drops, heap allocation count and deadline, heap bytes, buffer copies and deadline, active scope. Slot setup initializes 5 and 15 to all ones. | Private to each thread. Initialize both deadlines before entering any runtime code. No budgeted worker or inherited scope in A. |
| Slots 9, 10 and 16 | Startup writes argc, argv and environ, also read by runtime and local time helpers. | Main only. No worker argument, environment or local time operations. |
| Slots 6–8, 11–12 and 18–254 | Unassigned by the state table in `std/rt/mem.blood`. Raw state writes can still reach them. | Main only. Never use a spare state slot as a thread control word. |
| 0x0ffff7f8, slot 255, one word before the thread block | `ErrnoWord` in `src/lower_extern.cuh` receives translated syscall errors and can escape as an address. | Main only. No worker extern calls. The trampoline keeps syscall errors in registers or its own control block. |
| 0x0ffff800–0x0ffffc00 | `MemTlsAddr` exposes the entire thread area. The library uses 512 bytes including flags, buffer caches, cancellation, profiling, job trap code at offset 152 and lock state. | Replace the fixed pointer with private TLS in threaded code. Initialize a fresh zeroed area for each child. Never copy the parent's pointers. |
| 0x0ffffc00–0x10000000 | `MemRootAddr` exposes process state including scheduler, locks, signal tables and latches. | Main only. A worker cannot request the root address or call a service using it. |
| 0x10000000 | Startup saves the kernel stack pointer for arguments and auxiliary vector lookup. | Written before creation. Workers may not traverse the initial stack. |
| 0x10000008 | Startup publishes the main allocation limit. Allocation checks and `MemKeep` read it. | Only main allocates in A. Main reads the unchanged limit here. Worker allocation requires FS-relative limits before it can be enabled. |
| 0x10000010 | `regionPin` writes the floor on constant stores, allocation, address exposure, keep and settle paths. | Main alone uses the floor. Pad region prologues, return relocation and loop rewinds only in the worker call graph. |
| 0x10000018–0x14000000 | Fallback heap if dynamic reservation fails. Generated code and helpers write through r15-derived pointers. | Main only. No child cursor may point here. Refuse a start on the static fallback. |
| 0x14000000 + 8*i for every declaration i | `Slot` in `src/x86.cuh` supplies an address to `StoreInd` for first-use record constants in `src/lower.cuh`. This is a lazy, non-atomic cache. | Main only. Reject any worker path containing a slot access, even if main usually initializes the constant first. |

### Additional writable page in a threaded image

The writable segment extends down one page to 0x0fffe000. Main uses this page as its FS base. Each worker uses its own anonymous control page as FS base. The offsets below follow `Worker` and `Control` in `tools/thread_start.c`.

| Offsets from FS base | Use |
| --- | --- |
| 0x000–0x01f | Limit, initial cursor, self pointer and worker entry. Initialized before calling generated code. |
| 0x020–0x02f | TID, setup error, MXCSR and padding. The kernel publishes and clears the worker TID. Main waits for zero before reading the error and unmapping. |
| 0x030–0x82f | Private state words. Deadlines 5 and 15 start at all ones. |
| 0x830–0xc2f | Private zeroed TLS storage. |
| 0xc30–0xc47 in main only | Main owns the worker handle, mapped heap capacity and entry address. |
| 0xc48–0xc4b in main only | Shared fatal latch at 0x0fffec48. Both threads exchange it atomically using its absolute address. |

Guard pages separate control, stack and alternate stack. The worker cursor and limit both point at the final guard. No payload pages are mapped.

### Storage without fixed addresses

Reject any image that combines thread creation with HeapBudget until counters and deadlines are private. Either max_heap_allocs or max_buffer_copies alone counts. Apply the same exclusion to StepBudget if it uses fixed counters or deadlines. Check application flags even for unused functions. Also record limits on library declarations when parsing std and intersect those IDs with the completed reachability set. The application feature bit alone misses library annotations. A budget in main can instrument even an unannotated worker. Cat, BudgetStrClone, BufOp and ViewArray can charge slots 4 and 14, and budgetFrame writes slots 5 and 15. Checking only explicit state writes or budget entry in the worker misses these paths.

* Error returns use rdx and the operand stack. Error records, text builders, number formatting and output buffers use stack or heap memory. There is no separate fixed text buffer. Deny worker I/O and formatting in A. Fatal trap text is immutable. Use a single atomic winner in a separate shared control mapping to write the diagnostic and terminate the process with `exit_group`. A losing thread must not exit the process before the winner writes. Test simultaneous traps and a parent blocked in join.
* There is no fixed worker stack limit or alternate signal stack in the current emitter. Give each child a guarded mapping, private stack bounds and its own alternate signal stack. Probe downward at page intervals before large frame or dynamic stack adjustments so the stack pointer cannot jump across the guard. Include the trampoline and helper paths in the audit. Keep the mapping until the kernel confirms exit. Measure the reference overflow diagnostic and status before admitting recursion.
* The main thread owns creation and join. Put the kernel TID and clear-on-exit futex word in a separate aligned control block. Use atomic accesses and a shared futex wait with a recheck. Only the kernel clears that word on exit. Keep private heap, TLS and stack mappings disjoint. A worker cannot create a second worker or publish a pointer in A.
* The absolute addresses above cannot constrain arbitrary indirect stores. Walk the final IR from each admitted worker entry through all direct callees, with a visited set. Accept only audited scalar operations, private stack locals, checked direct calls, returns and supported traps. Reject unknown operations, unresolved call targets, raw pointers, external calls, service dispatch, indirect memory writes and unclassified helpers. Check runtime startup separately against this inventory. Reject on analysis limits. A new target or emitter that writes memory needs an inventory update before admission.

### Acceptance checks

Compare all non-threaded verifier and standard-library executables against the same base byte for byte. Measure total time, resolve and signatures on own8192 plus tree-32768 and the small programs in one session. The ceiling is 1.01 times the base, with no extra host synchronization. Check that an unused creator preserves main heap reuse. Repeat normal, early, simultaneous traps and sequential joins with eight processes sharing two CPUs. Run each supported thread test at least 1,000 times under load with a timeout, including early exit, overflow and trap races. Also start and join 1,000 workers sequentially in one process. Before widening the subset, review memory recovery for long-running programs and recheck all newly reachable writes.

## Reference observations before implementation

A Linux x86-64 probe used the live Threads provider with a 128 KiB worker stack. The worker read the count of a shared handle and released its copy. A normal join returned 42 with empty output in both modes. All failure runs below had empty stdout and a backtrace on stderr. Each process had a three-second timeout.

* Five runs per mode recursing to a requested depth of one million with a non-tail call ended by SIGSEGV (signal 11, subprocess status −11). The first line was `blood crash: SIGSEGV (signal 11) addr=<address> (possible stack overflow)`. The dev trace named the recursive function. The release trace printed addresses. Both compressed repeated frames.
* Five runs per mode delayed the worker assertion with a million black-box calls while the parent went directly to join. All exited 101. The first line was `blood trap: assertion_failed in demo:main at main.blood:6`. The dev trace included the spawn wrapper, job runner and thread entry. The release trace had numeric addresses.
* For the race, main waited for the reference count to fall to one and divided by a black-box zero while the worker asserted immediately after release. The other diagnostic was `blood trap: division_by_zero in demo:main at main.blood:12`. All 2,000 runs exited 101. The timing window does not guarantee both faults execute before exit.

| Mode | Division then assertion | Assertion then division | Assertion alone |
| --- | ---: | ---: | ---: |
| dev | 679 | 143 | 178 |
| release | 768 | 76 | 156 |

Addresses vary between runs. A single winning diagnostic cannot reproduce all observed races. The reference results include locations and traces. For the initial implementation, compare worker diagnostics with the generated main program, which omits both. Record this difference when comparing with Blood.

## What stage A can exercise

No public thread-creating path in the current standard library fits A unchanged. Even a capture-free scalar entry goes through `std.sys.Thread.spawn` in `std/sys/thread.blood`. It builds cleanup closures, allocates a generic slot and passes a closure capturing the slot address and entry to `Threads.Live.spawn_raw`. The runtime uses the process root for IDs and pool state. Join builds another cleanup closure and extracts a typed result. These need later stages. The denied provider creates no worker.

The parallel paths in `std.tasks.parallel_for` and `run_workers` use service dispatch, scope state and jobs. The zero-worker and serial shortcuts cannot demonstrate thread creation. Stage A therefore needs a dedicated test wrapper that directly supplies a known computation to the trampoline and joins it. Keep real spawning paths refused until their dependencies are supported. Do not report the wrapper as public thread or task support.

### Trap routing and entry state

The reachability bit selects a common fatal handler for the threaded image only. The final publication step places it after the ordinary image and accounts for its bytes. In threaded images the fixed trap entries dispatch to that handler with the message address and length. Dynamic trap sites stay refused in A. Main and workers share this choice. Keep ordinary headers, inline traps and offsets unchanged from the process-wide exit baseline. Only a successful worker return uses thread-local exit.

The first thread to atomically claim the fatal latch writes one complete diagnostic, retrying interrupted or partial writes, then exits the group with status 101. Losers never write or terminate the process ahead of it. For a single trap use the same text as the current main program. In a race an isolated division diagnostic is a known difference from the reference runs above. Test for exactly one complete line, empty stdout and 101, and report that outcome separately. Guard-page overflow must remain SIGSEGV. A generated main program making one million non-tail recursive calls terminated with signal 11 (subprocess status −11), empty stdout and empty stderr. Use that policy for workers too. Unlike Blood it emits no crash text or backtrace.

A Linux x86-64 clone probe with a separate stack and shared memory observed the parent's MXCSR and x87 control word in all four rounding modes. In hexadecimal the pairs were 1f80/037f, 3f80/077f, 5f80/0b7f and 7f80/0f7f. The direction flag was clear on each entry from a caller with that flag clear. The probe used the system clone wrapper. To avoid depending on wrapper behavior or caller state, explicitly clear DF, initialize x87 and load MXCSR 0x1f80 before calling generated code. Retest those values in the actual trampoline.

### Budget controls

The two `thread_*_budget.blood` refusal fixtures exercise a heap limit and a copy-only limit. Removing the annotation gives the control. Both reference modes returned 42 with empty output in all three cases. Before public thread support, all three are refused at the spawn call. This establishes the existing gap only. Require the unannotated control to run when the public path is available, and test the exclusion directly with the stage A wrapper.

## Stage A arena measurement and limit

Main keeps the full dynamic reservation. A scalar worker needs only the control page, guarded 8 MiB stack, alternate stack and guards. Creation on the static fallback returns EAGAIN. Join releases the entire worker mapping after kernel exit.

The isolated Linux harness in `tests/thread_arena.py` samples the worker with pipes at each boundary. It measures the change in VmSize and the resident set from smaps_rollup against the same idle process before creation. These are worker-only measurements, without a generated main heap. The mapping uses private anonymous pages with MAP_NORESERVE. Besides the payload it reserves 8 MiB for the stack, 64 KiB for the alternate stack and five 4 KiB pages for the control block and guards.

| Payload | Virtual increase, KiB | Idle RSS increase, KiB | After writing 1 MiB | After 8 MiB | After 64 MiB | After writing the last byte | After join |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 MiB | 9,300 | 8 | 1,032 | — | — | 1,032 | 0 |
| 32 MiB | 41,044 | 8 | 1,032 | 8,200 | — | 8,204 | 0 |
| 256 MiB | 270,420 | 8 | 1,032 | 8,200 | 65,544 | 65,548 | 0 |
| 1 GiB | 1,056,852 | 8 | 1,032 | 8,200 | 65,544 | 65,548 | 0 |
| 8 GiB | 8,396,884 | 8 | 1,032 | 8,200 | 65,544 | 65,548 | 0 |

Each write touched one byte per page of the specified prefix. The last-byte check touches the far end without filling the intervening range. Resident deltas in the last five columns are in KiB. An 8 GiB arena showed the same physical cost as 256 MiB at equal use. This does not guarantee that all pages can be committed under memory pressure. Only this measurement harness requests payload pages.


### Storage reuse with an unused creator

Run `python3 tests/thread_gap.py` under the GPU check launcher. The reference program in `tests/thread_gaps/unused_spawn.blood` returns 42 in both Blood modes. It never calls the spawning function. The generated test replaces only that function with the private wrapper.

With a 160 MiB address-space limit, the dynamic reservation is 64 MiB. With or without the unused creator, both 5,000 and 10,000 calls allocating a temporary 1,024-word array must return 42. The longer case allocates more than 64 MiB in total and requires reuse. Only the generated executable runs under these limits.
