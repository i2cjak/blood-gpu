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

Real Blood code mostly doesn't compile yet. When last measured, a few hundred changes ago, of the 3,708 `.blood` files in the upstream repository, tried one at a time, one builds: `hello.blood`. Another 3,521 are libraries or tests with no `main`, so they stop at that error and say little either way. None of the 28 upstream example and app packages compiles: Blood accepts all of them, and here one, a library without a `main`, passes `--check`. [docs/parity.md](docs/parity.md) lists what each one hits first, and `tools/packages.py` repeats the measurement.

Results for the current revision against Blood 0.0.26. They count the test programs in this repository, not the language, so they don't mean parity with Blood:

| Suite | Agreement |
|---|---:|
| Programs and rejections, `--dev` and `--release` (`verify.py --llvm`) | 646 of 646 |
| Language fixtures (`tests/run_frontend.py`) | 97 of 97 |
| Programs using the upstream standard library (`tests/with_std.py`) | 212 of 212 |

These suites check known disagreements too, and expect them to stay as recorded. They are in [tests/gaps](tests/gaps) and [tests/with_std/gaps](tests/with_std/gaps), each with its reason. Expression nesting is limited to about 40 levels and input to 128 MiB.

### Known problems

- **Wrong result in valid programs: a field's default that shares a name with a local.** With `const n: u8 = 42` and `struct S { a: u8 = n }`, writing `S {}` where a local or a parameter is also called `n` takes the default from that local. Blood takes the constant. If the local has another type, or the default calls a function of that name, the program is refused instead. Defaults of function parameters were right in the case tried.
- **Wrong result in valid programs: assigning through a block.** `{ n } = 2` and `{ { n } } = 2` leave `n` unchanged, and so does passing `mut { n }` to a function that changes it. Blood changes `n`. `(n) = 2`, `{ p }.x = 2` and `{ a }[0] = 5` are right.
- **Wrong result in valid programs: a loop over a list that writes to the list and then returns.** In `for e in s.v { s.v[0].0 = 9; return e.0.to_u8() }` the result is 9. Blood returns the value the element had before the write. With `break` instead of `return` the program is refused, and Blood accepts it.
- **Wrong result in valid programs: shifting integer vectors by the lane width or more.** Blood stops with `shift_out_of_bounds`, or under `@overflow(wrap)` shifts by the count modulo the lane width. Here the count is taken modulo 64, so lanes of 8, 16 and 32 bits give a different value in both cases. Smaller counts are right.
- **Wrong result in valid programs: a value chosen by `if`, `match`, `??` or a block.** In `g(if c { p } else { q }, w(mut p))`, where `p` and `q` are structs or tuples, `g` sees `p` as `w` left it. Blood passes the value `p` had before. The same happens when `g` returns a view of its argument and `p` is changed after the call. It also happens without a call: after `let v = if c { s.v } else { R { x: [7] } }`, where `R` holds a list, a write to `s.v.x[0]` changes `v`. Use `s.v.clone()` in the branch to be safe.
- **Wrong result: overflow in vectors of integers.** `+`, `-` and `*` on `std.simd` integer vectors wrap around. Blood stops with `integer_overflow` unless the function is marked `@overflow(wrap)`.
- **Wrong result: alternatives of a pattern that name different variables.** In `match e { .A { x, .. } | .B { z: y, .. } => x, _ => 1u8 }` the arm reads `x` also when `e` is a `.B`, where `x` was never set. The same happens with `.A(x) | .C` and with `is`. Blood refuses these programs. Alternatives that name the same variables, in any order, work.
- **Wrong result: a read-only slice inside a `mut` argument.** A struct or tuple that holds a slice the caller only lent for reading can be passed as `mut` to a function that writes through that slice. The write changes the caller's data. Blood refuses the call.
- **Wrong result: a view passed before the list it looks into.** After `let v: [u8] = a[..]`, the call `both(v, mut a)` compiles, and the function reads through `v` what it has just written to `a`. The same happens when a struct, a tuple or a closure holds the view. Blood refuses the call. The other order, `both(mut a, v)`, and `both(a[..], mut a)` are refused here too.
- **Wrong result: a method's `mut` receiver and its own field.** In a call like `h.go(h.block)`, where `go` takes its receiver as `mut`, the method can write through the receiver and then read the changed value through the other argument. Blood refuses the call; the check here does not look at the receiver.
- **Wrong result or crash: a closure that outlives its function.** A closure that captures locals can be stored in a struct field, or passed as `fn(T) -> R`, and called after the function that made it has returned. It then reads memory that other calls have overwritten. Blood refuses to store such a closure. Passing one down to a function that takes `T -> R` is fine.
- **Refused: comparing derived structs in a short function.** The room for a function's code follows the length of its text, but `a < b` or `a == b` on a derived struct writes out every field. `fn less(a: Pair, b: Pair) -> bool { a < b }` is refused with "arena or nesting limit" for a struct of two `u64` fields; the same comparison in a longer function compiles. `==` has the same limit from about 26 fields.
- **Refused: more than about 4,000 different types** in one source. The error is "arena or nesting limit" at byte 0.
- **Stops with an error: `for i in lo..=255` with a `u8`,** and the same for the highest value of every integer type. The program stops with an integer overflow, where Blood finishes the loop.
- **Very slow compiles.** Passes other than the ownership check repeat work for very large nested types: a type doubled 12 times and used 100 times in one function took about 0.4 s, and each further doubling multiplies that. A small program can hold the GPU for a very long time. Don't compile untrusted code.
- **Some invalid programs are accepted.** Of 303 accepted programs out of 3,000 made by randomly changing tokens of the tests (`tests/fuzz.py`), Blood refuses 5: a stray token after a trait's name, a missing `fn` in a trait, an unknown attribute, and a missing comma in an attribute's arguments. The other 298 give the same result in both.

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
