# Early results on the RTX 5080

These are the first recorded results, kept for reference. Later work replaced the slow name lookup they describe, so the timings no longer apply. See [bench/results.md](bench/results.md) and the [README](README.md) for newer ones.

The measured snapshot is **bc32a4a**, a revision from before the public history. Its test corpus was smaller than the current one. The approach and scope are in [DESIGN.md](DESIGN.md). This is a subset compiler and must not be used as a Blood safety checker.

## How it was run

Start in the checkout root on Linux x86-64 with an NVIDIA driver supporting CUDA 13.2, GCC, make, git, curl, Python 3 and uv. The setup script verifies the pinned Blood archive and only installs missing tools under this checkout.

```sh
./local-setup.sh
source env.sh
make -j2
build/blood-gpu build/hello-blood ref/blood/skills/blood/examples/hello.blood
build/hello-blood
build/blood-gpu build/fib tests/multi/main.blood tests/multi/math.blood
build/fib    # prints fib(10) = 55 and exits 55
make test
python3 tests/corpus/run_corpus.py
make bench
```

A long-running client can pipe lines into `build/blood-gpu --server`. For example, `printf 'build/fib\ttests/multi/main.blood\ttests/multi/math.blood\n' | build/blood-gpu --server` prints 0 for successful compilation. The CLI argument order is output first. The CPU oracle and the GPU compiler are separate processes. The latter only needs CUDA and its input files.

## Correctness

* [Primary log](measurements/golden.log) covers 23 runnable programs including the unchanged upstream skills/blood/examples/hello.blood and 10 negative inputs.
* [Extended corpus log](measurements/corpus.log) covers 16 runnable programs and 6 negative inputs. These include a byte classifier, VM, multi-file program, arithmetic edge cases, recursive calls, and six trap cases.
* Combined, 39 native programs agreed with Blood 0.0.26 on stdout and exit status. Both compilers rejected all 16 negative fixtures. This tests the chosen fixtures, not every program in the language. The harness does not require identical diagnostic wording. The extended suite checks trap categories.
* The generated upstream example printed `hello, world` with a newline and exited 0. readelf reported ET_EXEC with an RX file image, zero-initialized RW memory and a non-executable stack.

## Compile performance

Median wall milliseconds, using [all raw samples](measurements/rtx5080.json) recorded on an AMD Ryzen 9 9950X3D and a 16 GB NVIDIA GeForce RTX 5080, sm_120, driver 595.112.07. Built with local nvcc 13.2.86. This was a shared desktop with other development jobs, without fixed clocks or exclusive access. Variability across rows includes contention. In particular the two 1024-function rows are not evidence of a multi-file speedup.

| Functions | Files | Source bytes | Blood fresh DB | Blood repeat | GPU cold | GPU resident |
|---:|---:|---:|---:|---:|---:|---:|
| 2 | 1 | 77 | 345.104 | 18.371 | 132.259 | 0.223 |
| 128 | 1 | 4,871 | 355.236 | 16.920 | 140.604 | 0.588 |
| 1,024 | 1 | 40,819 | 494.870 | 20.280 | 147.744 | 13.486 |
| 1,024 | 16 | 40,819 | 528.019 | 19.625 | 132.472 | 2.341 |
| 4,096 | 32 | 171,867 | 803.084 | 20.740 | 226.129 | 55.844 |

The synthetic workload in verify.py is a reachable binary call tree with distinct leaves split round-robin across files. Each source line defines one function. The harness compares both outputs and also checks the exit code against the sum of leaf values modulo 251. It excludes program execution and source generation from timers.

* Blood runs `build --dev` in a fresh CLI process each time. Fresh uses three new --db stores. Repeat uses five unchanged builds on the last store. Both can use installed standard library and OS caches.
* GPU cold runs three new processes per workload including context setup and teardown. Resident starts a separate server for each size, primes once and times 15 complete requests, including pipe, source reads, transfers, recompilation and output publication. It has no result cache. Cold and resident runs are serialized to avoid doubling GPU stack reservations.
* At 4096 functions, the resident rebuild took 55.844 ms and a cached unchanged upstream build took 20.740 ms. The full CPU compiler performs substantially more analysis. These timings cannot establish a general GPU speedup for Blood.

### Where compilation time went

A separate [CUDA event profile](measurements/stages.json) used the same 4096-function, 32-file workload via `--profile --server`. One priming request precedes seven measured requests. Median time in type resolution and lowering was 99.080 ms, with signature processing at 4.442 ms. The parallel declaration kernel took 0.012 ms. Both slow phases scan the declaration table for each name. A device name index is the next optimization to test. These are separate runs on a shared GPU. In the uninstrumented wall run, the 15 resident samples ranged from 52.546 to 107.921 ms. The profiled times cannot be added to reconstruct that median.

## Independent gpucc check

The reference is a C compiler. It provides a pipeline sanity check on this GPU. The ordinary optimized build of arch_d.cu was still compiling after nine minutes and was stopped after the following alternative succeeded. The other three objects came from the stock Makefile. Run from the root with env.sh sourced.

```sh
make -C ref/gpucc -j3 build/frontend.o build/arch_abc.o build/main.o
nvcc -O3 -Ofc=max -Xcompiler -O3,-mavx2 --ptxas-options=-O0 -arch=sm_120 -std=c++17 -c ref/gpucc/src/arch_d.cu -o build/fast.o
nvcc -arch=sm_120 ref/gpucc/build/frontend.o ref/gpucc/build/arch_abc.o build/fast.o ref/gpucc/build/main.o -o build/gpucc-fast
build/gpucc-fast -Iref/gpucc/include --profile -c ref/gpucc/tests/c99_torture.c -o build/c99.o
cc -no-pie build/c99.o -lm -o build/torture
build/torture
```

Arch D reported 112.79 ms GPU time and 172.93 ms internal wall for that one compilation. External wall was 476 ms. The linked C test reported 39 passed and 0 failed. This uses the host linker for the gpucc baseline only.
