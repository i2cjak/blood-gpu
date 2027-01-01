# blood-gpu

A compiler for a subset of [Blood](https://github.com/anomalyco/blood) that runs on an NVIDIA GPU. Lexing, parsing, type checking, ownership checks, register allocation, x86-64 encoding and ELF layout are all CUDA kernels. The CPU reads the source files, uploads them, launches the kernels and writes the finished executable to disk. No assembler or linker is involved.

The design follows [gpucc](https://github.com/kklemon/gpucc), a C compiler that runs on the GPU.

This is an experiment. It can accept invalid programs or miscompile valid ones, so don't use it to decide whether Blood code is safe.

![Benchmark summary: warm and cold compile times for blood-gpu and blood --dev](docs/blood_gpu_x.png)

## Build

You need Linux on x86-64, an NVIDIA driver that supports CUDA 13.2, GCC, make, git, curl, Python 3 and [uv](https://github.com/astral-sh/uv). The Makefile targets `sm_120` (RTX 50 series). An RTX 5080 is the only card this has been run on. Other architectures need a different `-arch` in the Makefile and are untested.

```sh
./local-setup.sh
source env.sh
make -j2
```

`local-setup.sh` downloads the CUDA compiler, the Blood 0.0.26 release and the pinned Blood and gpucc sources into `.local/` and `ref/`. It installs nothing outside the checkout. Building `src/compiler.cu` takes a few minutes.

## Use

The output path comes first, then every source file:

```sh
build/blood-gpu build/fib tests/multi/main.blood tests/multi/math.blood
build/fib    # prints fib(10) = 55 and exits with 55
```

Most of a one-off run is CUDA startup. `--server` keeps the process and its GPU buffers alive between compiles. Each line on stdin is one request, with the output and input paths separated by tabs, and each reply is a status code, 0 for success:

```sh
printf 'build/fib\ttests/multi/main.blood\ttests/multi/math.blood\n' | build/blood-gpu --server
```

Two options go before the output path or `--server`, in this order:

- `--profile` prints the time of each stage to stderr.
- `--std DIR` loads a Blood standard library, for example `ref/blood/std`, and keeps it for later requests. Support is partial.

## How it works

1. **Lex.** Each byte becomes a map from lexer state to lexer state. A parallel scan composes the maps, which gives the state at every byte, and a second scan packs the tokens.
2. **Match brackets.** Tokens are sorted by nesting depth, so partners end up next to each other. Declarations are the keywords at depth zero.
3. **Parse and check.** Each function gets its own GPU thread, which builds a syntax tree, resolves names and types, checks ownership and lowers to stack instructions.
4. **Generate.** Locals get registers, then each function's machine code is measured. A scan over the sizes gives every function its address.
5. **Write the ELF.** Each instruction is encoded straight into its final place in a static executable, which is then copied back to the host.

Work is parallel across functions, not inside one. A single very long function runs on one thread through parsing and checking. [DESIGN.md](DESIGN.md) has the details.

## Speed

Measured on an RTX 5080 and a Ryzen 9 9950X3D against `blood 0.0.26 --dev`. Times are in milliseconds.

| Program | GPU, warm server | Blood, cache hit | GPU, new process | Blood, empty cache |
|---|---:|---:|---:|---:|
| 88-line tokenizer | 0.66 | 21.1 | — | — |
| 8,192 small functions, 32 files | 0.95 | 18.6 | 334 | 1,198 |
| 15,441 generated lines | 2.38 | 21.0 | 332 | 579 |
| One 400-line function | 3.46 | 24.9 | — | — |

What to know before quoting these:

- Blood does more work. It has a full ownership checker and compiles the whole language.
- The warm columns compare different things. The GPU server recompiles everything on each request. Blood starts a new process and finds nothing changed.
- Without a running server, a Blood cache hit is much faster than blood-gpu, which spends about 200 ms starting CUDA.
- The GPU and CPU were timed at different times on a busy desktop. GPU times are medians of 60 warm and 7 cold runs. CPU times are the fastest recorded sample.
- They come from a revision shortly before this release. The image's note on coverage does too.

[bench/results.md](bench/results.md) has a per-stage breakdown from an earlier, noisier run. [docs/gpucc-comparison.md](docs/gpucc-comparison.md) compares the design with gpucc.

## What compiles

The test programs cover structs, enums, generics, traits, closures, pattern matching, integers and floats, services and layers, typed failures, `defer`, contracts, namespaces and SIMD. Arithmetic overflow, division by zero and out-of-bounds access trap as they do in Blood.

Real Blood code mostly doesn't compile yet. When last measured, a few hundred changes ago, of the 3,708 `.blood` files in the upstream repository, tried one at a time, one builds: `hello.blood`. Another 3,521 are libraries or tests with no `main`, so they stop at that error and say little either way. Of the 28 upstream example and app packages, two now compile: the `sed` clone `bsed` and the `sort` clone `bsort`. Both agreed with Blood in every command we tried, 58 for `bsed` and 54 for `bsort`. They use more memory: up to 26 MB and 107 MB, where Blood needs 4 and 7. Another package, a library without a `main`, passes `--check`. The other 25 are refused here, and Blood accepts all of them. [docs/parity.md](docs/parity.md) lists what each one hits first, and `tools/packages.py` repeats the measurement.

Results for the current revision against Blood 0.0.26. They count the test programs in this repository, not the language, so they don't mean parity with Blood:

| Suite | Agreement |
|---|---:|
| Programs and rejections, `--dev` and `--release` (`verify.py --llvm`) | 1,430 of 1,430 |
| Language fixtures (`tests/run_frontend.py`) | 100 of 100 |
| Programs using the upstream standard library (`tests/with_std.py`) | 1,517 of 1,517 |

These suites check known disagreements too, and expect them to stay as recorded. They are in [tests/gaps](tests/gaps) and [tests/with_std/gaps](tests/with_std/gaps), each with its reason. Expression nesting is limited to about 40 levels and input to 128 MiB.

### Known problems

- **Wrong result in a valid program: changing a list taken from a constant.** After `let v = LIST`, `v.push(1)` or `v[0] = 1` changes the constant `LIST` too. The same happens with a list in a field, item, tuple or `Option` of a constant. Blood gives `v` a list of its own. Until this is fixed, take a list constant with `LIST.clone()`.
- **A program can run out of memory while it builds a long text.** `out.push(piece)` on a `str` copies the whole text each time, and the copies stay in memory until the function returns or longer. 40,000 pushes of 16 bytes need 12 GB here and 11 MB in Blood; at 16 GB the program stops with `heap_exhaustion`. Collect the pieces in a `Vec<str>` and join them with `std.text.join`, or use a `Vec<u8>`; the join needs 15 MB for the same text.
- **Programs that keep running can use up their memory.** Little of the heap is given back while a program runs. A test build of the process viewer `bpm`, refreshing twice a second, grew to 4.7 GB in 14 seconds, where Blood stays at 5 MB. At 16 GB a program stops with `heap_exhaustion`.
- **Wrong result: a view that comes back from a function.** With `fn same(d: [u8]) -> [u8] { d }`, the caller can write `let v = same(d)`, then change or clear the list `d`, and still read `v`, which now shows the changed data. It can also return `v` from the function that owns `d`. The same happens when the view comes back inside a struct, tuple or `Option`. Blood refuses these programs; without the call, the change is refused here too. Programs that Blood accepts are not affected.
- **Refused although valid: a slice of a field chosen by `if`.** In `g(mut s, (if c { s } else { t }).v)`, where `g` takes `[u64]` and `v` is a list, Blood passes the value from before the call changes `s`. The call is refused here. It works when `g` takes the list itself, or with `.clone()` in the branch.
- **Wrong result: a read-only slice inside a `mut` argument.** A struct or tuple that holds a slice the caller only lent for reading can be passed as `mut` to a function that writes through that slice. The write changes the caller's data. Blood refuses the call.
- **Very slow compiles.** Passes other than the ownership check repeat work for very large nested types: a type doubled 12 times and used 100 times in one function took about 0.4 s, and each further doubling multiplies that. A small program can hold the GPU for a very long time. Don't compile untrusted code.
- **Some invalid programs are accepted.** [tests/gaps/reject](tests/gaps/reject) and [tests/with_std/gaps/reject](tests/with_std/gaps/reject) list most of the known ones. In the last run of `tests/fuzz.py`, 3,000 programs made by randomly changing tokens of the tests, 322 were accepted here and Blood accepted all of them. 320 gave the same result in both. One is stopped by Blood's `@budget` step limit, which is accepted here but not counted. One never ends: Blood kept running until our time limit, and here it ran out of memory, as described above.

## Tests

```sh
make test                        # compare output and exit codes with Blood 0.0.26
python3 tests/run_frontend.py    # language fixtures, accepted and rejected
python3 tests/parity.py          # try every upstream file, rewrites docs/parity.md
make bench                       # scaling benchmark
```

Revisions named in the docs predate this repository's history. `make gate` compares a build with two of them, so it needs `bench/baseline.json` pointed at revisions you have.

## Credits

[Blood](https://github.com/anomalyco/blood) is by Anomaly, and its compiler is the reference for every test here. [gpucc](https://github.com/kklemon/gpucc) showed that a compiler can run this way. Float printing uses Ulf Adams's Ryu algorithm.

blood-gpu is an independent project under the [MIT license](LICENSE). [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) covers the Blood declarations copied into one test.
