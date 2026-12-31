# Compiling Blood on Blackwell

Reference snapshots in ref/ are [Blood 1147dfd9](https://github.com/anomalyco/blood/tree/1147dfd94b430f32570260d816b2a4e47ca49df1) and [gpucc 15c7fcf6](https://github.com/kklemon/gpucc/tree/15c7fcf6ddff818b627531815f4acb3fce88c94c). Differential oracle is the released Linux Blood 0.0.26 (#9278c48e), distinct from that source snapshot.

## Checking a package

Run `build/blood-gpu --check INPUT.blood [...]` with the source files of one package.
In a tab-separated server request, put `--check` in the output column.
Checking needs no entry point and produces no executable. It returns 0 on success,
1 for a diagnostic and 2 for a usage or system error. `--profile` goes before
`--check` or `--server`.

After symbol indexing, the GPU checks each test or property as a function
returning unit, with its declared parameters in scope. This runs type checking and ownership analysis on tests without
exposing their names as callable symbols. The pipeline stops after ownership. With `--std DIR`, the GPU also checks
references to library declarations and their dependencies before returning.
In an executable build, tests are still parsed and checked for unknown names,
but a type mismatch inside a test does not prevent building the program.

## Language boundary

Blood is self-hosted. See docs/guide/{language,ownership,effects,traps}.md and compiler/README.md. Its syntax/parse/lex.blood tracks number context and produces half-open byte spans (parse_lex_tests.blood). It has // comments, dotted names, optional semicolons and newlines, interpolation inside strings and contextual numeric types. syntax/parse/expr.blood distinguishes ranges and operators. syntax/{surface,ast}.blood and ingest/resolve feed checked expressions and signatures (check/call.blood). This compiler uses its own smaller syntax tree and typed operations in place of importing those representations. No Rust HIR stage is assumed.

A signature has parameters, optional -> result, needs { services }, then fails { errors }. Main returns unit or u8. Calls need the right service environment, and ? can propagate errors. The full compiler checks moves, loans and linear obligations over control flow (own/check.blood, cfg, prove), then uses BIR (see bir/bir.blood, verify tests), development backends including dev_x64/elf.blood or LLVM and linking. This experiment targets a bounded subset, with its own calling convention and no upstream runtime. It cannot certify ownership safety.

## GPU mapping

* gpucc/src/{common.cuh,gpu_lexer.cuh} scans packed transformations per chunk then compacts tokens. Use per-byte transformations and CUB exclusive scans here. Track Blood quoted text, escapes, line comments and interpolation. Keep spans for byte diagnostics.
* As in gpu_struct_index.cuh, prefix-sum delimiter deltas, stable radix-sort by depth and link adjacent open/close positions. Check delimiter kinds. A second compaction finds top-level item heads. Each device worker skips bodies via the delimiter index. Dispatch independent workers for signatures and function bodies.
* Model arch_d.cu stages D1–D3 with separate AST, type/effect resolution and stack IR, local register allocation and x86 emission. gpucc uses work stealing and warp-cooperative lowering (gpu_ir.cuh). Parsing and lowering use one worker per item with bounded storage and direct calls. Small grids use a warp per function for register allocation. No C preprocessor, PCH or C ABI.
* gpu_elf.cuh splits layout from parallel function emission. Here resolve internal calls and publish ET_EXEC directly. The CPU never sees syntax trees or object fragments.
* Input is an explicitly ordered flat package. Reuse device buffers across requests along the lines of gpucc's daemon, without its filesystem header cache. Measure process wall and resident request wall separately, including output, as in docs/benchmarks.md.

## Pipeline

The CUDA translation units separate reusable CUB primitives in `src/front.cu` from the driver and function stages in `src/compiler.cu`. All passes share one CUDA stream, except for `main` in programs above 1,280 functions. One lane reads a function, and `main` is by far the longest there, so it goes from `parse` to `generate` in a second stream on a core of its own and joins before `layout`. Its `resolve` waits for everyone's `parse`, because it reads refined rules and impls. The other functions never read anything of `main`. The first error does not depend on timing: `Report.pos` holds the stage above the byte, so an error of `parse` precedes one of `resolve`, and that one of `own`. The byte slab ends each input file with a newline. The compiler accepts explicitly enumerated files in one flat name space. The host sends the slab, launches work sized by byte count and conservative capacities, then downloads a small status record and exactly the published ELF bytes on success. The output path is replaced atomically. The resident interface accepts one tab-separated line of output and input paths per request, responds with one numeric return code, and exits on EOF. It reuses high-water allocations and the CUDA context. Each request recompiles all input. `--std DIR` before `--server` also loads a std, such as `ref/blood/std`, once for all requests. `tests/with_std.py` checks programs that use it. Known fault with it, kept as a program in `tests/with_std/gaps`: strings that std builds inline (up to 23 bytes) are misread.

1. `maps` packs eight entry-state images per byte into nibbles (`Code`, `Comment`, `String`, `Escape`, `Expr`, `Inner`, `InnerEscape`, `Character`). For adjacent ranges A then B the scan operator returns B(A(q)). `classify` reads the resulting entry states, `compact` scatters token spans by exclusive rank. Numeric tokens stay `k='0'`, including decimal fraction and signed exponent spans; character literals also emit `k='0'` with their original quoted spelling retained and `t[x].mate` storing the decoded Unicode scalar when `s[t[x].pos]=='\''`. `Text` tokens retain original escapes, decoded via `src/literals.cuh`. Those states cannot follow raw, byte, C or block strings. The first one found stops the run, and the host starts it again with `src/special.cuh`, which the next request then uses from the start. It splits the source after newlines into up to 4,096 chunks, lexes each as if it began in code until it is back in code at a later chunk's start, and keeps only chunks reached from the first, so strings may cross chunks.
2. `keys` encodes delimiter depth before an opener or after a closer. CUB stable radix sorting preserves source order within each depth. `linkPairs` verifies adjacent partners for parentheses, arrays, braces and interpolation. `flagHeads`, another exclusive sum and `gatherHeads` compact depth-zero declaration keywords in source order. Each `items` worker skips complete bodies by direct token index. Signatures and all bodies have independent workers.
3. `signatures` and `parse` in `src/tree.cuh` build declaration records and integer-indexed ASTs with precedence climbing. `resolve` in `src/lower.cuh` checks types as it lowers branches, scoped bindings, calls, loops and matches to stack instructions. Generic calls substitute one-word type arguments. An explicit provider becomes a code pointer passed in a hidden argument slot through calls requiring the service. A layer implements one typed, stateless operation. The Stdio intrinsic requires the service and IoError propagation, then emits a Linux write loop. A write error terminates with status 1. This is a restricted implementation of failures.
4. For up to 1,280 declarations, `allocateWarp` gives each function a warp to count local accesses and rank locals, with extra weight on loop instructions. Larger grids use `allocate` with one thread per function. Both break ties by earliest local index. Four winners occupy RBX and R12–R14. Other locals have frame slots, operands use the native stack. `generate` gives each function one block, whose lanes measure x86 operations and scan the lengths into code offsets. Internal arguments are pushed left to right, RAX returns the result, R15 advances a bounded 64 MiB heap. Strings and immutable aggregates carry a length before their data. A slice copies selected words. No GC or destructor support.
5. `layout` scans lengths in 256-lane tiles and writes the ELF and program headers plus the entry and trap stubs. `publish` renders every operation straight into the ELF at its final offset with displacements resolved, so there is no code copy or fixup pass. The result is static ET_EXEC with separate RX and RW loads, a non-executable stack and no dynamic loader. No host assembler, linker or CPU Blood process participates in this path.

### Supported boundary and priorities

`src/own.cuh` checks moves, views, exclusive borrows and linear obligations. It is not the upstream checker, and passing it is no proof of memory safety. The interfaces section below lists the literals, types and declarations the compiler knows. `tests/gaps` holds programs where it is known to disagree with Blood, each with its reason.

This is an independent experimental subset. Unsupported or invalid input may be accepted or miscompiled. It cannot compile the upstream compiler. This revision limits input to 128 MiB, fields or parameters to 16 and expression nesting to 40. `allot` in `src/arena.cuh` sizes each function's nodes, instructions and locals from its token span and text bytes, and item count is bounded only by input size. A 49.7 MB call tree of 1,048,576 functions compiles in one pass; a denser program that exceeds device memory fails that request with "out of memory" and the server continues. `parse`, `resolve` and `allocate` run one GPU thread per function, so a single very large body does not get faster with more functions beside it. CUDA stack reservation alone can occupy several GiB. Run one resident process at a time on a shared card.

Splitting large bodies across threads in `parse` and `resolve` is the remaining scaling limit.

## Frontend and backend interfaces

To keep the frontend (lexer, parser, modules, types, ownership) and the backend (lowering, ABI, x86-64 codegen, std) decoupled while preserving GPU compile speed, these device-side interfaces are fixed:

1. **Lexer, Literals & Keywords (`src/front.cu`, `src/special.cuh`, `src/literals.cuh`, `src/keywords.cuh`)**
   - 8-state PRMT DFA (`Code`, `Comment`, `String`, `Escape`, `Expr`, `Inner`, `InnerEscape`, `Character`) plus `src/special.cuh` (up to 4,096 newline-aligned speculative chunks) for raw (`r"..."`, `r#"..."#`), byte (`b"..."`), C (`c"..."`), block (`"""..."""`) strings, raw identifiers (`r#ident`), and nested interpolation with brace-aware hole matching. Delimiter pairing uses a single radix pass for nesting depths `<= 127` with a wide retry via `Report.special` for deeper input.
   - Numeric literals (`0x..`, `0b..`, underscores, decimal fractions, signed exponents, width suffixes) and character literals (`'a'`, `'\n'`, etc.) emit `k='0'`; when `s[t[x].pos]=='\''`, `t[x].mate` holds the decoded Unicode scalar. Special string delimiters emit `k='"'` with full delimiter `len`, and body `k=Text` with `mate=1` (raw), `2` (byte), `3` (C-str), or `-1` (ordinary/block); escape decoding lives in `src/literals.cuh`. Angle closers (`>`) stay separate from `=` in `pairOp` so nested generics (`A<B<T>>=`) parse cleanly while `Parser::infix` reconstructs `>=`, `>>`, and `>>=`.
   - `src/keywords.cuh` numbers parser keywords during lexing: identifier tokens store `-1 - number` in `Token.mate` (`-1` if not a keyword), making keyword checks a single load (`W("fn")`).

2. **Deterministic Diagnostics & Two-Stream Execution (`src/common.cuh`, `src/compiler.cu`)**
   - Per-worker error isolation (`Report localReport; g.worker(localReport, stage)`) packs a 2-bit stage (`StageShift = 29`: `parse < resolve < own`) above the byte offset so the earliest error within the earliest failing stage wins deterministically across single-stream, two-stream (`> 1280` functions), and retained-library (`--std`) runs.

3. **Namespaces, Symbols & Visibility (`src/symbols.cuh`, `src/tree.cuh`)**
   - Namespaces are 64-bit FNV-1a states (`Names::extend`, root = `0`), requiring `;` or newline after `namespace a.b`. `Names::hash` keys open-addressed slots on `(space, name, member)` for dotted paths, methods (`fn T.f`), and decoded `test`/`prop` titles (`TestName`).
   - Structs and enums support up to 64 members via `Members` (16 inline words + pooled overflow). `Decl::flags` (`Pub`, `Priv`, `Linear`, `Copied`, `DeriveEq`, `DeriveOrd`, `DeriveShow`, `TestName`), 64-bit `Decl::privs`, 64-bit `Decl::views` (bit `i` = member `i` contains a view at any depth; for functions, `ViewResult = 63` = result is a view, bit 62 = result type names a view, bit 61 = result can hold a view or slice), `Decl::file`, `Decl::space`, and `Decl::inside` enforce package, namespace, and file visibility.

4. **Type IDs & Hash-Consed Type Table (`src/types.cuh`)**
   - Scalar IDs remain `< Named = 32`: `Unit=1`, `Bool=2`, `Byte=3`, `U64=4`, `I64=5`, `Str=6`, `Bottom=7`, `Param=8..23`, `U16=24`, `U32=25`, `I8=26`, `I16=27`, `I32=28`, `F32=29`, `F64=30`. `Open = 1<<25` tags untyped literals settled by later use (`Lower::settle`); `Composite = 1<<26`.
   - `Types` is an open-addressed device hash-consed table (`atomicCAS` on 64-bit `kind<<58 | a<<29 | b`) for `SliceOf`, `ArrayOf`, `TupleOf`, `Cons`/`ConsMut`/`ConsMove`, `FnOf`, `Failing`, `Instance`, `OptionOf`, `ResultOf`, and `BufOf`. Equal types always share equal IDs (`==`); query structure via `Types` accessors (`kind`, `a`, `b`, `isSlice`, `isArray`, `elem`, `accepts`, `subst`, `unify`).

5. **AST, Contracts, Const Checking & GPU Ownership Pass (`src/tree.cuh`, `src/parse.cuh`, `src/lower.cuh`, `src/own.cuh`)**
   - `Decl` tags: `Fn`, `Struct`, `Enum`, `Service`, `Layer`, `Sig`, `Group`, `Trait`, `Impl`, `Test`, `Const`, `Refined`. Default parameter expressions are pre-parsed once in `parse` (linear `defaultValue`) and copied into call sites in `resolve`.
   - `Lower::checkConst` evaluates pure `Const` IR at compile time to catch constant overflow/div-by-zero; `Lower::checkRequires` evaluates constant `requires` predicates at call sites.
   - Evaluation-order invariant: every AST node index is greater than all nodes evaluated before it (`Node.next` chains statements/arguments; `Node.ty` holds the resolved expression type). `resolve` records +1 references (`Var.b`, `Let.c`, `Assign.c`, `PatBind.b`, `PatField.b` = local; `Member.c` = field; `Call.c` = declaration, or service index when `b == -1`; `Viewed = 1<<20` in `c` for array-to-slice coercion; `Part.c` chains `Load` indices for `"$name"` interpolation uses) and sets `Function.owns` when ownership checking is required.
   - `src/own.cuh` runs between `resolve` and `allocate` (90 regs, 928 B entry frame, using the unused tail of `h->ir` for frames/entries) in three linear scans over the node array (backward usage propagation, forward item collection, forward 64-bit bitset may-analysis without loop fixpoint iteration), verifying moves, generic `Copy` rules, depth-aware views, exclusive `mut` borrows, `defer`/`errdefer`, `Contract`/`Rule`, `for..else`, and `linear` obligations.
   - Facts about types: what a declaration stores, whether it is copied and whether it is all bits is found once and kept in `Decl::facts`, so a type that names itself or fans out widely costs one visit per declaration. A walk stops with a nesting error 70 types deep, or once a function has taken 65,536 steps and 16 more for each of its nodes. Ordinary lines take up to 3 steps per node, so the limit has to grow with the function; a function of 1,024 nodes or more also remembers what it learned about each type, in a table with a place for every 8 to 16 nodes, because a wide type copied on every line would otherwise take up to 34. The table keeps the first types in program order and drops none, and steps inside declarations are not counted, because numbers of types and which function comes first differ from run to run, and the same program must always get the same answer. No function in std needs 4,096. A test build in which every function takes 59,500 steps took 43 ms in this pass for one function and 52 to 59 ms for 1,000 and 8,000, so 48 to 65 ms at 65,536. All functions walked the same type there. One function of 20,000 lines taking three quarters of its limit took 1.19 s in this pass, against 0.33 s normally. Different types per function were not measured and may take longer, since threads of one warp then wait for each other.

6. **Test and timing results at `3747e35`, a revision from before the public history**
   - Oracle & differential suites: `verify.py --llvm` 178/178, oracle comparison 228/228, ownership 574/579, `tests/forms` 49/50 (50/50 `.local/blood 0.0.26` oracle-verified; only build-skipped `test_bad_type` excluded), `tests/run_frontend.py` 95/97, `tests/lex.py` 68/68, `tests/diagnostics.py` 200/200, guarded buffers 285/285.
   - RTX 5080 paired gate vs `bf0b9e5`: PASS (`tree-8192` 0.987x, `tree-32768` 1.020x, `tree-1024` 1.036x, `rich-1024` 0.967x, `rich-256` 1.030x, `large-1fn` 0.992x; highest feature row 1.039x).

7. **Package checks (`89ccd51`)**

   The forms suite passed 50/50 and the frontend runner passed 97/97.
   Both now check test-body type errors with `--check`. The oracle cases
   in `tests/check_mode.py` also exercise libraries, test return types,
   ownership, multiple files, and switching between checking and building
   in one resident process.
