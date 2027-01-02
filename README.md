# blood-gpu

A compiler for a subset of [Blood](https://github.com/anomalyco/blood) that runs on an NVIDIA GPU. Lexing, parsing, type checking, ownership checks, register allocation, x86-64 encoding and ELF layout are all CUDA kernels. The CPU reads the source files, uploads them, launches the kernels and writes the finished executable to disk. No assembler or linker is involved.

The design follows [gpucc](https://github.com/kklemon/gpucc), a C compiler that runs on the GPU.

This is an experiment. It can accept invalid programs or miscompile valid ones, so don't use it to decide whether Blood code is safe.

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

Measured on an RTX 5080 and a Ryzen 9 9950X3D against `blood 0.0.26 --dev`. Times are in milliseconds. This table is from an early revision and hasn't been measured again for this one.

| Program | GPU, warm server | Blood, cache hit | GPU, new process | Blood, empty cache |
|---|---:|---:|---:|---:|
| 88-line tokenizer | 0.66 | 21.1 | — | — |
| 8,192 small functions, 32 files | 0.95 | 18.6 | 334 | 1,198 |
| 15,441 generated lines | 2.38 | 21.0 | 332 | 579 |
| One 400-line function | 3.46 | 24.9 | — | — |

What to know before quoting these:

- Blood does more work. It has a full ownership checker and compiles the whole language.
- The warm columns compare different things. The GPU server recompiles everything on each request. Blood starts a new process and finds nothing changed.
- Without a running server, a Blood cache hit is much faster than blood-gpu, which spends about 170 ms starting CUDA, or about 300 ms with the standard library, both measured on a busy machine.
- The GPU and CPU were timed at different times on a busy desktop. GPU times are medians of 60 warm and 7 cold runs. CPU times are the fastest recorded sample.
- Compile times have changed since. Functions that store into records many times now take longer: in a test with 32 such stores the time went from 3.0 to 4.9 ms with this revision, and with 250 stores from 45 to 64 ms.

Compiled programs can be much slower than Blood's. On one large text file, in two runs on a busy machine, `bsort` took 13 and 20 times as long as Blood's build of it and `bsed` about 6 times. They used 542 MB and 251 MB of memory, where Blood's builds used at most 84.

[bench/results.md](bench/results.md) has a per-stage breakdown from an earlier, noisier run. [docs/gpucc-comparison.md](docs/gpucc-comparison.md) compares the design with gpucc.

## What compiles

The test programs cover structs, enums, generics, traits, closures, pattern matching, integers and floats, services and layers, typed failures, `defer`, contracts, namespaces and SIMD. Arithmetic overflow, division by zero and out-of-bounds access trap as they do in Blood.

Of the 28 upstream example and app packages, 21 now compile, up from 2. Another one, a library without a `main`, passes `--check`. Six are still refused, and Blood accepts all of them: `bbench`, `bdev`, `bsqlite`, `bterm`, `easyracer` and `llm-gateway`.

We ran the 21 compiled programs with the same commands as Blood's builds, about 3,180 commands in all, from 27 for `blood-tools` to 913 for `bjq`. 20 of them gave the same output and exit code every time. The pager `bbat` differs in 2 of 61 commands, both with `--pager`, for the reason given below. Some of the programs use far more memory than Blood's: one `bproto` command needs 668 MB instead of 5.

Much Blood code outside these packages still doesn't compile. [docs/parity.md](docs/parity.md) lists what each refused package hits first, and `tools/packages.py` repeats that measurement.

Results for the current revision against Blood 0.0.26. They count the test programs in this repository, not the language, so they don't mean parity with Blood:

| Suite | Agreement |
|---|---:|
| Programs and rejections, `--dev` and `--release` (`verify.py --llvm`) | 1,568 of 1,568 |
| Language fixtures (`tests/run_frontend.py`) | 100 of 100 |
| Programs using the upstream standard library (`tests/with_std.py`) | 3,182 of 3,182 |

These suites check known disagreements too, and expect them to stay as recorded. They are in [tests/gaps](tests/gaps) and [tests/with_std/gaps](tests/with_std/gaps), each with its reason. Expression nesting is limited to about 40 levels and input to 128 MiB.

### Known problems

- **Wrong result in a valid program: `?` inside `try`.** In a function that returns a `Result`, `?` on a `Result` inside a `try` block ends up in the `catch` instead of returning from the function.
- **Wrong result in a valid program: `std.sys.Signals.open`.** It fails for every list of signals that isn't empty. This is why the pager of `bbat` never starts.
- **A program can run out of memory while it builds a long text.** `out.push(piece)` on a `str` copies the whole text each time, and the copies stay in memory until the function returns or longer. 40,000 pushes of 16 bytes need 12 GB here and 11 MB in Blood; at 16 GB the program stops with `heap_exhaustion`. Collect the pieces in a `Vec<str>` and join them with `std.text.join`, or use a `Vec<u8>`; the join needs 15 MB for the same text.
- **Programs that keep running can use up their memory.** Little of the heap is given back while a program runs. A test build of the process viewer `bpm`, refreshing twice a second, grew to 4.7 GB in 14 seconds, where Blood stays at 5 MB. At 16 GB a program stops with `heap_exhaustion`.
- **Invalid programs that read changed data.** Blood refuses all of these. Here they compile, and the program reads a value after it was changed.
  - A program that stores an item of one list in another, when what the item shows then changes or ends, as in `a[0] = b[0]` in a function with `mut a`. Before this version, it was refused where the list was written as a literal, and accepted where it was filled with `push`. We know of no case of this one that reads released memory.
  - A slice taken out of a list's items in a loop and kept after it, as in `for h in mut l { k = h.s }`. This too was refused before for a list written as a literal.
  - A function in an `impl` or a layer that hands back a parameter its `from` doesn't name. This version refuses more of these than the last one.
- **Invalid programs that read an old number.** A `view` of a number, of an array of numbers or of a record of numbers is copied when it goes into an enum, a struct field or an `Option`. Blood refuses a program that then changes the original or returns the view from the function that owns it. Here it compiles and reads the number from before. The version before refused this where a function builds the value, as in `let e = wrap(b)`, and accepted the rest.
- **A view can outlive the block that owns what it shows.** An example is `look({ let r = make(); let v: view R = r; v })`. Blood refuses it. Here some forms compile, in earlier versions too. Such a program can read a changed value: with `defer change(mut r)` in the block, the view shows what `change` wrote. It may also be able to read released memory, though we haven't seen that.
- **A parameter given for reading can be changed.** A function can put a slice it may only read into a local record and write through that. Blood refuses it.
- **A linear record can be taken apart in the payload of an enum**, as in `.Some(Held { .. })`. Blood refuses this, and so did the version before.
- **Refused although valid, some of it new in this version:**
  - a value that holds a view and was taken apart with `match move` or `let .. = move`
  - a `mut` slice passed beside a record
  - a record with two slice fields, when both are written again and the old source then changes. Writing the whole record at once works.
  - a slice taken from a cursor that holds a slice, when it gets a second name and one of the two is stored
  - a loop over a `mut` slice of a list whose records hold a slice, as in `for h in mut v` after `let v = l.view_of_mut()`. The message is "cannot move out of a read parameter". Loop over `l` itself, or give `mut l` to a function that takes the list.
  - `std.tasks.for_n_unordered`. Programs with it used to compile and crash. Use `std.tasks.parallel_for`.
- **Refused although valid: a slice of a field chosen by `if`.** In `g(mut s, (if c { s } else { t }).v)`, where `g` takes `[u64]` and `v` is a list, Blood passes the value from before the call changes `s`. The call is refused here. It works when `g` takes the list itself, or with `.clone()` in the branch.
- **Wrong result: a trait method that keeps a slice in its `mut` receiver.** With `impl Port for K { fn put(mut p: K, s: [u8]) { p.s = s } }`, a generic function can hand back a value that still shows the caller's list. If the list changes afterwards, the value shows the change. Blood refuses the implementation.
- **Wrong result: a read-only slice inside a `mut` argument.** A struct or tuple that holds a slice the caller only lent for reading can be passed as `mut` to a function that writes through that slice. The write changes the caller's data. Blood refuses the call.
- **Very slow compiles.** Passes other than the ownership check repeat work for very large nested types: a type doubled 12 times and used 100 times in one function took about 0.4 s, and each further doubling multiplies that. A small program can hold the GPU for a very long time. Don't compile untrusted code.
- **Some invalid programs are accepted.** [tests/gaps/reject](tests/gaps/reject) and [tests/with_std/gaps/reject](tests/with_std/gaps/reject) list most of the known ones. In the last run of `tests/fuzz.py`, 336 of 3,000 programs made by randomly changing tokens of the tests were accepted here. Blood accepted 332 of them, and all 332 gave the same result in both. Blood refuses three of the others because of a syntax error in the list after `from`, such as `from { x y }`, which isn't checked here. It refuses the fourth only because our test script left a C function out of the package file. Six programs were refused here and accepted by Blood, all because of known gaps.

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
