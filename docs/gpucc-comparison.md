# `blood-gpu` vs `ref/gpucc` & Upstream `blood` on RTX 5080 (`sm_120`)

This document compares our GPU-resident Blood subset compiler (`build/blood-gpu` @ `7aacbb6`) against:
1. Upstream CPU Blood (`blood 0.0.26`, `.local/blood --dev` and default LLVM backend), and
2. The reference GPU C compiler (`ref/gpucc` @ `15c7fcf6`, built for `sm_120` as `build/gpucc-fast`).

All measurements below were collected on the local **NVIDIA GeForce RTX 5080 (Blackwell, `sm_120`, 16 GiB VRAM)** using CUDA 13.2 (`.local/sdk/nvidia/cu13/bin/nvcc`).

---

## 1. Architectural Comparison: `blood-gpu` vs `ref/gpucc`

| Stage / Dimension | `ref/gpucc` (Arch D, C99) | `blood-gpu` (Blackwell `sm_120`, Blood subset) |
|---|---|---|
| **Frontend Lexer** | Per-chunk DFA transformation + CUB scan (`gpu_lexer.cuh`) | Per-byte 8-state nibble composition (`Code/Comment/String/Escape/Expr/Inner/InnerEscape/Character`) + CUB `ExclusiveScan` (`src/front.cu`) |
| **Delimiter Matching** | Prefix-sum depth + radix sort + mate linking (`gpu_struct_index.cuh`) | Prefix-sum depth + CUB `DeviceRadixSort::SortPairs` + parallel `linkPairs` (`src/front.cu`), including string interpolation `${...}` holes |
| **Declaration / Item Discovery** | GPU decl pass + sort (`Decl` + `Sort` dominate single-TU latency: ~80–135 ms at 4K–8K fns) | Parallel depth-0 keyword flag compaction (`heads`) + per-item worker (`items<<<blocks, 64>>>`, ~0.016 ms at 8,192 fns) |
| **Symbol Resolution** | Multi-pass C symbol/type tables (`TuEnv`, PCH memo) | O(1) GPU device open-addressing hash table (`src/symbols.cuh`) with atomic insert & source-order duplicate detection |
| **Parallelism Model** | Warp-cooperative IR/lowering + work stealing across and within large functions (`gpu_ir.cuh`) | Data-parallel across bytes/tokens in the frontend, then **one GPU thread per function** (1 function per warp up to 1,280 items, 64 per block above that). Parallel *across* functions, not *inside* a single monolithic function (e.g. a 400-statement single function takes ~3.4 ms) |
| **Storage Allocation** | Fixed/pooled arena slabs per TU wave | Dynamic per-function node/op arena sized via prefix sum over body token spans (`src/arena.cuh`, `allot` kernel); unbounded item count (this revision had a 4 MiB source cap; it is 128 MiB now) |
| **Codegen & Binary Output** | Emits relocatable `.o` (`gpu_elf.cuh`), requires host `gcc`/`ld` to link executable | Two-pass in-place emission (measure + direct write into ELF with displacements resolved), emitting a standalone Linux x86-64 **`ET_EXEC` ELF** in GPU VRAM with zero host linker |
| **Runtime Safety** | C99 UB semantics (no bounds/overflow traps) | Shared x86-64 trap stubs emitting `blood trap: integer_overflow`, `bounds_check`, `division_by_zero`, `heap_exhaustion` (exit `101`), matching CPU `blood` |
| **Daemon / Resident Mode** | `--daemon` over Unix socket + `--client` | `--server` over stdin/stdout reusing persistent device buffers (optional `--profile` JSON stage timings) |

---

## 2. Interleaved RTX 5080 (`sm_120`) Benchmarks (`7aacbb6`) — NOISY HOST / PROVISIONAL

> **Host-load disclosure (NOISY / PROVISIONAL):** The benchmark script waited for 1-minute load average `< 4.0` before starting, but other jobs on the host kept `load1` between **26.5 and 43.4** throughout all 10 interleaved rounds (`quiet = False`). Under heavy CPU contention, CPU `blood --dev` slows down far more than GPU kernels, which would artificially inflate speedup ratios. **CPU speedup ratios are omitted from the noisy tables below**, and both **minimum** (closest to idle) and **median** across 10 interleaved rounds are reported. Every emitted `blood-gpu` binary was executed and verified to match CPU `blood`'s exit code.
>
> From earlier, quieter runs on this machine (unrecorded load, before external `rustc`/`ffmpeg` load spiked), the most defensible provisional like-for-like figures at 8,192 functions were **~4× fresh-vs-fresh** (~310 ms cold `blood-gpu` vs ~1,285 ms fresh CPU `blood --dev`) and **~17× warm-vs-warm** (~1.30 ms warm `blood-gpu` full recompile vs ~21.5 ms warm CPU `blood --dev` incremental cache hit on unchanged source).

### 10-Round Interleaved `blood-gpu` vs CPU `blood --dev` (`7aacbb6`, `min / median` in ms)

| Workload | Fns | Files | `load1` (min–max) | `blood-gpu` warm wall (min / med ms) | `blood-gpu` GPU device (min / med ms) | `blood-gpu` cold process (min / med ms) | CPU `blood --dev` warm cache hit (min / med ms) | CPU `blood --dev` fresh (min / med ms) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `tree-1024-32f` | 1,024 | 32 | 29.1–40.3 | 1.858 / 2.536 | **0.490 / 0.610** | 216.7 / 261.0 | 66.3 / 96.8 | 995.6 / 1,419.7 |
| `rich-1024` | 1,060 | 34 | 40.3–43.4 | 4.313 / 5.081 | **1.577 / 1.634** | 201.9 / 233.8 | 45.1 / 62.9 | 1,190.1 / 1,359.5 |
| `tree-8192-32f` | 8,192 | 32 | 33.1–40.9 | 2.780 / 3.613 | **0.455 / 0.535** | 210.2 / 237.4 | 45.1 / 63.7 | 2,614.1 / 3,202.0 |
| `tree-32768-32f` | 32,768 | 32 | 26.5–36.2 | 4.460 / 8.364 | **0.731 / 0.862** | 192.2 / 201.3 | 43.6 / 58.1 | 6,908.4 / 8,134.0 |

*Note: Even under `load1` 26–43, `blood-gpu` GPU device compute stays **0.455 ms** (min) at 8,192 functions and **0.731 ms** (min) at 32,768 functions (`1.45 MB` source -> `1.95 MB` standalone ELF).*

---

## 3. `ref/gpucc` (`build/gpucc-fast`) Latency Reference on RTX 5080 (`sm_120`, `7aacbb6`)

> **Scope & fairness caveat:** This table is a GPU-compiler latency reference point, **not** a like-for-like feature-parity comparison. `blood-gpu` compiles a bounded Blood subset (no C preprocessor, no headers, no ownership/borrow checker, direct `ET_EXEC` output), whereas `ref/gpucc` is a much fuller C99 compiler with preprocessing, headers, full C99 semantics, and relocatable `.o` output (excluding host `ld` link time). Collected at `load1 ≈ 32` (noisy host; CPU speedup ratios omitted).

Workload: single-file balanced call-tree of `N` distinct reachable `u64` functions in Blood (`unit0.blood`) vs equivalent single-TU C99 (`tree.c`).

| Functions | `blood-gpu` resident wall (ms) | `blood-gpu` GPU device (ms) | `blood-gpu` host `read+write` (ms) | `blood-gpu` cold (ms) | `gpucc-fast` daemon `-c` (ms) | `gpucc-fast` cold `-c` (ms) |
|---:|---:|---:|---:|---:|---:|---:|
| **128** | 0.215 | 0.179 | 0.121 | 176.8 | 12.12 | 382.9 |
| **1,024** | 0.446 | 0.188 | 0.087 | 176.5 | 59.37 | 383.8 |
| **4,096** | 0.672 | 0.308 | 0.357 | 186.4 | 120.46 | 805.6 |
| **8,192** | 0.992 | 0.340 | 0.465 | 201.7 | 69.19 | 566.2 |

### Per-Stage Breakdown at 8,192 Functions (`345.9 KB` Blood vs `627.5 KB` C99)

- **`blood-gpu --profile --server` (median of 15 resident runs, `7aacbb6`):**
  - **Host phases (`ms`):** `read=0.1915` | `upload=0.0584` | `compile=0.3710` | `download=0.1110` | `write=0.2730`
  - **GPU device kernels (`ms`, sum = `0.3396 ms`):**
    `lex=0.0395` | `classify=0.0102` | `compact=0.0102` | `sort=0.0412` | `pairs=0.0041` | `heads=0.0123` | `items=0.0164` | `allot=0.0747` | `signatures=0.0102` | `parse=0.0307` | `resolve=0.0307` | `allocate=0.0061` | `generate=0.0123` | `layout=0.0246` | `publish=0.0164`
- **`ref/gpucc` (`build/gpucc-fast --profile -c`, 8,192 functions, `204,799` tokens, `640.0 KB` code):**
  `HostVFS+H2D=0.50ms | PP=8.53ms | DFA=0.01ms | Tok=0.37ms | Idx=0.41ms | Decl=54.55ms | Sort=56.03ms | ParseIR=3.88ms | OptRA=2.37ms | Lower=1.20ms | ELF=3.29ms | D2H=0.98ms | Disk=0.81ms` (`GPU_Total=130.64ms | Wall_Total=291.77ms`)

---

## 4. Blood Language Coverage & Upstream Examples Audit

### Extended Differential Corpus (`tests/corpus/`, 23/23 passing against BOTH `.local/blood --dev` AND `.local/blood` LLVM)
- **Self-hosted compiler slices:** `lexer_slice.blood` (ASCII Blood tokenizer), `vm_eval.blood` (stack bytecode VM), `generic_match_compiler.blood` (generic functions + exhaustive enum `match` + `break`/`continue`), `ast_eval_payloads.blood` (typed IR evaluator with payload enums, arrays/slices of enums & structs, contextual `.Variant(...)`, and scoped `match` bindings), `multi_compiler/` (3-file package: `tokens.blood`, `eval.blood`, `main.blood`).
- **Effects & services:** `service_pipeline.blood` (multiple layers, nested `provide`, indirect service calls, `needs`/`fails`).
- **Algorithms & stress:** `algorithms.blood` (primes, mod-pow, binary search, Collatz), `recursion_ackermann.blood` (mutual recursion, Ackermann, 8-arg spill stress), `struct_enum_fsm.blood`, `edge_arithmetic.blood`, `strings_formatting.blood`.
- **Runtime trap parity (exit `101` + stderr trap category):** `bounds_oob` (`bounds_check`), `div_zero_u64` / `div_zero_i64` (`division_by_zero`), `i64_min_div_neg1` / `i64_mul_overflow` / `u8_underflow` (`integer_overflow`).
- **Negative / reject parity:** `duplicate_fn`, `bad_enum`, `missing_main`, `wrong_arity`, `unterminated_str`, `immutable_param`.

### Upstream `ref/blood/skills/blood/examples/` Gap Summary
- **Compiles & matches identically today:** `hello.blood` (stdout + exit code `0`).
- **Remaining upstream features not yet in the GPU subset** (observed in `tour.blood`, `smoke.blood`, `top3.blood`, `memfs.blood`, `byte_keys.blood`, `par_bytes_tests.blood`):
  - Generic heap collections & stdlib (`Vec<T>`, `Map<K, V>`, `Option<T>`, `std.bytes`, `std.text`, `std.num`, `std.tasks.par_map`)
  - Ownership/move/borrow checker (`own/check.blood`), `defer`, closures (`{ a, b => ... }`), and `@derive(...)`
  - Rich error handling (`try { ... } catch { ... }`, `??` coalesce, user-defined failure types beyond `std.sys.IoError`)
  - Slice sub-ranges with bounds (`xs[a..b]`) and `b"..."` byte literals
  - Host services beyond `std.sys.Stdio.write_out` (`std.sys.Fs`, `MemFs`, `Clock`, `Env`, `Process`)
  - Checking `test` bodies (currently skipped after header validation)
