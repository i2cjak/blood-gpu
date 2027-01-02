# CUDA resource regression check

Run `make resources` from the checkout. It compiles the three translation units
in parallel with the normal flags plus `--ptxas-options=-v`. It needs no GPU
and leaves production objects alone. See `build/resources.json` for the
wall time, kernel metrics and failures. Raw logs are in
`build/front.ptxas.log`, `build/compiler.ptxas.log` and
`build/deriver.ptxas.log`.
The JSON triples are stack frame, spill stores and spill loads, in bytes.

The reference is CUDA 13.2 targeting sm_120. Each limit is the last accepted
measurement, or an older one that is still kept. The check fails
on a missing or new project kernel, static shared memory growth, frame
or spill growth in an entry or helper, a lower register-limited warp
ceiling, or growth by more than one register allocation unit (8 registers
per thread). Smaller register changes appear as signed deltas. CUB
kernels remain in the raw logs. Compare the resource report with the
runtime gate before accepting new budgets in `bench/resources.py`.
Check launch dimensions there when changing a kernel launch.
A kernel's own spills are refused unless it has an `entry` row there, as
`classify` does.

The ceiling models 4 partitions of 16,384 registers, allocated in units of
256 per warp, with up to 24 blocks and 48 warps per SM. It assumes the
packed launch for stages with variable block size. For the reference,
parse and resolve reach at most 32 warps, own 16 and signatures 12. Small
programs using one thread per block can have at most 24 resident warps
and only one active lane per warp. Actual occupancy also depends on grid
size and shared memory. Static spills give no measure of runtime traffic,
and recursive calls can consume many frames. Use CUDA event timings
and deep-input tests to check the effect of a change.

## Warp allocation experiment

For packages with up to 1,280 declarations the driver already reserves
one warp per declaration in the middle stages. The allocator can use all
32 lanes to count IR references and select the four highest-weight locals.
Each group of lanes referencing the same local elects one writer. A warp
barrier makes its update visible before groups change. Backward jumps
add the same weight over the same half-open intervals as the scalar path.
The second reduction picks the lowest index among tied candidates.
Larger packages retain packed scalar allocation.

Measured against bf0b9e5 with CUDA 13.2 on RTX 5080 under the exclusive
GPU lock. Each cell gives two runs in ms, ordered scalar, warp, warp,
scalar across each workload. Each run uses 15 resident samples after
warmup. Device totals sum per-stage medians from bench/run.py.

| Workload | Scalar allocation | Warp allocation | Scalar device total | Warp device total |
|---|---|---|---|---|
| tests/large.blood | .3379 / .3379 | .0266 / .0266 | 3.5323 / 3.5074 | 3.1395 / 3.2263 |
| 200 locals, return last | .1577 / .1577 | .0143 / .0143 | 1.4773 / 1.4965 | 1.2750 / 1.2585 |
| rich-1024 | .0475 / .0512 | .0082 / .0082 | 1.4308 / 1.4335 | 1.4942 / 1.3825 |
| tree-1024-32f | .0041 / .0038 | .0037 / .0041 | .2047 / .2038 | .2196 / .2075 |

Both single-function tests improved overall. The rich workload had
mixed totals and both small-tree totals increased despite similar
allocation times. The two binaries agreed on acceptance and generated
identical ELF bytes for accepted inputs across the 69 baseline cases.
The new kernel uses 30 registers with no static frame or spills.

## Resident stack check

Run `bench/gpu.sh check python3 tests/stack.py --gpu build/blood-gpu` after
building the compiler. The test drives one server through both dispatch
modes and runs each emitted executable. The baseline must handle 38 nested
parentheses or calls, 19 nested conditional expressions, 62 left-associated
additions, and a mix of 18 conditionals with 26 additions. Those shapes
exercise the current 40-level parser and 64-level lowering limits. The
six required expressions (including a simple recovery probe) return 7 in
both Blood 0.0.26 modes.

The next level and a depth of 256 may return a clean nesting diagnostic
without an ELF or compile and execute correctly. This permits future
increases in supported depth. These deeper probes test robustness, not
upstream rejection parity. A missing reply, CUDA error, timeout, unexpected
diagnostic, bad exit or missing output fails the check. Each dispatch mode
ends with a simple valid request to test recovery.
