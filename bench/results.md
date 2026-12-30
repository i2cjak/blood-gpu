# Blood GPU Compiler — RTX 5080 Benchmarks

- **GPU**: NVIDIA GeForce RTX 5080, 12.0, 16303 MiB, 595.112.07
- **CPU**: AMD Ryzen 9 9950X3D 16-Core Processor
- **Oracle**: `blood 0.0.26 (#9278c48e, store vintage #33f2e756)`
- **Commit**: `8cf6d66` (host loadavg at start: `70.08, 54.75, 39.21`)

## 1. End-to-End Compilation Time & Throughput

> **Parallelism model**: `blood-gpu` is data-parallel across bytes/tokens in the frontend (DFA scan, classification, delimiter radix sort, parallel item discovery) and parallel across functions/declarations in the middle-end and x86-64 ELF backend (1 function per warp up to 1,280 items, 64 per block above that; two-pass measured in-place ELF emission with no intermediate code buffer). Single monolithic functions (e.g., `large-1fn`, 400 statements in one body) execute on one GPU thread and are not intra-function parallel.
>
> **Noisy run, no speedup ratios**: other jobs held the host at a load of about 70 on 32 threads when this run started. CPU Blood took 3538.5 ms fresh on `tree-8192-32f`, against 1285 ms in an earlier run of the same binary, so CPU/GPU ratios from this table would be inflated. The provisional figures from that earlier run are about 4x fresh vs fresh and about 17x warm vs warm at 8,192 functions. `docs/gpucc-comparison.md` has the interleaved 10-round timings.
>
> **Columns**: CPU Fresh starts with an empty store and GPU Cold includes process startup. CPU Cached is a cache hit on unchanged source, while GPU Resident recompiles everything on each request.

| Workload | Kind | Files | Funcs | LOC | Bytes | CPU `--dev` Fresh | CPU `--dev` Cached | CPU `--release` | GPU Cold | **GPU Resident** | Device GPU | Host I/O (R+W) | Throughput (LOC/s) |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `corpus/multi_compiler` | corpus | 3 | 14 | 62 | 1,648 | 921.0 ms | 42.7 ms | — | 232.0 ms | **0.584 ms** | 0.388 ms | 0.119 ms | 106,164 |
| `corpus/ast_eval_payloads` | corpus | 1 | 9 | 85 | 2,148 | 886.2 ms | 59.9 ms | — | 238.9 ms | **0.942 ms** | 0.652 ms | 0.107 ms | 90,233 |
| `corpus/vm_eval` | corpus | 1 | 12 | 77 | 2,189 | 1049.3 ms | 50.3 ms | — | 227.5 ms | **1.252 ms** | 0.779 ms | 0.060 ms | 61,501 |
| `corpus/lexer_slice` | corpus | 1 | 10 | 88 | 2,111 | 753.7 ms | 53.7 ms | — | 243.0 ms | **0.765 ms** | 0.555 ms | 0.087 ms | 115,032 |
| `corpus/algorithms` | corpus | 1 | 10 | 65 | 1,530 | 920.3 ms | 69.1 ms | — | 240.1 ms | **0.960 ms** | 0.313 ms | 0.146 ms | 67,708 |
| `large-1fn` | monolith | 1 | 1 | 405 | 4,524 | 1112.5 ms | 81.3 ms | — | 267.1 ms | **4.970 ms** | 3.535 ms | 0.142 ms | 81,488 |
| `rich-32` | rich | 6 | 40 | 505 | 15,015 | 952.1 ms | 92.4 ms | — | 268.1 ms | **1.000 ms** | 0.435 ms | 0.231 ms | 505,000 |
| `rich-256` | rich | 18 | 276 | 3,889 | 115,315 | 1144.9 ms | 58.2 ms | — | 238.0 ms | **1.456 ms** | 0.794 ms | 0.369 ms | 2,671,016 |
| `rich-1024` | rich | 34 | 1060 | 15,441 | 457,803 | 1480.5 ms | 61.6 ms | — | 265.9 ms | **2.866 ms** | 1.484 ms | 0.947 ms | 5,387,648 |
| `tree-2-1f` | tree | 1 | 2 | 2 | 77 | 720.3 ms | 51.4 ms | — | 227.7 ms | **0.352 ms** | 0.172 ms | 0.107 ms | 5,681 |
| `tree-128-1f` | tree | 1 | 128 | 128 | 4,871 | 713.2 ms | 42.3 ms | — | 211.1 ms | **0.251 ms** | 0.210 ms | 0.124 ms | 509,960 |
| `tree-1024-1f` | tree | 1 | 1024 | 1,024 | 40,819 | 781.7 ms | 27.1 ms | — | 227.4 ms | **0.548 ms** | 0.303 ms | 1.421 ms | 1,868,613 |
| `tree-1024-16f` | tree | 16 | 1024 | 1,024 | 40,819 | 1193.3 ms | 51.0 ms | — | 250.8 ms | **0.617 ms** | 0.290 ms | 0.363 ms | 1,659,643 |
| `tree-4096-32f` | tree | 32 | 4096 | 4,096 | 171,867 | 2103.6 ms | 63.8 ms | — | 235.6 ms | **1.255 ms** | 0.312 ms | 0.415 ms | 3,263,745 |
| `tree-8192-32f` | tree | 32 | 8192 | 8,192 | 345,947 | 3538.5 ms | 57.9 ms | — | 238.4 ms | **1.586 ms** | 0.410 ms | 1.030 ms | 5,165,195 |
| `tree-16384-32f` | tree | 32 | 16384 | 16,384 | 713,259 | 6466.7 ms | 60.6 ms | — | 262.9 ms | **2.708 ms** | 0.497 ms | 2.750 ms | 6,050,221 |
| `tree-32768-32f` | tree | 32 | 32768 | 32,768 | 1,452,347 | 8264.0 ms | 40.6 ms | — | 217.4 ms | **5.892 ms** | 0.769 ms | 3.004 ms | 5,561,439 |

## 2. Host vs Device Breakdown (Resident Median, ms)

| Workload | Host Read | Host Upload | GPU Compile (Device) | Host Download | Host Write | **Host Total** | Device Share |
|---|---:|---:|---:|---:|---:|---:|---:|
| `corpus/multi_compiler` | 0.015 | 0.041 | **0.388** | 0.008 | 0.103 | **0.648** | 59.9% |
| `corpus/ast_eval_payloads` | 0.010 | 0.046 | **0.652** | 0.006 | 0.098 | **0.881** | 74.1% |
| `corpus/vm_eval` | 0.004 | 0.040 | **0.779** | 0.006 | 0.055 | **0.951** | 82.0% |
| `corpus/lexer_slice` | 0.006 | 0.042 | **0.555** | 0.007 | 0.081 | **0.761** | 72.9% |
| `corpus/algorithms` | 0.010 | 0.044 | **0.313** | 0.008 | 0.137 | **0.583** | 53.7% |
| `large-1fn` | 0.013 | 0.046 | **3.535** | 0.019 | 0.128 | **3.831** | 92.3% |
| `rich-32` | 0.034 | 0.047 | **0.435** | 0.020 | 0.197 | **0.849** | 51.2% |
| `rich-256` | 0.135 | 0.056 | **0.794** | 0.080 | 0.234 | **1.328** | 59.8% |
| `rich-1024` | 0.443 | 0.084 | **1.484** | 0.257 | 0.504 | **2.808** | 52.8% |
| `tree-2-1f` | 0.009 | 0.045 | **0.172** | 0.006 | 0.098 | **0.397** | 43.2% |
| `tree-128-1f` | 0.015 | 0.044 | **0.210** | 0.009 | 0.109 | **0.454** | 46.4% |
| `tree-1024-1f` | 0.058 | 0.072 | **0.303** | 0.039 | 1.363 | **1.946** | 15.6% |
| `tree-1024-16f` | 0.095 | 0.053 | **0.290** | 0.032 | 0.268 | **0.798** | 36.4% |
| `tree-4096-32f` | 0.226 | 0.056 | **0.312** | 0.103 | 0.189 | **0.918** | 34.0% |
| `tree-8192-32f` | 0.521 | 0.091 | **0.410** | 0.214 | 0.508 | **1.790** | 22.9% |
| `tree-16384-32f` | 1.511 | 0.190 | **0.497** | 0.530 | 1.239 | **4.069** | 12.2% |
| `tree-32768-32f` | 1.745 | 0.191 | **0.769** | 0.420 | 1.259 | **4.448** | 17.3% |

## 3. Per-Stage CUDA Kernel Breakdown (Resident Median, ms)

| Workload | lex | classify | compact | sort | pairs | heads | items | allot | signatures | parse | resolve | allocate | generate | layout | publish | **Device Total** |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `corpus/multi_compiler` | 0.007 | 0.008 | 0.010 | 0.013 | 0.004 | 0.007 | 0.010 | 0.075 | 0.008 | 0.123 | 0.084 | 0.021 | 0.006 | 0.004 | 0.008 | **0.388** |
| `corpus/ast_eval_payloads` | 0.008 | 0.006 | 0.008 | 0.012 | 0.004 | 0.006 | 0.012 | 0.071 | 0.012 | 0.240 | 0.201 | 0.049 | 0.008 | 0.004 | 0.010 | **0.652** |
| `corpus/vm_eval` | 0.008 | 0.006 | 0.006 | 0.012 | 0.004 | 0.006 | 0.012 | 0.071 | 0.010 | 0.313 | 0.258 | 0.049 | 0.008 | 0.004 | 0.010 | **0.779** |
| `corpus/lexer_slice` | 0.007 | 0.006 | 0.012 | 0.012 | 0.004 | 0.006 | 0.010 | 0.077 | 0.010 | 0.172 | 0.182 | 0.035 | 0.008 | 0.004 | 0.008 | **0.555** |
| `corpus/algorithms` | 0.007 | 0.006 | 0.010 | 0.012 | 0.004 | 0.006 | 0.012 | 0.071 | 0.008 | 0.080 | 0.066 | 0.014 | 0.006 | 0.004 | 0.006 | **0.313** |
| `large-1fn` | 0.007 | 0.006 | 0.006 | 0.014 | 0.004 | 0.008 | 0.006 | 0.075 | 0.006 | 1.098 | 1.873 | 0.336 | 0.045 | 0.004 | 0.047 | **3.535** |
| `rich-32` | 0.008 | 0.008 | 0.008 | 0.044 | 0.004 | 0.008 | 0.014 | 0.074 | 0.010 | 0.119 | 0.098 | 0.021 | 0.006 | 0.004 | 0.008 | **0.435** |
| `rich-256` | 0.053 | 0.008 | 0.008 | 0.040 | 0.004 | 0.010 | 0.016 | 0.075 | 0.010 | 0.283 | 0.244 | 0.025 | 0.006 | 0.004 | 0.008 | **0.794** |
| `rich-1024` | 0.044 | 0.012 | 0.012 | 0.044 | 0.004 | 0.012 | 0.016 | 0.076 | 0.010 | 0.590 | 0.576 | 0.047 | 0.012 | 0.006 | 0.021 | **1.484** |
| `tree-2-1f` | 0.006 | 0.006 | 0.006 | 0.014 | 0.004 | 0.007 | 0.008 | 0.070 | 0.006 | 0.014 | 0.012 | 0.004 | 0.004 | 0.004 | 0.004 | **0.172** |
| `tree-128-1f` | 0.008 | 0.006 | 0.006 | 0.044 | 0.004 | 0.008 | 0.010 | 0.071 | 0.006 | 0.016 | 0.014 | 0.004 | 0.004 | 0.004 | 0.004 | **0.210** |
| `tree-1024-1f` | 0.025 | 0.008 | 0.008 | 0.094 | 0.004 | 0.008 | 0.012 | 0.072 | 0.008 | 0.021 | 0.022 | 0.004 | 0.004 | 0.006 | 0.006 | **0.303** |
| `tree-1024-16f` | 0.008 | 0.008 | 0.008 | 0.096 | 0.004 | 0.010 | 0.012 | 0.072 | 0.008 | 0.021 | 0.022 | 0.004 | 0.004 | 0.006 | 0.006 | **0.290** |
| `tree-4096-32f` | 0.043 | 0.010 | 0.008 | 0.042 | 0.004 | 0.010 | 0.012 | 0.074 | 0.010 | 0.029 | 0.033 | 0.004 | 0.008 | 0.014 | 0.010 | **0.312** |
| `tree-8192-32f` | 0.046 | 0.010 | 0.010 | 0.093 | 0.004 | 0.012 | 0.016 | 0.075 | 0.010 | 0.035 | 0.039 | 0.006 | 0.012 | 0.025 | 0.016 | **0.410** |
| `tree-16384-32f` | 0.075 | 0.016 | 0.014 | 0.048 | 0.006 | 0.018 | 0.027 | 0.082 | 0.012 | 0.045 | 0.051 | 0.006 | 0.022 | 0.045 | 0.029 | **0.497** |
| `tree-32768-32f` | 0.060 | 0.022 | 0.023 | 0.072 | 0.010 | 0.033 | 0.047 | 0.084 | 0.021 | 0.080 | 0.117 | 0.010 | 0.041 | 0.092 | 0.055 | **0.769** |

## 4. Emitted Linux x86-64 ELF Size & Execution Time

| Workload | `blood-gpu` ELF | `blood --dev` ELF | `blood-gpu` Exec | `blood --dev` Exec | Exit Code |
|---|---:|---:|---:|---:|---:|
| `corpus/multi_compiler` | 3,294 B | 1,109,376 B | 0.369 ms | 0.563 ms | 42 |
| `corpus/ast_eval_payloads` | 3,501 B | 1,127,176 B | 0.383 ms | 0.617 ms | 42 |
| `corpus/vm_eval` | 2,810 B | 1,122,960 B | 0.362 ms | 0.737 ms | 42 |
| `corpus/lexer_slice` | 4,371 B | 1,118,520 B | 0.312 ms | 0.423 ms | 61 |
| `corpus/algorithms` | 3,181 B | 1,118,592 B | 0.198 ms | 2.855 ms | 41 |
| `large-1fn` | 11,771 B | 968,344 B | 0.275 ms | 1.642 ms | 197 |
| `rich-32` | 26,828 B | 1,014,008 B | 0.480 ms | 0.765 ms | 136 |
| `rich-256` | 205,790 B | 1,338,520 B | 0.367 ms | 0.506 ms | 33 |
| `rich-1024` | 816,198 B | 2,434,976 B | 1.457 ms | 1.505 ms | 206 |
| `tree-2-1f` | 614 B | 964,512 B | 0.542 ms | 2.299 ms | 8 |
| `tree-128-1f` | 7,922 B | 1,013,688 B | 0.159 ms | 0.375 ms | 34 |
| `tree-1024-1f` | 61,426 B | 1,345,552 B | 0.233 ms | 0.805 ms | 215 |
| `tree-1024-16f` | 61,426 B | 1,345,552 B | 0.442 ms | 0.881 ms | 215 |
| `tree-4096-32f` | 244,210 B | 2,488,272 B | 0.309 ms | 0.962 ms | 150 |
| `tree-8192-32f` | 487,922 B | 4,018,840 B | 0.746 ms | 2.192 ms | 80 |
| `tree-16384-32f` | 975,346 B | 7,086,544 B | 0.507 ms | 0.703 ms | 33 |
| `tree-32768-32f` | 1,950,194 B | 13,226,520 B | 0.894 ms | 0.947 ms | 60 |
